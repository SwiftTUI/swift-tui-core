import SwiftTUICore
import SwiftTUIViews

/// Completed async frame before actual commit.
///
/// The candidate contains enough data to classify stale visual-only drops. It
/// must not mutate live runtime side effects unless it flows through ordered
/// commit.
///
/// Preview, drop classification and commit share a single snapshot. Keep its
/// fields immutable so passing this large payload between those steps needs
/// no generated field-by-field copies. The renderer never stores a candidate.
final class CompletedFrameCandidate {
  let draft: FrameHeadDraft
  let tailOutput: AsyncFrameTailDraftOutput
  let sampledResolved: ResolvedNode
  let workerTimings: FrameWorkerTimings?
  /// Value-only outgoing-tab snapshots read while the suspended committed
  /// graph is still live. Commit applies them after prepared materialization;
  /// a dropped candidate discards them without mutating the graph.
  let dormantTabArchiveRefreshes: [DormantTabArchiveCommitRefresh]
  let capturedSubviewArchiveRefreshes: [CapturedSubviewArchiveCommitRefresh]
  /// Commit preview used only for drop classification. The live graph and
  /// runtime registrations are checkpoint-restored after building it; actual
  /// side effects are applied only by `commitCompletedFrameCandidate`.
  let previewArtifacts: FrameArtifacts
  /// The lifecycle plan computed for the preview. Ordered commit hands it
  /// back to `ViewGraph.finalizeFrame` so the plan is computed once per
  /// committed frame (F61); nothing runs on the main actor between preview
  /// and commit, so the plans are identical (DEBUG-asserted in finalize).
  let previewLifecyclePlan: ViewGraphFrameLifecycleEventPlan
  let eligibility: FrameDropEligibility
  let newestDesiredGeneration: RenderGeneration
  let dropDecision: CompletedFrameDropDecision

  init(
    draft: FrameHeadDraft,
    tailOutput: AsyncFrameTailDraftOutput,
    sampledResolved: ResolvedNode,
    workerTimings: FrameWorkerTimings?,
    dormantTabArchiveRefreshes: [DormantTabArchiveCommitRefresh],
    capturedSubviewArchiveRefreshes: [CapturedSubviewArchiveCommitRefresh],
    previewArtifacts: FrameArtifacts,
    previewLifecyclePlan: ViewGraphFrameLifecycleEventPlan,
    eligibility: FrameDropEligibility,
    newestDesiredGeneration: RenderGeneration,
    dropDecision: CompletedFrameDropDecision
  ) {
    self.draft = draft
    self.tailOutput = tailOutput
    self.sampledResolved = sampledResolved
    self.workerTimings = workerTimings
    self.dormantTabArchiveRefreshes = dormantTabArchiveRefreshes
    self.capturedSubviewArchiveRefreshes = capturedSubviewArchiveRefreshes
    self.previewArtifacts = previewArtifacts
    self.previewLifecyclePlan = previewLifecyclePlan
    self.eligibility = eligibility
    self.newestDesiredGeneration = newestDesiredGeneration
    self.dropDecision = dropDecision
  }
}
