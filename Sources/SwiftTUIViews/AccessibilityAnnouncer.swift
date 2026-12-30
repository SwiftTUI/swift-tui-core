public import SwiftTUICore

/// Sends app-triggered messages to assistive-technology announcement targets.
public enum AccessibilityAnnouncer {
  /// Announces a message through the active runtime accessibility target.
  ///
  /// The call runs synchronously in the caller's isolation. It reaches the
  /// session of the view whose body, action or lifecycle handler is running,
  /// else the session the current task works for. Calls made outside a
  /// running SwiftTUI runtime are ignored.
  public static func announce(
    _ message: String,
    politeness: AccessibilityPoliteness = .polite
  ) {
    AccessibilityAnnouncementStorage.effectiveSink?.announceAccessibility(
      AccessibilityAnnouncement(message: message, politeness: politeness)
    )
  }
}

package protocol AccessibilityAnnouncementSink: AnyObject {
  func announceAccessibility(_ announcement: AccessibilityAnnouncement)
}

/// A synchronous override of the session's announcement sink on this thread
/// (see ``SessionSinkLookup``).
package enum AccessibilityAnnouncementStorage {
  private static let slot = ThreadScopedValue<any AccessibilityAnnouncementSink>()

  package static var isBound: Bool {
    slot.isBound
  }

  package static var boundSink: (any AccessibilityAnnouncementSink)? {
    slot.current
  }

  /// The bound override, else the sink of the graph the node context names:
  /// the node resolving now, or the view whose action is running (its
  /// authoring scope). Elsewhere, the session the current task works for.
  package static var effectiveSink: (any AccessibilityAnnouncementSink)? {
    if isBound, let sink = boundSink {
      return sink
    }
    if let sink = SessionSinkLookup.nodeContextGraph?.sessionSinks.accessibilityAnnouncement
      as? any AccessibilityAnnouncementSink
    {
      return sink
    }
    return SessionSinkLookup.accessibilityAnnouncement
  }

  /// Binds `sink` for the synchronous `operation` on this thread, so a host
  /// that re-enters the run loop off its own task
  /// (`RunLoop.withRuntimeRegistrationScope`) can route announcements to a
  /// sink of its own.
  package static func withSink<Result>(
    _ sink: any AccessibilityAnnouncementSink,
    operation: () throws -> Result
  ) rethrows -> Result {
    try slot.withValue(sink, operation)
  }
}
