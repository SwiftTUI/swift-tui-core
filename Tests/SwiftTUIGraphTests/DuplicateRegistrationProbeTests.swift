import Testing

@testable import SwiftTUIGraph

/// Locks the duplicate-registration alarm (F104): the single-handler-per-
/// identity families (action, bare key handler and drop destination) overwrite on a second
/// registration within one capture session. Last-write-wins stays the
/// contract; these tests pin that the overwrite now raises the
/// `duplicateRegistrationOverwriteCount` soundness alarm — and, just as
/// load-bearing, that the designed accumulation shapes (fresh capture
/// sessions and distinct identities) do not raise it.
@MainActor
@Suite("Duplicate registration probe", .serialized)
struct DuplicateRegistrationProbeTests {
  /// Arms the probe on `graph`'s current frame and restores every probe
  /// global it touches, so the alarm state never leaks into unrelated suites.
  /// The duplicate check asks the recording node's own graph whether the frame
  /// is sampled, so the graph must be the one that owns the node.
  private func withArmedProbe(
    on graph: ViewGraph? = nil,
    _ body: () throws -> Void
  ) rethrows {
    let enabled = SoundnessProbeConfiguration.isEnabled
    let traceEnabled = SoundnessProbeConfiguration.isTraceEnabled
    let count = SoundnessProbeConfiguration.duplicateRegistrationOverwriteCount
    let detail = SoundnessProbeConfiguration.lastViolationDetail
    let detailsByKind = SoundnessProbeConfiguration.lastViolationDetailByKind
    defer {
      SoundnessProbeConfiguration.isEnabled = enabled
      SoundnessProbeConfiguration.isTraceEnabled = traceEnabled
      SoundnessProbeConfiguration.duplicateRegistrationOverwriteCount = count
      SoundnessProbeConfiguration.lastViolationDetail = detail
      SoundnessProbeConfiguration.lastViolationDetailByKind = detailsByKind
    }
    SoundnessProbeConfiguration.isEnabled = true
    SoundnessProbeConfiguration.isTraceEnabled = false
    graph?.frameSampling.soundnessOracles = true
    try body()
  }

  private var alarmCount: Int {
    SoundnessProbeConfiguration.duplicateRegistrationOverwriteCount
  }

  @Test("explicit assistive composition retains the primitive and preceding operations")
  func composedActionsDoNotOverwriteContributions() {
    let identity = testIdentity("Root", "Custom")
    let (graph, node) = RegistrationKindDriver.makeRecordingGraphAndNode(identity: identity)
    let registry = ActionRegistry()
    var calls = 0
    withArmedProbe(on: graph) {
      let before = alarmCount
      ViewNodeContext.withValue(node) {
        registry.register(
          identity: identity,
          handler: {
            calls += 1
            return true
          })
        registry.composeAccessibility(
          identity: identity, preservingExisting: false, followUpInvalidationIdentity: nil
        ) {
          guard $0 == .increment else { return nil }
          calls += 10
          return .changed
        }
        registry.composeAccessibility(
          identity: identity, preservingExisting: false, followUpInvalidationIdentity: nil
        ) {
          guard $0 == .custom("Reset") else { return nil }
          calls += 100
          return .changed
        }
      }
      #expect(alarmCount == before)
      #expect(registry.dispatchAccessibility(identity: identity, action: .activate) == .changed)
      #expect(registry.dispatchAccessibility(identity: identity, action: .increment) == .changed)
      #expect(
        registry.dispatchAccessibility(identity: identity, action: .custom("Reset")) == .changed)
      #expect(calls == 111)
      #expect(registry.hasActivationHandler(identity: identity))
      #expect(node.registeredHandlers.action.registrations[identity]?.hasActivationHandler == true)
      ViewNodeContext.withValue(node) {
        registry.composeAccessibility(
          identity: identity, preservingExisting: false, followUpInvalidationIdentity: nil
        ) {
          guard $0 == .decrement else { return nil }
          calls += 1000
          return .changed
        }
      }
      #expect(
        registry.dispatchAccessibility(identity: identity, action: .increment) == .unsupported)
      #expect(
        registry.dispatchAccessibility(identity: identity, action: .custom("Reset")) == .unsupported
      )
      #expect(registry.dispatchAccessibility(identity: identity, action: .decrement) == .changed)
      #expect(calls == 1111)
      #expect(!registry.hasActivationHandler(identity: identity))
      #expect(node.registeredHandlers.action.registrations[identity]?.hasActivationHandler == false)
      let restored = ActionRegistry()
      restored.restore(node.registeredHandlers.action.registrations)
      #expect(!restored.hasActivationHandler(identity: identity))
      #expect(restored.dispatchAccessibility(identity: identity, action: .decrement) == .changed)
      #expect(calls == 2111)
      #expect(alarmCount == before)
    }
  }

  @Test("a second same-identity action record within one capture session raises the alarm")
  func actionDoubleRecordRaisesAlarm() {
    let identity = testIdentity("Root", "Button")
    let (graph, node) = RegistrationKindDriver.makeRecordingGraphAndNode(identity: identity)
    withArmedProbe(on: graph) {
      let before = alarmCount
      ViewNodeContext.withValue(node) {
        node.recordActionRegistration(
          identity: identity, handler: { false }, followUpInvalidationIdentity: nil
        )
        #expect(alarmCount == before, "the first record must not alarm")
        node.recordActionRegistration(
          identity: identity, handler: { true }, followUpInvalidationIdentity: nil
        )
      }
      #expect(alarmCount == before + 1)
      #expect(SoundnessProbeConfiguration.lastViolationDetail?.contains("action handler") == true)
    }
  }

  @Test("distinct-identity action records within one capture session do not alarm")
  func distinctIdentityActionRecordsDoNotAlarm() {
    let (graph, node) = RegistrationKindDriver.makeRecordingGraphAndNode(
      identity: testIdentity("Root"))
    withArmedProbe(on: graph) {
      let before = alarmCount
      ViewNodeContext.withValue(node) {
        node.recordActionRegistration(
          identity: testIdentity("Root", "A"), handler: { false },
          followUpInvalidationIdentity: nil
        )
        node.recordActionRegistration(
          identity: testIdentity("Root", "B"), handler: { false },
          followUpInvalidationIdentity: nil
        )
      }
      #expect(alarmCount == before)
    }
  }

  @Test("re-recording the same identity in a fresh capture session does not alarm")
  func freshCaptureSessionDoesNotAlarm() {
    let identity = testIdentity("Root", "Button")
    let (graph, node) = RegistrationKindDriver.makeRecordingGraphAndNode(identity: identity)
    withArmedProbe(on: graph) {
      let before = alarmCount
      ViewNodeContext.withValue(node) {
        node.recordActionRegistration(
          identity: identity, handler: { false }, followUpInvalidationIdentity: nil
        )
      }
      // Entering a new capture session resets the node's record; the same
      // identity re-registering here is a normal re-resolve, not a collision.
      ViewNodeContext.withValue(node) {
        node.recordActionRegistration(
          identity: identity, handler: { false }, followUpInvalidationIdentity: nil
        )
      }
      #expect(alarmCount == before)
    }
  }

  @Test("stacked key-press contributions at one identity do not alarm")
  func stackedKeyPressContributionsDoNotAlarm() {
    let identity = testIdentity("Root", "Field")
    let (graph, node) = RegistrationKindDriver.makeRecordingGraphAndNode(identity: identity)
    withArmedProbe(on: graph) {
      let before = alarmCount
      ViewNodeContext.withValue(node) {
        node.recordKeyPressHandlerRegistration(identity: identity, ordinal: 0) { _ in false }
        node.recordKeyPressHandlerRegistration(identity: identity, ordinal: 0) { _ in false }
      }
      #expect(alarmCount == before, "contributed families append by design")
    }
  }

  @Test("a second same-scope drop-destination record raises the alarm")
  func dropDestinationDoubleRecordRaisesAlarm() {
    let scope = testIdentity("Root", "Scope")
    let (graph, node) = RegistrationKindDriver.makeRecordingGraphAndNode(identity: scope)
    withArmedProbe(on: graph) {
      let before = alarmCount
      ViewNodeContext.withValue(node) {
        node.recordDropDestinationRegistration(
          DropDestinationRegistrySnapshot(handlersByScope: [scope: { _, _ in true }])
        )
        node.recordDropDestinationRegistration(
          DropDestinationRegistrySnapshot(handlersByScope: [scope: { _, _ in false }])
        )
      }
      #expect(alarmCount == before + 1)
      #expect(
        SoundnessProbeConfiguration.lastViolationDetail?.contains("drop destination") == true
      )
    }
  }

  @Test("an out-of-session refresh over last frame's record entry does not alarm")
  func outOfSessionRefreshDoesNotAlarm() {
    // The F63 toolbar-refresh path (`ViewGraph.refreshActionRegistration`)
    // writes into a dormant node's persistent record, where the existing
    // entry is the PREVIOUS frame's registration — designed refresh, not a
    // collision. The alarm is gated on an active capture session.
    let identity = testIdentity("Root", "Toolbar", "Layout")
    let (graph, node) = RegistrationKindDriver.makeRecordingGraphAndNode(identity: identity)
    withArmedProbe(on: graph) {
      let before = alarmCount
      ViewNodeContext.withValue(node) {
        node.recordActionRegistration(
          identity: identity, handler: { false }, followUpInvalidationIdentity: nil
        )
      }
      node.recordActionRegistration(
        identity: identity, handler: { true }, followUpInvalidationIdentity: nil
      )
      #expect(alarmCount == before)
    }
  }

  @Test("an unarmed probe never alarms on a genuine duplicate")
  func unarmedProbeStaysSilent() {
    let identity = testIdentity("Root", "Button")
    let (graph, node) = RegistrationKindDriver.makeRecordingGraphAndNode(identity: identity)
    withArmedProbe(on: graph) {
      graph.frameSampling.soundnessOracles = false
      let before = alarmCount
      ViewNodeContext.withValue(node) {
        node.recordActionRegistration(
          identity: identity, handler: { false }, followUpInvalidationIdentity: nil
        )
        node.recordActionRegistration(
          identity: identity, handler: { true }, followUpInvalidationIdentity: nil
        )
      }
      #expect(alarmCount == before, "off-sample frames must pay one Bool read, nothing more")
    }
  }
}
