public import SwiftTUICore

/// Sends app-triggered messages to assistive-technology announcement targets.
@MainActor
public enum AccessibilityAnnouncer {
  /// Announces a message through the active runtime accessibility target.
  ///
  /// Calls made outside a running SwiftTUI runtime are ignored.
  public static func announce(
    _ message: String,
    politeness: AccessibilityPoliteness = .polite
  ) {
    AccessibilityAnnouncementStorage.effectiveSink?.announceAccessibility(
      AccessibilityAnnouncement(message: message, politeness: politeness)
    )
  }
}

@MainActor
package protocol AccessibilityAnnouncementSink: AnyObject, Sendable {
  func announceAccessibility(_ announcement: AccessibilityAnnouncement)
}

@MainActor
package enum AccessibilityAnnouncementStorage {
  @TaskLocal package static var currentTaskSink: (any AccessibilityAnnouncementSink)?
  package static weak var currentSink: (any AccessibilityAnnouncementSink)?

  package static var effectiveSink: (any AccessibilityAnnouncementSink)? {
    currentTaskSink ?? currentSink
  }

  package static func withSink<Result>(
    _ sink: any AccessibilityAnnouncementSink,
    operation: () async throws -> Result
  ) async rethrows -> Result {
    try await $currentTaskSink.withValue(WeakAnnouncementSink(sink)) {
      try await operation()
    }
  }

  /// Synchronous companion, so a host that re-enters the run loop off its own
  /// task (`RunLoop.withRuntimeRegistrationScope`) can re-establish this sink
  /// alongside the animation family's.
  package static func withSink<Result>(
    _ sink: any AccessibilityAnnouncementSink,
    operation: () throws -> Result
  ) rethrows -> Result {
    try $currentTaskSink.withValue(WeakAnnouncementSink(sink)) {
      try operation()
    }
  }
}

/// A view task inherits the registration scope's task locals. It must not
/// retain the run loop that owns and cancels it. Keep the relay bound even
/// after the target is gone so a late announcement cannot fall through to
/// another session's sink.
@MainActor
private final class WeakAnnouncementSink: AccessibilityAnnouncementSink {
  private weak var target: (any AccessibilityAnnouncementSink)?

  init(_ target: any AccessibilityAnnouncementSink) {
    self.target = target
  }

  func announceAccessibility(_ announcement: AccessibilityAnnouncement) {
    target?.announceAccessibility(announcement)
  }
}
