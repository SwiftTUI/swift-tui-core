import Synchronization

public struct RuntimeRegistrationDiagnostics: Equatable, Sendable {
  public var pointerHandlerCount: Int
  public var pointerHoverHandlerCount: Int
  public var gestureRecognizerCount: Int
  public var gestureStateBindingCount: Int
  private var publicationStorage: RuntimeRegistrationPublicationDiagnosticsStorage
  package var publication: RuntimeRegistrationPublicationDiagnostics {
    get {
      publicationStorage.value
    }
    set {
      publicationStorage.value = newValue
    }
  }

  public init(
    pointerHandlerCount: Int = 0,
    pointerHoverHandlerCount: Int = 0,
    gestureRecognizerCount: Int = 0,
    gestureStateBindingCount: Int = 0
  ) {
    self.pointerHandlerCount = pointerHandlerCount
    self.pointerHoverHandlerCount = pointerHoverHandlerCount
    self.gestureRecognizerCount = gestureRecognizerCount
    self.gestureStateBindingCount = gestureStateBindingCount
    self.publicationStorage = .init(value: .init())
  }
}

// Keep package-only publication diagnostics out of the public synthesized
// `RuntimeRegistrationDiagnostics` equality contract.
private struct RuntimeRegistrationPublicationDiagnosticsStorage: Equatable, Sendable {
  var value: RuntimeRegistrationPublicationDiagnostics

  static func == (
    lhs: RuntimeRegistrationPublicationDiagnosticsStorage,
    rhs: RuntimeRegistrationPublicationDiagnosticsStorage
  ) -> Bool {
    true
  }
}

/// Identity of one concrete runtime-registration publication target.
///
/// A `RuntimeRegistrationSet` is a value aggregate over reference-typed member
/// registries. Lifetime-safe member tokens, in the aggregate's canonical
/// fan-out order, distinguish the persistent target a committed fingerprint
/// describes from a fresh ResolveContext set that starts empty. Each registry
/// mints its token once at creation from a process-wide atomic counter, so a
/// token stays unique after its registry is released and no shared table maps
/// registries to tokens.
package struct RuntimeRegistrationTargetIdentity: Equatable, Sendable {
  private let memberTokens: [RuntimeRegistryIdentityToken]

  fileprivate init(registries: [any RuntimeRegistry]) {
    memberTokens = registries.map(\.registryIdentityToken)
  }
}

package struct RuntimeRegistryIdentityToken: Equatable, Sendable {
  let rawValue: UInt64

  private static let nextRawValue = Atomic<UInt64>(0)

  /// Mints a fresh token. Safe from any isolation domain; traps on overflow.
  package static func issue() -> Self {
    Self(rawValue: nextRawValue.add(1, ordering: .relaxed).newValue)
  }
}

package struct RuntimeRegistrationSet {
  package let actionRegistry: ActionRegistry?
  package let keyHandlerRegistry: KeyHandlerRegistry?
  package let terminationRegistry: TerminationRegistry?
  package let pointerHandlerRegistry: PointerHandlerRegistry?
  package let gestureRegistry: GestureRegistry?
  package let gestureStateRegistry: GestureStateRegistry?
  package let defaultFocusRegistry: DefaultFocusRegistry?
  package let focusBindingRegistry: FocusBindingRegistry?
  package let focusedValuesRegistry: FocusedValuesRegistry?
  package let scrollPositionRegistry: ScrollPositionRegistry?
  package let lifecycleRegistry: LifecycleRegistry?
  package let taskRegistry: TaskRegistry?
  package let preferenceObservationRegistry: PreferenceObservationRegistry?
  package let dropDestinationRegistry: DropDestinationRegistry?

  /// Every present member registry in canonical fan-out order. All bulk
  /// lifecycle operations (reset, subtree removal, restore, fingerprinting,
  /// frame-drop blockers) iterate this list, so a member participates in
  /// every fan-out by construction. `RuntimeRegistrationKindTotalityTests`
  /// asserts the list covers every ``RuntimeRegistrationKind`` exactly once
  /// for a `scratch()` set.
  package let allRegistries: [any RuntimeRegistry]

  /// The `isEffectRegistry` subset of ``allRegistries``, precomputed so the
  /// per-node effect-republication walk (every live node, every commit) does
  /// not re-filter the full registry list per node (F63).
  package let effectRegistries: [any RuntimeRegistry]

  package init(
    actionRegistry: ActionRegistry? = nil,
    keyHandlerRegistry: KeyHandlerRegistry? = nil,
    terminationRegistry: TerminationRegistry? = nil,
    pointerHandlerRegistry: PointerHandlerRegistry? = nil,
    gestureRegistry: GestureRegistry? = nil,
    gestureStateRegistry: GestureStateRegistry? = nil,
    defaultFocusRegistry: DefaultFocusRegistry? = nil,
    focusBindingRegistry: FocusBindingRegistry? = nil,
    focusedValuesRegistry: FocusedValuesRegistry? = nil,
    scrollPositionRegistry: ScrollPositionRegistry? = nil,
    lifecycleRegistry: LifecycleRegistry? = nil,
    taskRegistry: TaskRegistry? = nil,
    preferenceObservationRegistry: PreferenceObservationRegistry? = nil,
    dropDestinationRegistry: DropDestinationRegistry? = nil
  ) {
    self.actionRegistry = actionRegistry
    self.keyHandlerRegistry = keyHandlerRegistry
    self.terminationRegistry = terminationRegistry
    self.pointerHandlerRegistry = pointerHandlerRegistry
    self.gestureRegistry = gestureRegistry
    self.gestureStateRegistry = gestureStateRegistry
    self.defaultFocusRegistry = defaultFocusRegistry
    self.focusBindingRegistry = focusBindingRegistry
    self.focusedValuesRegistry = focusedValuesRegistry
    self.scrollPositionRegistry = scrollPositionRegistry
    self.lifecycleRegistry = lifecycleRegistry
    self.taskRegistry = taskRegistry
    self.preferenceObservationRegistry = preferenceObservationRegistry
    self.dropDestinationRegistry = dropDestinationRegistry
    let members: [(any RuntimeRegistry)?] = [
      actionRegistry,
      keyHandlerRegistry,
      terminationRegistry,
      pointerHandlerRegistry,
      gestureRegistry,
      gestureStateRegistry,
      defaultFocusRegistry,
      focusBindingRegistry,
      focusedValuesRegistry,
      scrollPositionRegistry,
      lifecycleRegistry,
      taskRegistry,
      preferenceObservationRegistry,
      dropDestinationRegistry,
    ]
    allRegistries = members.compactMap { $0 }
    effectRegistries = allRegistries.filter(\.isEffectRegistry)
  }

  package static func scratch() -> RuntimeRegistrationSet {
    RuntimeRegistrationSet(
      actionRegistry: ActionRegistry(),
      keyHandlerRegistry: KeyHandlerRegistry(),
      terminationRegistry: TerminationRegistry(),
      pointerHandlerRegistry: PointerHandlerRegistry(),
      gestureRegistry: GestureRegistry(),
      gestureStateRegistry: GestureStateRegistry(),
      defaultFocusRegistry: DefaultFocusRegistry(),
      focusBindingRegistry: FocusBindingRegistry(),
      focusedValuesRegistry: FocusedValuesRegistry(),
      scrollPositionRegistry: ScrollPositionRegistry(),
      lifecycleRegistry: LifecycleRegistry(),
      taskRegistry: TaskRegistry(),
      preferenceObservationRegistry: PreferenceObservationRegistry(),
      dropDestinationRegistry: DropDestinationRegistry()
    )
  }

  /// A scratch whose member shape mirrors `target`: a member is present here
  /// exactly where `target` has one.
  ///
  /// The publication oracle compares a scoped restore against a scratch full
  /// rebuild, and that comparison is only meaningful over registries the live
  /// target actually has. Members are optional — a host installs the
  /// registries it needs, and a bare `ResolveContext` (every `DefaultRenderer`
  /// stress render) installs none — while ``scratch()`` always builds all
  /// fifteen. Comparing a sparse target against a full scratch reports every
  /// registration of every absent kind as `live=0 rebuilt=1`, which is not a
  /// publication defect: publishing into a registry the target does not have
  /// is a no-op by construction, so a scoped restore cannot diverge there.
  /// Mirroring the membership keeps the oracle strict over the registries that
  /// exist and silent about the ones that cannot.
  package static func scratch(
    mirroringMembershipOf target: RuntimeRegistrationSet
  ) -> RuntimeRegistrationSet {
    RuntimeRegistrationSet(
      actionRegistry: target.actionRegistry.map { _ in ActionRegistry() },
      keyHandlerRegistry: target.keyHandlerRegistry.map { _ in KeyHandlerRegistry() },
      terminationRegistry: target.terminationRegistry.map { _ in TerminationRegistry() },
      pointerHandlerRegistry: target.pointerHandlerRegistry.map { _ in
        PointerHandlerRegistry()
      },
      gestureRegistry: target.gestureRegistry.map { _ in GestureRegistry() },
      gestureStateRegistry: target.gestureStateRegistry.map { _ in GestureStateRegistry() },
      defaultFocusRegistry: target.defaultFocusRegistry.map { _ in DefaultFocusRegistry() },
      focusBindingRegistry: target.focusBindingRegistry.map { _ in FocusBindingRegistry() },
      focusedValuesRegistry: target.focusedValuesRegistry.map { _ in FocusedValuesRegistry() },
      scrollPositionRegistry: target.scrollPositionRegistry.map { _ in
        ScrollPositionRegistry()
      },
      lifecycleRegistry: target.lifecycleRegistry.map { _ in LifecycleRegistry() },
      taskRegistry: target.taskRegistry.map { _ in TaskRegistry() },
      preferenceObservationRegistry: target.preferenceObservationRegistry.map { _ in
        PreferenceObservationRegistry()
      },
      dropDestinationRegistry: target.dropDestinationRegistry.map { _ in DropDestinationRegistry() }
    )
  }

  package var targetIdentity: RuntimeRegistrationTargetIdentity {
    RuntimeRegistrationTargetIdentity(registries: allRegistries)
  }
}
