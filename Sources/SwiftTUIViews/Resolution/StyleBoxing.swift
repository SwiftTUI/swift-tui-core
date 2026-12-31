import SwiftTUICore

/// Common storage and reuse proof for every erased style family. Family
/// conformances forward only the requirements specific to their protocol.
protocol AnyStyleBox: Sendable {
  func isEqualForReuse(to other: any AnyStyleBox) -> Bool
}

struct ConcreteStyleBox<S>: AnyStyleBox {
  private let holder: StyleHolder<S>

  init(style: S) {
    holder = StyleHolder(style)
  }

  /// The wrapped style. A style that is not a builtin may hold `@State`, so it
  /// is read on its session only.
  var style: S { holder.value }

  func isEqualForReuse(to other: any AnyStyleBox) -> Bool {
    guard let other = other as? Self else { return false }
    return holder.isEqualForReuse(to: other.holder)
  }

  func resolveBody<Configuration, Body: View>(
    configuration: Configuration,
    styleLabel: String,
    in context: ResolveContext,
    makeBody: @escaping (S, Configuration) -> Body
  ) -> ResolveWork<ResolvedNode> {
    if hasDynamicPropertyUpdateSurface(style) {
      return resolveStyleBody(
        DynamicStyleBody(style: style, configuration: configuration, makeBody: makeBody),
        styleLabel: styleLabel, in: context)
    }
    return resolveStyleBody(
      makeBody(bindingForwardedDynamicPropertyCaptures(style), configuration),
      styleLabel: styleLabel, in: context)
  }
}

/// A style carrying wrappers participates in the same preparation and reuse
/// contract as a composed modifier. Update its concrete working copy before
/// evaluating the body, under the style body's rebased authoring scope.
private struct DynamicStyleBody<S, Configuration, Body: View>: View,
  AdditionalDynamicPropertyUpdating
{
  var style: S
  let configuration: Configuration
  let makeBody: (S, Configuration) -> Body

  var body: Body {
    makeBody(bindingForwardedDynamicPropertyCaptures(style), configuration)
  }

  func ownsDynamicPropertyTraversal(ofStoredFieldAt index: Int) -> Bool { index == 0 }

  mutating func updateAdditionalDynamicProperties(
    in context: AdditionalDynamicPropertyUpdateContext
  ) -> DynamicPropertyUpdateResult {
    runForwardedDynamicPropertyUpdates(on: &style, in: context)
  }

  func hasAdditionalDynamicPropertyUpdateSurface() -> Bool {
    hasDynamicPropertyUpdateSurface(style)
  }
}

// The two rules every erased style box obeys.
//
// Every style family stores a concrete style behind a per-family existential
// box. What the boxes forward genuinely differs (prominence, selection deltas,
// pointer routing, strip focus, resolved styles), but the reuse
// rule and the body-resolve rule are the same for all of them, so they live
// here rather than being rediscovered per family.

/// A style whose instances carry no configuration.
///
/// Conformers are SwiftTUI's own builtin styles: `init()` and nothing stored,
/// so any two instances of the same type are interchangeable and the reuse gate
/// can answer from type identity alone.
///
/// This is not a shortcut — it is load-bearing. A stateless style struct
/// conforms to neither `Equatable` nor `TypedReuseEqualityProviding`, and is
/// not a class, so ``typedValuesAreEqualForReuse`` finds no typed proof and
/// returns its deliberately conservative `false`. Without this marker every
/// builtin style would compare unequal on every frame and deny reuse of the
/// control it styles.
///
/// Deliberately not `public`: it asserts statelessness, and that can only be
/// checked inside this module. A third-party style with stored properties that
/// claimed transparency would reuse silently across its own value changes.
protocol ReuseTransparentStyle: SendableMetatype {
  init()
}

/// Decides whether two values of the *same* concrete style type are
/// interchangeable for reuse.
///
/// Callers establish the same-type precondition first (an erased box compares
/// `as? Self` before delegating here), so this answers only the value question.
///
/// A custom style that offers nothing to compare it by counts as changed. The
/// views below it then resolve again, so the type is reported, once in a
/// session.
func styleValuesAreEqualForReuse<S>(
  _ lhs: S,
  _ rhs: S
) -> Bool {
  if lhs is any ReuseTransparentStyle {
    return true
  }
  // A style may hold `@State` and so not be `Sendable`; the typed reuse
  // currency (`typedValuesAreEqualForReuse`) is `Sendable`-only, so the same
  // three proofs are taken here.
  if let equatable = lhs as? any Equatable {
    return styleEquatableValuesAreEqual(equatable, rhs)
  }
  if let provider = lhs as? any TypedReuseEqualityProviding,
    let other = rhs as? any TypedReuseEqualityProviding
  {
    return provider.isEqualForReuse(to: other)
  }
  if S.self is AnyObject.Type {
    return (lhs as AnyObject) === (rhs as AnyObject)
  }
  reportStyleReuseDenial(S.self)
  return false
}

/// Tells the author, once in a session, that `S` cannot be compared.
private func reportStyleReuseDenial<S>(_: S.Type) {
  RuntimeIssueMailbox.record(onceFor: S.self) {
    let name = BodyChangeRecord.name(of: S.self)
    return RuntimeIssue(
      severity: .warning, code: .Style.reuseDenied, origin: .app,
      message:
        "\(name) is a style that SwiftTUI cannot compare, so the views that it applies to are "
        + "resolved again each time the style is applied. Make the type Equatable.",
      reason: .init(StyleReuseDenial.notEquatable), viewType: name)
  }
}

/// Why a style denies reuse.
enum StyleReuseDenial: String, RuntimeIssueReason {
  case notEquatable
}

private func styleEquatableValuesAreEqual<Value>(_ lhs: any Equatable, _ rhs: Value) -> Bool {
  func compare<T: Equatable>(_ left: T) -> Bool {
    guard let right = rhs as? T else { return false }
    return left == right
  }
  return compare(lhs)
}

/// Stores a style inside a `Sendable` box so it can ride the environment.
///
/// A style may hold `@State`, so it is not `Sendable`. A builtin style is
/// stateless: the holder keeps only its type and rebuilds it anywhere. Every
/// other style stays in the session's ``ConfinedValueTable`` and is read back
/// on that session only.
///
/// Reuse comparison runs off the session (the layout worker compares
/// environments), where the table is unreachable. So the comparison happens
/// on the session when the style is stored: ``StyleReuseInterner`` gives
/// every comparable style the class of an equal style it has seen, and the
/// worker compares classes.
/// Marker for built-in value styles that carry immutable `Sendable`
/// configuration (such as ``GlyphSpinnerStyle``) and can safely be read from
/// any session or worker without a session-confined table lookup.
protocol SendableValueStyle: Sendable {}

struct StyleHolder<S>: Sendable {
  private enum Storage: Sendable {
    case stateless(any ReuseTransparentStyle.Type)
    case sendable(any SendableValueStyle)
    case confined(ConfinedValue<S>, reuseClass: UInt64?)
  }

  private let storage: Storage

  init(_ value: S) {
    if let stateless = value as? any ReuseTransparentStyle {
      storage = .stateless(type(of: stateless))
      return
    }
    if let sendable = value as? any SendableValueStyle {
      storage = .sendable(sendable)
      return
    }
    let table = ConfinedValueTable.current
    let reuseClass = table.attachment(StyleReuseInterner.self) { StyleReuseInterner() }
      .reuseClass(of: value)
    storage = .confined(ConfinedValue(value, in: table), reuseClass: reuseClass)
  }

  /// Whether the two holders store styles that are interchangeable for
  /// reuse. Safe on any isolation: it compares only what the session settled
  /// when it stored them.
  func isEqualForReuse(to other: Self) -> Bool {
    switch (storage, other.storage) {
    case (.stateless, .stateless):
      // Both hold an `S`, so the types match.
      return true
    case (.sendable(let lhs), .sendable(let rhs)):
      return styleValuesAreEqualForReuse(lhs, rhs)
    case (.confined(_, let lhs?), .confined(_, let rhs?)):
      return lhs == rhs
    case (.confined(_, nil), .confined(_, nil)):
      reportStyleReuseDenial(S.self)
      return false
    default:
      return false
    }
  }

  /// The style. A confined style is readable only on the session that
  /// stored it.
  var value: S {
    switch storage {
    case .stateless(let type):
      guard let style = type.init() as? S else {
        preconditionFailure("A stateless style holder lost its type.")
      }
      return style
    case .sendable(let stored):
      guard let style = stored as? S else {
        preconditionFailure("A sendable style holder lost its type.")
      }
      return style
    case .confined(let confined, _):
      guard let style = confined.value() else {
        fatalError(
          """
          \(S.self) was read off the session that stored it. Build the views that use this \
          style inside the scene of the session.
          """
        )
      }
      return style
    }
  }
}

/// Assigns reuse classes to stored styles on their session: styles that
/// compare equal for reuse share a class.
///
/// Hashable styles are keyed by value. Other comparable styles are matched
/// against the few most recent styles of their type; a style that falls out
/// of that window gets a fresh class, which only denies one reuse.
final class StyleReuseInterner {
  private static let recentLimit = 8
  private static let hashedLimit = 1024

  private var nextClass: UInt64 = 0
  private var hashed: [AnyHashable: UInt64] = [:]
  private var recent: [ObjectIdentifier: [(value: Any, reuseClass: UInt64)]] = [:]

  /// The class of `value`, or `nil` when the style has no reuse proof (it
  /// never compares equal, not even to itself).
  func reuseClass<S>(of value: S) -> UInt64? {
    if let hashable = value as? any Hashable {
      let key = AnyHashable(hashable)
      if let existing = hashed[key] {
        return existing
      }
      if hashed.count >= Self.hashedLimit {
        hashed.removeAll(keepingCapacity: true)
      }
      let fresh = issue()
      hashed[key] = fresh
      return fresh
    }
    guard styleHasReuseProof(value) else {
      return nil
    }
    let typeKey = ObjectIdentifier(S.self)
    var entries = recent[typeKey] ?? []
    if let index = entries.firstIndex(where: { entry in
      guard let stored = entry.value as? S else { return false }
      return styleValuesAreEqualForReuse(stored, value)
    }) {
      let entry = entries.remove(at: index)
      entries.append(entry)
      recent[typeKey] = entries
      return entry.reuseClass
    }
    let fresh = issue()
    if entries.count >= Self.recentLimit {
      entries.removeFirst()
    }
    entries.append((value, fresh))
    recent[typeKey] = entries
    return fresh
  }

  private func issue() -> UInt64 {
    nextClass += 1
    return nextClass
  }
}

@available(*, unavailable)
extension StyleReuseInterner: Sendable {}

/// Whether ``styleValuesAreEqualForReuse`` can ever answer `true` for `value`.
private func styleHasReuseProof<S>(_ value: S) -> Bool {
  value is any Equatable || value is any TypedReuseEqualityProviding
    || S.self is AnyObject.Type
}

/// Resolves a style body through its own view node, keeping the enclosing
/// control's authoring scope rebased onto that node.
///
/// All three parts are load-bearing, and each was found by regression:
///
/// - **Its own node.** A value-only style child forces the graph to mint a
///   hollow, never-evaluated placeholder whose chrome interiors outlive their
///   anchors when a host generation departs — the F04 teardown-coherence
///   residual.
/// - **The enclosing scope, rebased.** A *fresh* authoring scope re-roots
///   registration owners onto the re-mintable style-body island, where
///   input-driven `@State` writes degrade to detached seed boxes: no dirt, no
///   invalidation, stale retained reuse. This is the seam the `8ace32a5`
///   regression wedged on, where tab-hosted scroll panes silently lost
///   input-driven `@State` writes.
/// - **Its own declarations on its own node.** The rebased scope still names
///   the enclosing owner, and every control of one view shares that owner.
///   A slot is keyed by declaration site alone, so state the style declares
///   (in the style struct or in the view `makeBody` returns) must not bind
///   there: two buttons with one style read and wrote one slot. The update
///   pass and the capture-bind pass bind a container's own wrappers to the
///   node it evaluates on (``declarationStorageOwner(for:)``).
///
/// The resolve also opens the style's route ledger (`StyleRoute.swift`), so a
/// route wrapper the body installs twice is reported once under
/// `styleLabel` and the first installation wins.
func resolveStyleBody<Body: View>(
  _ body: Body,
  styleLabel: String,
  in context: ResolveContext
) -> ResolveWork<ResolvedNode> {
  withStyleRouteInstallationLedger(styleLabel: styleLabel) {
    resolveNodeWork(
      body,
      in: context,
      stateOwnerScopeOverride: currentStateOwnerScope()
    )
  }
}
