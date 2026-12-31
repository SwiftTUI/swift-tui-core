package import SwiftTUIGraph
import Synchronization

package protocol IndexedChildSourceView {
  func indexedChildSource(
    in childContext: ResolveContext
  ) -> (any IndexedChildSource)?
}

/// Test instrumentation (the F118 probe pattern): counts retained-artifact
/// adoptions vs fresh mints in `ForEachIndexedChildSource.init`, so a
/// live-session test can pin that the F145 retention actually engages on the
/// composed runtime path — a nil `ViewNodeContext.current` at declaration
/// time would silently disable it (every rebuild would fresh-mint, correct
/// but decorative). Increments compile out of release, so the probe costs
/// nothing where no test reads it.
package enum IndexedChildSourceArtifactsProbe {
  private static let _adoptionCount = Atomic<Int>(0)
  package static var adoptionCount: Int { _adoptionCount.load(ordering: .relaxed) }
  private static let _freshMintCount = Atomic<Int>(0)
  package static var freshMintCount: Int { _freshMintCount.load(ordering: .relaxed) }
  /// Adoptions that verified through the integer-range id-space witness
  /// (R4-A) — the O(1) fast path that skips both the per-element ids
  /// materialization and the element-wise `==` verify.
  private static let _rangeWitnessAdoptionCount = Atomic<Int>(0)
  package static var rangeWitnessAdoptionCount: Int {
    _rangeWitnessAdoptionCount.load(ordering: .relaxed)
  }
  package static func recordAdoption() {
    #if DEBUG
      _adoptionCount.add(1, ordering: .relaxed)
    #endif
  }

  package static func recordRangeWitnessAdoption() {
    #if DEBUG
      _rangeWitnessAdoptionCount.add(1, ordering: .relaxed)
    #endif
  }

  package static func recordFreshMint() {
    #if DEBUG
      _freshMintCount.add(1, ordering: .relaxed)
    #endif
  }

  package static func reset() {
    #if DEBUG
      _adoptionCount.store(0, ordering: .relaxed)
      _freshMintCount.store(0, ordering: .relaxed)
      _rangeWitnessAdoptionCount.store(0, ordering: .relaxed)
    #endif
  }
}

/// Process-latched R4-A resolve-reuse gate (`SWIFTTUI_COLLECTION_RESOLVE_REUSE`,
/// kill switch, default on). Latched once outside the generic source class —
/// generic types cannot host static stored state.
package enum HostedCollectionResolveReuse {
  package static let isEnabled = FeatureGate.collectionResolveReuse.initialIsEnabled()
}

/// O(1)-verifiable id-space witness for integer-range-shaped sources (R4-A):
/// `Range<Int>` / `ClosedRange<Int>` data identified by `\.self` fully
/// determines the materialized ids array — consecutive integers from
/// `lowerBound` — so (lowerBound, count) IS the ids array's value. Retained
/// identity artifacts carrying an equal witness verify with two `Int`
/// compares instead of an O(N) keypath map plus element-wise `==` per
/// container resolve (the `List` route body's per-notch ids floor).
package struct IntegerRangeIDWitness: Equatable, Sendable {
  package let lowerBound: Int
  package let count: Int

  package init(lowerBound: Int, count: Int) {
    self.lowerBound = lowerBound
    self.count = count
  }
}

/// The witness for `data` identified by `id`, or `nil` when the source shape
/// cannot prove its ids by bounds. The keypath must be the *identity* keypath
/// — `\Int.hashValue` is also `KeyPath<Int, Int>` and must not match.
package func integerRangeIDWitness<Data: RandomAccessCollection, ID: Hashable & Sendable>(
  data: Data,
  id: KeyPath<Data.Element, ID>
) -> IntegerRangeIDWitness? {
  guard let identityPath = id as? KeyPath<Int, Int>, identityPath == \Int.self else {
    return nil
  }
  if let range = data as? Range<Int> {
    return IntegerRangeIDWitness(lowerBound: range.lowerBound, count: range.count)
  }
  if let closedRange = data as? ClosedRange<Int> {
    return IntegerRangeIDWitness(lowerBound: closedRange.lowerBound, count: closedRange.count)
  }
  return nil
}

/// Where the rows that carry a tag of their own were last seen, by the
/// selection value the tag names. An entry is only a place to look first: the
/// row closure can give a row another tag without a change of the element IDs,
/// so a reader asks the row again.
package final class RowValueIndex<Value: Hashable & Sendable> {
  package private(set) var rows: [Value: Int] = [:]
  private var valuesByRow: [Int: Value] = [:]
  /// The values that no row had when a collection read the tag of each row. A
  /// selection that names no row costs that pass once, and not on each frame.
  package var absentValues: Set<Value> = []

  package init() {}

  /// Records that the row at `index` has a tag with `value`. A row with another
  /// value than before says that the tags changed, so each absent value can
  /// name a row now.
  package func record(_ value: Value, at index: Int) {
    if let previous = valuesByRow.updateValue(value, forKey: index), previous != value {
      absentValues = []
    }
    rows[value] = index
  }
}

/// An indexed source whose elements are the rows of a collection.
///
/// A row's selection value is the tag its view carries, or the ID of its
/// element when the view has no tag that the selection can use. The element ID
/// is known for each row; a tag is not, so this protocol answers for a tag one
/// row at a time.
package protocol CollectionRowSource: IndexedChildSource {
  /// What the type of the row view says about the tags of the rows.
  var rowTagDeclaration: RowTagDeclaration { get }

  /// The tags that the row at `index` carries, innermost first. Reads them
  /// from the row's view value when the row's type allows it, and realizes the
  /// row when it does not.
  func rowTags(at index: Int) -> [SelectionTag]

  /// The rows that the element of the row at `index` makes. The ones with no
  /// tag of their own all have the ID of that element as their value.
  func rowsOfElement(at index: Int) -> Range<Int>

  /// The rows last seen with a tag of their own. It lasts as long as the
  /// element IDs do. `nil` for a source that has each row in memory.
  func rowValueIndex<Value: Hashable & Sendable>(
    of valueType: Value.Type
  ) -> RowValueIndex<Value>?
}

extension CollectionRowSource {
  package func rowsOfElement(at index: Int) -> Range<Int> { index..<(index + 1) }
}

/// Instrumentation (the F118 probe pattern): counts how many distinct
/// elements an indexed source actually *realizes* — resolves a child view
/// for — during a pass. Realization dominates hosted-collection frame cost,
/// so this is the counter that distinguishes a windowed collection (O(viewport)
/// realizations) from one that collapsed to full-dataset realization. Cache
/// hits are deliberately not counted: the per-source cache lives exactly one
/// resolve, so a pass's miss count *is* its realized-row count.
///
/// Armed by ``FeatureGate/collectionProbes`` (`SWIFTTUI_COLLECTION_PROBES`):
/// always on in DEBUG, opt-in in release. Disarmed, `recordRealization()` is a
/// static `Bool` read and a branch — this fires once per realized row, which is
/// why the check is a plain main-actor-isolated load rather than anything
/// synchronized. The run loop resets it at each frame head and samples it at
/// commit into the `realized_rows` column of `frame-diagnostics.tsv`.
package enum IndexedChildRealizationProbe {
  /// Whether the probe counts. Latched from the environment on first access;
  /// settable so a test can measure the disarmed path (DEBUG defaults armed,
  /// so an unarmed assertion has no other way to reach that state).
  private static let armed = Atomic<Bool>(FeatureGate.collectionProbes.initialIsEnabled())
  package static var isArmed: Bool {
    get { armed.load(ordering: .relaxed) }
    set { armed.store(newValue, ordering: .relaxed) }
  }

  /// Rows realized since the last ``reset()``. Always readable — the existing
  /// DEBUG suites assert on it directly and arming is additive to them.
  private static let _realizedChildCount = Atomic<Int>(0)
  package static var realizedChildCount: Int { _realizedChildCount.load(ordering: .relaxed) }

  /// The same count, or `nil` when the probe is disarmed. This is what the
  /// per-frame diagnostics sample reads: `nil` and `0` are opposite findings —
  /// no measurement was taken versus a pass that realized nothing — and the
  /// `realized_rows` column preserves the distinction rather than reporting an
  /// unconfigured run as a perfectly windowed one.
  package static var realizedChildCountIfArmed: Int? {
    isArmed ? realizedChildCount : nil
  }

  package static func recordRealization() {
    guard isArmed else {
      return
    }
    _realizedChildCount.add(1, ordering: .relaxed)
  }

  package static func reset() {
    _realizedChildCount.store(0, ordering: .relaxed)
  }
}

/// The identity artifacts a `ForEachIndexedChildSource` retains across
/// container resolves (F145): pure functions of (element ids, identity root,
/// entity scope), adopted only when all three match, so a rebuilt source over
/// unchanged data skips the per-element `EntityIdentity` mints and the
/// identity-path signature build — and shares the signature's storage box,
/// making downstream equivalence comparisons pointer-fast. Element caches are
/// deliberately NOT retained here: equal ids do not imply equal element
/// values, and realized rows capture the declaring frame's `ResolveContext`
/// (frame-scoped registries) — carrying them across frames is the
/// stale-draft-registry bug class.
private final class ForEachSourceIdentityArtifacts<ID: Hashable & Sendable>:
  RetainedIndexedChildSourceArtifacts
{
  let identityRoot: Identity
  let scope: StructuralPath
  let ids: [ID]
  let entityIdentities: [EntityIdentity]
  let duplicateEntityIssues: [RuntimeIssue]
  let aliases: [ID: Int]
  let signature: IndexedChildMeasurementSignature
  /// Per-element identities and selection tags, materialized once per id-set
  /// change instead of per call.
  ///
  /// `elementIdentity(at:)` built an `Identity` through `explicitID`, which
  /// runs `String(reflecting:)` plus per-character escaping every time; the
  /// collection containers and the windowed stack measurement called it in
  /// O(dataset) loops each resolve (register item D18). These are pure
  /// functions of (ids, identity root, entity scope) — the same triple the
  /// artifacts are already content-verified against — so retaining them is
  /// sound for exactly as long as retaining the identities themselves.
  let elementIdentities: [Identity]
  let selectionTags: [SelectionTag]
  /// Element index by id, so locating a selected row is a hash lookup rather
  /// than a scan of the whole dataset.
  let indexByID: [ID: Int]
  let tableColumnWidthRetention = TableColumnWidthRetention()
  /// The integer-range id-space witness these artifacts were verified over,
  /// when the minting (or a later element-wise-verified adopting) resolve
  /// proved one (R4-A). Non-nil means `ids == Array(range)` for the witness's
  /// range, so a resolve holding an equal witness adopts in O(1).
  var integerRangeIDWitness: IntegerRangeIDWitness?
  /// The ``RowValueIndex`` of the collection's selection value type.
  var rowValueIndex: AnyObject?
  var declaredFrameID: UInt64 = 0
  private lazy var elements = Set(entityIdentities)

  init(
    identityRoot: Identity,
    scope: StructuralPath,
    ids: [ID],
    entityIdentities: [EntityIdentity],
    previousAliases: [ID: Int],
    integerRangeIDWitness: IntegerRangeIDWitness? = nil
  ) {
    self.identityRoot = identityRoot
    self.scope = scope
    self.ids = ids
    self.entityIdentities = entityIdentities
    self.integerRangeIDWitness = integerRangeIDWitness
    var names = ForEachPathNames(ids: ids, previous: previousAliases)
    var duplicates: [RuntimeIssue] = []
    elementIdentities = zip(ids, entityIdentities).map { id, entity in
      let identity = identityRoot.child(names.component(for: id, occurrence: entity.occurrence))
      if entity.occurrence > 0 {
        duplicates.append(
          RuntimeIssue(
            severity: .warning, code: .Identity.duplicateEntity, origin: .app,
            message:
              "Duplicate entity id \(entity.debugDescription) at occurrence \(entity.occurrence)"
              + " in ForEach. Each element needs a unique id.",
            identity: identity))
      }
      return identity
    }
    aliases = names.aliases
    duplicateEntityIssues = duplicates
    // Derived from the element identities just built, so a fresh mint runs
    // the `explicitID` reflect-and-escape once per element, not twice.
    signature = IndexedChildMeasurementSignature(
      elementPaths: elementIdentities.lazy.map(\.path)
    )
    selectionTags = ids.map { SelectionTag(value: $0, includeOptional: true) }
    // Selection resolves to the first row carrying a given ID.
    indexByID = Dictionary(zip(ids, ids.indices), uniquingKeysWith: { first, _ in first })
  }

  func contains(_ element: EntityIdentity) -> Bool { elements.contains(element) }

  func matches(
    ids: [ID],
    identityRoot: Identity,
    scope: StructuralPath
  ) -> Bool {
    self.identityRoot == identityRoot
      && self.scope == scope
      && self.ids == ids
  }

  /// O(1) verify against a range-shaped resolve (R4-A): sound because both
  /// sides' witnesses each fully determine their ids arrays, so equal
  /// witnesses imply the element-wise `matches(ids:)` would have succeeded.
  func matches(
    integerRangeIDWitness witness: IntegerRangeIDWitness,
    identityRoot: Identity,
    scope: StructuralPath
  ) -> Bool {
    integerRangeIDWitness == witness
      && self.identityRoot == identityRoot
      && self.scope == scope
  }
}

/// The identity artifacts a ForEach resolve adopts (or mints) for its source:
/// the entity identities plus the per-element explicit identities, both pure
/// functions of (ids, identity root, entity scope).
package struct ForEachAdoptedIdentityArtifacts {
  package let entityIdentities: [EntityIdentity]
  package let elementIdentities: [Identity]
}

/// Adopts the retained identity artifacts for a ForEach source resolving
/// under `identityRoot` on the node currently under evaluation, minting and
/// retaining them when absent or stale.
///
/// The eager `ForEach.resolveElements` path shares the lazy containers'
/// cache through this seam: a re-resolve over unchanged data skips the
/// per-element `EntityIdentity` mints (a `String(reflecting:)` each) and the
/// `explicitID` reflect-and-escape identity builds, which the eager fork
/// otherwise pays for every element on every resolve of its host.
package func adoptedForEachIdentityArtifacts<ID: Hashable & Sendable>(
  ids: [ID],
  identityRoot: Identity
) -> ForEachAdoptedIdentityArtifacts {
  let scope = forEachEntityScope(identityRoot: identityRoot)
  let host = ViewNodeContext.current
  let retained =
    host?.retainedIndexedChildSourceArtifacts(
      forIdentityRoot: identityRoot
    ) as? ForEachSourceIdentityArtifacts<ID>
  if let retained, retained.matches(ids: ids, identityRoot: identityRoot, scope: scope) {
    IndexedChildSourceArtifactsProbe.recordAdoption()
    return .init(
      entityIdentities: retained.entityIdentities,
      elementIdentities: retained.elementIdentities
    )
  }
  IndexedChildSourceArtifactsProbe.recordFreshMint()
  let artifacts = ForEachSourceIdentityArtifacts(
    identityRoot: identityRoot,
    scope: scope,
    ids: ids,
    entityIdentities: makeEntityIdentities(ids: ids, scope: scope),
    previousAliases: retained?.aliases ?? [:]
  )
  host?.retainIndexedChildSourceArtifacts(
    artifacts,
    forIdentityRoot: identityRoot
  )
  return .init(
    entityIdentities: artifacts.entityIdentities,
    elementIdentities: artifacts.elementIdentities
  )
}

/// The data element being resolved by an indexed source. Its stable tag lets
/// animation distinguish a membership change from a change of viewport.
package struct IndexedRowContext: Sendable {
  @TaskLocal package static var current: IndexedRowContext?
  package let identity: Identity
  package let tag: SelectionTag
}

/// The lazy source behind a `ForEach` in a lazy container.
///
/// Two isolation domains use it. The frame head realizes elements:
/// `realizeChild(at:)` evaluates the row content against the live graph.
/// Layout reads only values: the frame-constant metadata below, fixed during
/// `init`, and the elements the head has published to `elements`. An element
/// layout needs before the head realized it becomes an
/// `IndexedChildRealizationRequest`, never a call back into the realizer's
/// session state.
package final class ForEachIndexedChildSource<Data, ID, Content>: IndexedChildSource
where Data: RandomAccessCollection, ID: Hashable & Sendable, Content: View {
  private let countStorage: Int
  private let identityRootStorage: Identity
  private let measurementSignatureStorage: IndexedChildMeasurementSignature
  private let duplicateEntityIssuesStorage: [RuntimeIssue]
  // Per-element identities, candidate selection tags, and the id index,
  // shared with the retained identity artifacts (pure functions of the ids;
  // see `ForEachSourceIdentityArtifacts`). Copied out at `init` so the
  // realization-free accessors read immutable values rather than the
  // session artifacts object.
  private let elementIdentitiesStorage: [Identity]
  private let selectionTagsStorage: [SelectionTag]
  private let indexByIDStorage: [ID: Int]
  private let tableColumnWidthRetentionStorage: TableColumnWidthRetention
  /// Elements the head realized, readable by layout.
  private let elements: IndexedElementStore
  /// The session-confined half that evaluates row content.
  private let realizer: ConfinedIndexedChildRealizer

  package init(
    data: Data,
    id: KeyPath<Data.Element, ID>,
    content: @escaping (Data.Element) -> Content,
    childContext: ResolveContext
  ) {
    let authoringScope = currentStateOwnerScope()
    let host = ViewNodeContext.current
    identityRootStorage = childContext.identity
    countStorage = data.count

    let scope = forEachEntityScope(identityRoot: childContext.identity)
    let retained =
      host?.retainedIndexedChildSourceArtifacts(
        forIdentityRoot: childContext.identity
      ) as? ForEachSourceIdentityArtifacts<ID>
    let witness =
      HostedCollectionResolveReuse.isEnabled
      ? integerRangeIDWitness(data: data, id: id) : nil

    let artifacts: ForEachSourceIdentityArtifacts<ID>
    let ids: [ID]
    if let retained, let witness,
      retained.matches(
        integerRangeIDWitness: witness,
        identityRoot: childContext.identity,
        scope: scope
      )
    {
      // R4-A fast path: the witness proves the retained ids array equal to
      // this resolve's WITHOUT materializing it — the O(N) keypath map and
      // the element-wise `==` verify both vanish from the per-resolve cost.
      IndexedChildSourceArtifactsProbe.recordAdoption()
      IndexedChildSourceArtifactsProbe.recordRangeWitnessAdoption()
      ids = retained.ids
      artifacts = retained
      Self.noteDeclared(retained, in: childContext)
    } else {
      ids = data.map { $0[keyPath: id] }
      if let retained,
        retained.matches(ids: ids, identityRoot: childContext.identity, scope: scope)
      {
        IndexedChildSourceArtifactsProbe.recordAdoption()
        // Stamp the witness onto artifacts that predate it (an eager-path
        // mint carries none): the element-wise verify just proved `ids` equal
        // to the retained array, and the witness was derived from this
        // resolve's data, so the two certify each other. Subsequent
        // range-shaped resolves adopt in O(1).
        if retained.integerRangeIDWitness == nil, let witness {
          retained.integerRangeIDWitness = witness
        }
        artifacts = retained
        Self.noteDeclared(retained, in: childContext)
      } else {
        IndexedChildSourceArtifactsProbe.recordFreshMint()
        artifacts = ForEachSourceIdentityArtifacts(
          identityRoot: childContext.identity,
          scope: scope,
          ids: ids,
          entityIdentities: makeEntityIdentities(ids: ids, scope: scope),
          previousAliases: retained?.aliases ?? [:],
          integerRangeIDWitness: witness
        )
        Self.noteDeclared(artifacts, in: childContext)
        host?.retainIndexedChildSourceArtifacts(
          artifacts,
          forIdentityRoot: childContext.identity
        )
        host?.forgetRowStates(under: childContext.identity, unless: artifacts.contains)
      }
    }
    measurementSignatureStorage = artifacts.signature
    duplicateEntityIssuesStorage = artifacts.duplicateEntityIssues
    elementIdentitiesStorage = artifacts.elementIdentities
    selectionTagsStorage = artifacts.selectionTags
    indexByIDStorage = artifacts.indexByID
    tableColumnWidthRetentionStorage = artifacts.tableColumnWidthRetention
    let elements = IndexedElementStore()
    self.elements = elements
    realizer = ConfinedIndexedChildRealizer(
      ForEachIndexedChildRealizer(
        data: data,
        id: id,
        ids: ids,
        entityIdentities: artifacts.entityIdentities,
        identityArtifacts: artifacts,
        content: content,
        childContext: childContext,
        authoringScope: authoringScope,
        mintHost: host,
        elements: elements
      )
    )
  }

  private static func noteDeclared(
    _ artifacts: ForEachSourceIdentityArtifacts<ID>, in context: ResolveContext
  ) {
    guard let frameID = context.viewGraph?.currentFrameID else { return }
    artifacts.declaredFrameID = frameID
  }

  // Everything nonisolated below reads `let` storage of Sendable type, fixed
  // during `init` and never written again, or the `Mutex`-guarded element
  // store. The compiler proves these reads race-free; nothing here touches
  // `content`, the resolve context, or the mint host.
  // The frame tail's layout worker legitimately holds the PREVIOUS frame's
  // retained index, whose resolved nodes still reference live sources, and
  // `RetainedInvalidationSummary` reads `identityRoot` off every one of them.
  nonisolated package var duplicateEntityIssues: [RuntimeIssue] {
    duplicateEntityIssuesStorage
  }

  nonisolated package var count: Int {
    countStorage
  }

  nonisolated package var identityRoot: Identity {
    identityRootStorage
  }

  nonisolated package var measurementSignature: IndexedChildMeasurementSignature {
    measurementSignatureStorage
  }

  nonisolated package var indexedChildRealizer: (any IndexedChildRealizer)? {
    realizer
  }

  nonisolated package func availableChild(at index: Int) -> ResolvedNode? {
    elements.child(at: index)
  }

  nonisolated package func availableChildElements(at index: Int) -> [ResolvedNode]? {
    elements.elements(at: index)
  }

  /// The realized element. Only the frame head realizes: layout reads
  /// through `availableChild(at:)`, and session callers through
  /// `realizeChild(at:)` (or `realizingChild(at:)` on any source).
  nonisolated package func child(at index: Int) -> ResolvedNode {
    guard let child = elements.child(at: index) else {
      preconditionFailure(unrealizedElementMessage(index))
    }
    return child
  }

  nonisolated package func childElements(at index: Int) -> [ResolvedNode] {
    guard let cells = elements.elements(at: index) else {
      preconditionFailure(unrealizedElementMessage(index))
    }
    return cells
  }

  /// Realization-free: pure function of the element id and the container's
  /// identity root, byte-identical to the identity `realizeChild(at:)`
  /// resolves the element under (interior re-identification aside — see the
  /// protocol requirement's note).
  nonisolated package func elementIdentity(at index: Int) -> Identity {
    elementIdentitiesStorage[index]
  }

  nonisolated package func elementSelectionTag(at index: Int) -> SelectionTag? {
    selectionTagsStorage[index]
  }

  nonisolated package func elementIndex(forSelectionTag tag: SelectionTag) -> Int? {
    guard let id = tag.value(as: ID.self) else {
      return nil
    }
    return indexByIDStorage[id]
  }

  nonisolated package var tableColumnWidthRetention: TableColumnWidthRetention? {
    tableColumnWidthRetentionStorage
  }

  /// The identity artifacts the confined realizer shares with the host
  /// node, or `nil` off the session.
  fileprivate var sessionIdentityArtifacts: ForEachSourceIdentityArtifacts<ID>? {
    (realizer.sessionRealizer() as? ForEachIndexedChildRealizer<Data, ID, Content>)?
      .identityArtifacts
  }
}

/// The session-confined half of a ``ForEachIndexedChildSource``: the row
/// data, content closure and declaring context that realization evaluates
/// against the live graph. The `Sendable` source names it by handle.
private final class ForEachIndexedChildRealizer<Data, ID, Content>:
  SessionIndexedChildRealizer
where Data: RandomAccessCollection, ID: Hashable & Sendable, Content: View {
  let data: Data
  let id: KeyPath<Data.Element, ID>
  let ids: [ID]
  let entityIdentities: [EntityIdentity]
  let identityArtifacts: ForEachSourceIdentityArtifacts<ID>
  let content: (Data.Element) -> Content
  let childContext: ResolveContext
  let authoringScope: StateOwnerScope?
  /// The node mid-evaluation when the lazy container declared this source.
  /// Realization runs later, from the frame head between layout passes,
  /// where `ViewNodeContext.current` is nil — so element mints anchor to
  /// this captured host instead (weak: a departed host means the container
  /// is already tearing down). Typed via the graph module directly — the
  /// authoring layer's `ViewNode` protocol shadows the graph's node class.
  weak var mintHost: SwiftTUIGraph.ViewNode?
  let elements: IndexedElementStore
  /// The tags of each row that an element makes, by element.
  private var rowTagsCache: [Int: [[SelectionTag]]] = [:]
  /// How many rows each element makes in a `List` or a `Table`. A stack asks
  /// for ``realizeChildElements(at:preferring:)``, whose number can differ for each element.
  private var rowsPerElement: Int { declaredViewCount(of: Content.self).fixedCount ?? 1 }
  lazy var rowTagDeclaration = SwiftTUIViews.rowTagDeclaration(of: Content.self)

  init(
    data: Data,
    id: KeyPath<Data.Element, ID>,
    ids: [ID],
    entityIdentities: [EntityIdentity],
    identityArtifacts: ForEachSourceIdentityArtifacts<ID>,
    content: @escaping (Data.Element) -> Content,
    childContext: ResolveContext,
    authoringScope: StateOwnerScope?,
    mintHost: SwiftTUIGraph.ViewNode?,
    elements: IndexedElementStore
  ) {
    self.data = data
    self.id = id
    self.ids = ids
    self.entityIdentities = entityIdentities
    self.identityArtifacts = identityArtifacts
    self.content = content
    self.childContext = childContext
    self.authoringScope = authoringScope
    self.mintHost = mintHost
    self.elements = elements
  }

  private func iteration(at index: Int) -> ForEachIteration<Data.Element> {
    let element = data[data.index(data.startIndex, offsetBy: index)]
    return makeForEachIteration(
      element: element,
      id: element[keyPath: id],
      offset: index,
      occurrence: entityIdentities[index].occurrence,
      entityIdentity: entityIdentities[index],
      elementIdentity: identityArtifacts.elementIdentities[index],
      in: childContext,
      authoringScope: authoringScope,
      suppressStructuralLifecycle: true
    )
  }

  func realizeChild(at index: Int, preferring _: ConfinedValueTable?) -> ResolvedNode {
    if let realized = elements.child(at: index) {
      return realized
    }

    let realize = { [self] () -> ResolvedNode in
      IndexedChildRealizationProbe.recordRealization()
      let row = HostedRow(
        identityRoot: identityArtifacts.identityRoot,
        element: entityIdentities[index]
      )
      if let mintHost {
        childContext.viewGraph?.restoreRowState(of: row, hostedBy: mintHost)
      }
      let iteration = iteration(at: index)
      let view = iteration.makeView(content)
      // Keep the tags now, so that a collection that reads them does not
      // call the row closure again.
      if !rowTagDeclaration.valueTypes.isEmpty, rowTagDeclaration.isReadableFromValue {
        rowTagsCache[index] = SwiftTUIViews.rowTags(of: view, rowCount: rowsPerElement)
      }
      let rowContext = IndexedRowContext(
        identity: iteration.context.identity,
        tag: identityArtifacts.selectionTags[index]
      )
      let normalized = IndexedRowContext.$current.withValue(rowContext) {
        iteration.resolve(view, rebuilding: content)
      }
      // The realized element joins no children array — the container's
      // resolved node keeps its lazy source instead of child nodes — so the
      // mint would strand alive in the store when the container departs (the
      // F04/F91 teardown-coherence leak; the gallery collections-tab
      // warning). The captured resolve-lifetime scope supplies the live
      // declaration host and owns this detached result there.
      childContext.viewGraph?.reportDetachedResolvedLifetimeResult(normalized)
      childContext.viewGraph?.noteRealizedRow(row, resolvedAs: normalized)
      elements.publishChild(normalized, at: index)
      return normalized
    }
    if let graph = childContext.viewGraph {
      return graph.withCapturedResolveLifetimeScope(hostedBy: mintHost) {
        realize()
      }
    }
    return realize()
  }

  func realizeChildElements(at index: Int, preferring table: ConfinedValueTable?)
    -> [ResolvedNode]
  {
    if let realized = elements.elements(at: index) {
      return realized
    }

    // `realizeChild(at:)` realizes, entity-attaches, and hosted-detached-
    // anchors the element mint; splicing here only decides how many stack
    // cells it contributes (mirroring `ForEach.resolveElements`' EmptyView-
    // drop and group-splice arms, which the eager path applies at the same
    // seam).
    let realized = realizeChild(at: index, preferring: table)
    let flattened = iteration(at: index).consume(
      realized,
      as: .declaredChildren,
      reportDetachedGroup: false
    )
    elements.publishElements(flattened, at: index)
    return flattened
  }

  func rowTags(at index: Int, row: Int) -> [SelectionTag] {
    guard rowTagDeclaration.canCarryTags else { return [] }
    let rows: [[SelectionTag]]
    if let cached = rowTagsCache[index] {
      rows = cached
    } else if rowTagDeclaration.isReadableFromValue {
      rows = SwiftTUIViews.rowTags(
        of: iteration(at: index).makeView(content), rowCount: rowsPerElement)
    } else {
      rows =
        rowsPerElement == 1
        ? [tagsOfRealizedRow(realizeChild(at: index, preferring: nil))]
        : realizeChildElements(at: index, preferring: nil).map(tagsOfRealizedRow)
    }
    rowTagsCache[index] = rows
    return rows.indices.contains(row) ? rows[row] : []
  }
}

/// The trap message for reading an element through the value-only accessors
/// before the frame head realized it: a framework bug, since layout reads
/// through `availableChild(at:)` and session callers realize first.
private func unrealizedElementMessage(_ index: Int) -> String {
  "indexed element \(index) was read before the frame head realized it; layout reads "
    + "elements through availableChild(at:), session callers through realizingChild(at:)"
}

extension ForEachIndexedChildSource: CollectionRowSource {
  package var rowTagDeclaration: RowTagDeclaration {
    guard
      let realizer = realizer.sessionRealizer() as? ForEachIndexedChildRealizer<Data, ID, Content>
    else {
      preconditionFailure("Row tags were read off the session that owns this source.")
    }
    return realizer.rowTagDeclaration
  }

  package func rowTags(at index: Int) -> [SelectionTag] { rowTags(at: index, row: 0) }

  /// The tags of one of the rows that the element at `index` makes.
  func rowTags(at index: Int, row: Int) -> [SelectionTag] {
    guard
      let realizer = realizer.sessionRealizer() as? ForEachIndexedChildRealizer<Data, ID, Content>
    else {
      preconditionFailure("Row tags were read off the session that owns this source.")
    }
    return realizer.rowTags(at: index, row: row)
  }

  package func rowValueIndex<Value: Hashable & Sendable>(
    of _: Value.Type
  ) -> RowValueIndex<Value>? {
    guard let identityArtifacts = sessionIdentityArtifacts else { return nil }
    if let index = identityArtifacts.rowValueIndex as? RowValueIndex<Value> { return index }
    let index = RowValueIndex<Value>()
    identityArtifacts.rowValueIndex = index
    return index
  }
}

/// A `List`/`Table` row source: the base source's elements with the hosted
/// row chrome applied by `transform`.
///
/// Like `ForEachIndexedChildSource`, the frame head realizes rows and layout
/// reads the published values. Table column-width application is layout
/// state and lives with the published rows.
package final class HostedCollectionIndexedChildSource: IndexedChildSource {
  private let base: any IndexedChildSource
  /// Realized rows as the transform built them (each hosted cell framed at
  /// its own width), read back re-framed at the applied table widths. Width
  /// applications never rewrite the realized rows, so a discovery pass can
  /// read any realized row's own width again (STUI-1230).
  private let rows: IndexedElementStore
  /// The session-confined half that applies the row chrome.
  private let realizer: ConfinedIndexedChildRealizer

  package init(
    base: any IndexedChildSource,
    transform: @escaping (ResolvedNode, Int) -> ResolvedNode
  ) {
    self.base = base
    let rows = IndexedElementStore()
    self.rows = rows
    realizer = ConfinedIndexedChildRealizer(
      HostedCollectionRowRealizer(base: base, transform: transform, rows: rows)
    )
  }

  nonisolated package var duplicateEntityIssues: [RuntimeIssue] { base.duplicateEntityIssues }
  nonisolated package var count: Int { base.count }
  nonisolated package var identityRoot: Identity { base.identityRoot }
  nonisolated package var measurementSignature: IndexedChildMeasurementSignature {
    base.measurementSignature
  }

  nonisolated package var indexedChildRealizer: (any IndexedChildRealizer)? {
    realizer
  }

  nonisolated package func availableChild(at index: Int) -> ResolvedNode? {
    rows.child(at: index)
  }

  nonisolated package func availableChildElements(at index: Int) -> [ResolvedNode]? {
    rows.child(at: index).map { [$0] }
  }

  /// The realized row. Only the frame head realizes; see
  /// `ForEachIndexedChildSource.child(at:)`.
  nonisolated package func child(at index: Int) -> ResolvedNode {
    guard let row = rows.child(at: index) else {
      preconditionFailure(unrealizedElementMessage(index))
    }
    return row
  }

  nonisolated package func childElements(at index: Int) -> [ResolvedNode] {
    [child(at: index)]
  }

  nonisolated package func elementIdentity(at index: Int) -> Identity {
    base.elementIdentity(at: index)
  }

  nonisolated package func elementSelectionTag(at index: Int) -> SelectionTag? {
    base.elementSelectionTag(at: index)
  }

  nonisolated package func elementIndex(forSelectionTag tag: SelectionTag) -> Int? {
    base.elementIndex(forSelectionTag: tag)
  }

  nonisolated package var tableColumnWidthRetention: TableColumnWidthRetention? {
    base.tableColumnWidthRetention
  }

  nonisolated package func beginHostedTableColumnDiscovery() {
    rows.beginTableColumnDiscovery()
  }

  nonisolated package func applyHostedTableColumnWidths(_ widths: [Int]) {
    rows.applyTableColumnWidths(widths)
  }

}

/// The session-confined half of a ``HostedCollectionIndexedChildSource``.
private final class HostedCollectionRowRealizer: SessionIndexedChildRealizer {
  private let base: any IndexedChildSource
  private let transform: (ResolvedNode, Int) -> ResolvedNode
  private let rows: IndexedElementStore

  init(
    base: any IndexedChildSource,
    transform: @escaping (ResolvedNode, Int) -> ResolvedNode,
    rows: IndexedElementStore
  ) {
    self.base = base
    self.transform = transform
    self.rows = rows
  }

  func realizeChild(at index: Int, preferring table: ConfinedValueTable?) -> ResolvedNode {
    if rows.rawChild(at: index) == nil {
      rows.publishChild(
        transform(base.realizingChild(at: index, preferring: table), index),
        at: index
      )
    }
    guard let row = rows.child(at: index) else {
      preconditionFailure(unrealizedElementMessage(index))
    }
    return row
  }

  func realizeChildElements(at index: Int, preferring table: ConfinedValueTable?)
    -> [ResolvedNode]
  {
    [realizeChild(at: index, preferring: table)]
  }
}

extension ForEach {
  /// The rows of a collection that this `ForEach` makes, when the content of
  /// each element declares `rowsPerElement` views.
  func rowSource(rowsPerElement: Int, in context: ResolveContext) -> any CollectionRowSource {
    let elements = ForEachIndexedChildSource(
      data: data, id: id, content: content, childContext: context)
    return rowsPerElement == 1
      ? elements : ElementRowSource(elements: elements, rowsPerElement: rowsPerElement)
  }
}

extension ForEach: IndexedChildSourceView {
  package func indexedChildSource(
    in childContext: ResolveContext
  ) -> (any IndexedChildSource)? {
    ForEachIndexedChildSource(
      data: data,
      id: id,
      content: content,
      childContext: childContext
    )
  }
}
