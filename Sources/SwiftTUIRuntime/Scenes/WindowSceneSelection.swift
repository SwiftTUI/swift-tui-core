public import SwiftTUICore
import SwiftTUIViews

@_spi(Launch) public func collectWindowSceneDescriptors<S: Scene>(
  from scene: S
) -> [SceneDescriptor] {
  collectSceneDescriptors(from: scene)
}

@_spi(Launch) public struct SelectedWindowScene {
  @_spi(Launch) public let descriptor: SceneDescriptor
  @_spi(Launch) public let rootIdentity: Identity

  package let placement: TerminalPlacement
  private let makeRunLoopClosure:
    (
      String,
      SceneSessionResources,
      SceneStateStore<SceneSessionState>,
      FocusTracker,
      LiveViewGraphRegistry
    ) throws -> any SceneRunLoopHandle

  package init<Content: View>(
    descriptor: SceneDescriptor,
    configuration: WindowSceneConfiguration<Content>
  ) {
    placement = configuration.placement
    self.descriptor = descriptor
    rootIdentity = configuration.rootIdentity
    makeRunLoopClosure = { sessionName, resources, sceneStateStore, focusTracker, liveGraphs in
      try SceneSession.makeRunLoop(
        configuration: configuration,
        sessionName: sessionName,
        sceneStateStore: sceneStateStore,
        focusTracker: focusTracker,
        resources: resources,
        liveGraphs: liveGraphs
      )
    }
  }

  /// Builds this scene's run loop on `resources` without running it, for an
  /// owner that runs the same loop several times (``TerminalSession``).
  package func makeRunLoop(
    sessionName: String,
    resources: SceneSessionResources,
    sceneStateStore: SceneStateStore<SceneSessionState>,
    focusTracker: FocusTracker,
    liveGraphs: LiveViewGraphRegistry = .init()
  ) throws -> any SceneRunLoopHandle {
    try makeRunLoopClosure(sessionName, resources, sceneStateStore, focusTracker, liveGraphs)
  }

  @_spi(Launch) public var identifier: WindowIdentifier {
    descriptor.id
  }

  @_spi(Launch) public var title: String? {
    descriptor.title
  }

  @_spi(Launch) public var isDefault: Bool {
    descriptor.isDefault
  }

  /// Runs this scene on caller-built resources with caller-owned state.
  ///
  /// Deprecated in favor of ``TerminalSession`` and a ``TerminalTransport``
  /// (``StreamTransport`` for a remote terminal), which own the scene's state
  /// and focus across runs and build the resources themselves. This entry
  /// point stays as the shim the remaining runners (secondary PTY scenes,
  /// WebHost, WASI) and `TerminalSession` itself go through. It is not yet
  /// marked `@available(*, deprecated)`: the warnings-as-errors gate would
  /// fail on those in-repo callers until they move.
  @_spi(Launch) public func run(
    sessionName: String,
    resources: SceneSessionResources,
    sceneStateStore: SceneStateStore<SceneSessionState>,
    focusTracker: FocusTracker
  ) async throws -> RunLoopResult<SceneSessionState> {
    try await makeRunLoopClosure(
      sessionName,
      resources,
      sceneStateStore,
      focusTracker,
      .init()
    ).run()
  }

  package func run(
    sessionName: String,
    resources: SceneSessionResources,
    sceneStateStore: SceneStateStore<SceneSessionState>,
    focusTracker: FocusTracker,
    liveGraphs: LiveViewGraphRegistry
  ) async throws -> RunLoopResult<SceneSessionState> {
    try await makeRunLoopClosure(
      sessionName,
      resources,
      sceneStateStore,
      focusTracker,
      liveGraphs
    ).run()
  }
}

@_spi(Launch) public func collectWindowSceneSelections<S: Scene>(
  from scene: S
) -> [SelectedWindowScene] {
  var visitor = SelectedWindowSceneCollector()
  _ = traverseWindowScenes(
    scene,
    visitor: &visitor
  )
  return visitor.selections
}

private struct SelectedWindowSceneCollector: WindowSceneVisitor {
  var selections: [SelectedWindowScene] = []

  mutating func visit<Content: View>(
    _ scene: WindowGroup<Content>,
    isDefault: Bool
  ) -> SceneTraversalControl {
    selections.append(
      SelectedWindowScene(
        descriptor: scene.sceneDescriptor(isDefault: isDefault),
        configuration: scene.windowSceneConfiguration()
      )
    )
    return .continue
  }
}

/// Reject ambiguous addressing before a runner selects a scene or opens a host.
package func validateWindowSceneIdentifiers(_ descriptors: [SceneDescriptor]) throws {
  var identifiers: Set<WindowIdentifier> = []
  for descriptor in descriptors {
    guard identifiers.insert(descriptor.id).inserted else {
      throw AppLaunchError.duplicateSceneIdentifier(descriptor.id)
    }
  }
}
