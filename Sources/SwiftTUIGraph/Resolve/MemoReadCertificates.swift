/// A replacement witness for an immutable state value. A missing token is an
/// uncovered read, including conflicting versions read in one evaluation.
package struct StateReadCertificate: Equatable {
  package var version: StateValueIdentity?

  package init(version: StateValueIdentity?) { self.version = version }

  package static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.version === rhs.version
  }
}

/// The observation owner supplies synchronized callback and registration
/// currency. Checkpoint copies share the witness: firing cannot be rolled back.
package final class MemoObservationCertificate: Equatable {
  private let check: () -> Bool

  /// `isCurrent` runs in the isolation domain that owns the graph recording
  /// the certificate; the certificate is confined there with it.
  package init(isCurrent: @escaping () -> Bool) { check = isCurrent }
  package var isCurrent: Bool { check() }

  #if DEBUG
    // A retired registration is not evidence of a model mutation. The
    // framework's bridge supplies a separate diagnostic-only witness.
    package var observedChangeWhileRegistered: (() -> Bool)?
  #endif

  package static func == (
    lhs: MemoObservationCertificate,
    rhs: MemoObservationCertificate
  )
    -> Bool
  { lhs === rhs }
}

@available(*, unavailable)
extension MemoObservationCertificate: Sendable {}

/// The certificate of the observation-tracked body evaluating on this thread.
/// Bound only around synchronous evaluation, so it is thread-confined
/// (``ThreadScopedReference``) rather than task-local.
package enum MemoObservationCertificateScope {
  private static let slot = ThreadScopedReference<MemoObservationCertificate>()

  package static var current: MemoObservationCertificate? { slot.current }

  package static func withValue<Result>(
    _ certificate: MemoObservationCertificate?,
    _ body: () throws -> Result
  ) rethrows -> Result {
    try slot.withValue(certificate, body)
  }
}
