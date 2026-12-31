package final class FrameHeadRegistrationDraft {
  package let draftRegistrations: RuntimeRegistrationSet
  private var didDiscard = false

  package init() {
    draftRegistrations = .scratch()
  }

  package func draftDropEligibilityBlockers() -> Set<FrameDropBlocker> {
    draftRegistrations.frameDropEligibilityBlockers()
  }

  package func discard() {
    precondition(!didDiscard)
    didDiscard = true
  }
}

// Confined to the isolation domain that owns it, not to an actor.
@available(*, unavailable)
extension FrameHeadRegistrationDraft: Sendable {}
