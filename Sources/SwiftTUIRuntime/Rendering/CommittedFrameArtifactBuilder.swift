import SwiftTUICore
import SwiftTUIViews

enum CommittedFrameArtifactBuilder {
  static func workerTimings(
    draft: FrameHeadDraft,
    tailOutput: AsyncFrameTailDraftOutput
  ) -> FrameWorkerTimings? {
    workerTimings(
      tailOutput.tail.diagnostics.workerTimings,
      workerCompletedAt: tailOutput.tail.workerCompletedAt,
      clock: draft.clock
    )
  }

  static func workerTimings(
    draft: FrameHeadDraft,
    tail: FrameTailOutput
  ) -> FrameWorkerTimings? {
    workerTimings(
      tail.diagnostics.workerTimings,
      workerCompletedAt: tail.workerCompletedAt,
      clock: draft.clock
    )
  }

  @MainActor
  static func makeOneShotArtifacts(
    draft: FrameHeadDraft,
    reconciledTailLayout: ReconciledFrameTailLayout,
    tail: FrameTailOutput,
    commit: CommitEffects,
    commitDuration: Duration,
    workerTimings: FrameWorkerTimings?,
    runtimeRegistrationDiagnostics: RuntimeRegistrationDiagnostics
  ) -> FrameArtifacts {
    let phaseTimings = phaseTimings(
      draft: draft,
      tail: tail,
      commitDuration: commitDuration
    )
    return makeArtifacts(
      draft: draft,
      tailInputGeneration: reconciledTailLayout.input.generation,
      layout: reconciledTailLayout.layout,
      canonicalResolved: reconciledTailLayout.input.canonicalResolved,
      resolved: reconciledTailLayout.sampledResolved,
      tail: tail,
      commit: commit,
      phaseTimings: phaseTimings,
      workerTimings: workerTimings,
      mainActorTimings: .init(
        blocked: phaseTimings.total,
        suspended: .zero
      ),
      runtimeIssues: reconciledTailLayout.runtimeIssues,
      runtimeRegistrationDiagnostics: runtimeRegistrationDiagnostics
    )
  }

  @MainActor
  static func makeCompletedFrameArtifacts(
    draft: FrameHeadDraft,
    tailOutput: AsyncFrameTailDraftOutput,
    resolved: ResolvedNode,
    commit: CommitEffects,
    commitDuration: Duration,
    workerTimings: FrameWorkerTimings?,
    runtimeRegistrationDiagnostics: RuntimeRegistrationDiagnostics = .init()
  ) -> FrameArtifacts {
    let phaseTimings = phaseTimings(
      draft: draft,
      tail: tailOutput.tail,
      commitDuration: commitDuration
    )
    let mainActorTimings = completedFrameMainActorTimings(
      draft: draft,
      tailOutput: tailOutput,
      commitDuration: commitDuration
    )
    return makeArtifacts(
      draft: draft,
      tailInputGeneration: tailOutput.frameTailInput.generation,
      layout: tailOutput.layout,
      canonicalResolved: tailOutput.frameTailInput.canonicalResolved,
      resolved: resolved,
      tail: tailOutput.tail,
      commit: commit,
      phaseTimings: phaseTimings,
      workerTimings: workerTimings,
      mainActorTimings: mainActorTimings,
      runtimeIssues: tailOutput.runtimeIssues,
      runtimeRegistrationDiagnostics: runtimeRegistrationDiagnostics
    )
  }

  @MainActor
  static func eligibility(
    artifacts: FrameArtifacts,
    draft: FrameHeadDraft,
    additionalBlockers: Set<FrameDropEligibility.Blocker>,
    redundantHandlerInstallationsAreVisualOnly: Bool = false
  ) -> FrameDropEligibility {
    let frameHeadBlockers =
      if redundantHandlerInstallationsAreVisualOnly {
        frameHeadDropBlockers(draft).subtracting([.handlerInstallations])
      } else {
        frameHeadDropBlockers(draft)
      }
    return FrameDropEligibility.classify(
      FrameDropEligibility.Candidate(
        artifacts: artifacts,
        additionalBlockers: additionalBlockers.union(
          frameHeadBlockers
        ),
        hasCompleteBarrierSignals: true,
        redundantHandlerInstallationsAreVisualOnly:
          redundantHandlerInstallationsAreVisualOnly,
        honorsUndeliveredHostDamage:
          PresentedProgressGuardConfiguration.isEnabled
      ))
  }

  private static func workerTimings(
    _ workerTimings: FrameWorkerTimings?,
    workerCompletedAt: ContinuousClock.Instant?,
    clock: ContinuousClock?
  ) -> FrameWorkerTimings? {
    var adjustedTimings = workerTimings
    if var timings = adjustedTimings,
      let clock,
      let workerCompletedAt
    {
      timings.completionToMainCommit = workerCompletedAt.duration(to: clock.now)
      adjustedTimings = timings
    }
    return adjustedTimings
  }

  @MainActor
  private static func makeArtifacts(
    draft: FrameHeadDraft,
    tailInputGeneration: RenderGeneration,
    layout: FrameTailLayoutOutput,
    canonicalResolved: ResolvedNode,
    resolved: ResolvedNode,
    tail: FrameTailOutput,
    commit: CommitEffects,
    phaseTimings: FramePhaseTimings,
    workerTimings: FrameWorkerTimings?,
    mainActorTimings: FrameMainActorTimings,
    runtimeIssues: [RuntimeIssue],
    runtimeRegistrationDiagnostics: RuntimeRegistrationDiagnostics
  ) -> FrameArtifacts {
    let diagnostics = makeDiagnostics(
      CommittedFrameDiagnosticInput(
        draft: draft,
        tailInputGeneration: tailInputGeneration,
        layout: layout,
        resolved: resolved,
        tail: tail,
        phaseTimings: phaseTimings,
        headTimings: draft.headTimings,
        workerTimings: workerTimings,
        mainActorTimings: mainActorTimings,
        runtimeIssues: runtimeIssues + tail.runtimeIssues,
        runtimeRegistrationDiagnostics: runtimeRegistrationDiagnostics
      )
    )
    var artifacts = FrameArtifacts(
      resolvedTree: resolved,
      measuredTree: tail.measured,
      placedTree: tail.effectivePlaced,
      semanticSnapshot: tail.semantics,
      drawTree: tail.draw,
      rasterSurface: tail.raster,
      artifactDamage: tail.artifactDamage,
      drawnIdentities: tail.drawnIdentities,
      commitEffects: commit,
      diagnostics: diagnostics
    )
    artifacts.committedScrollRoutes = tail.committedScrollRoutes
    artifacts.committedScrollTranslation = tail.committedScrollTranslation
    // The portal composed before layout. Compare the actual declarations
    // on the two canonical trees, even if the worker snapshot has removed
    // the layout boundaries. Mints change on every resolve, including when
    // the same reader emits the same presentation on an unrelated frame.
    let head = draft.frameTailInput.canonicalResolved
    if head.customLayoutFallbackSummary.layoutRealizedContentCount > 0 {
      let key = PresentationCoordinatorDeclarationPreferenceKey.self
      let before = head.preferenceValues[key].declarations
      let after = canonicalResolved.preferenceValues[key].declarations
      if !before.elementsEqual(
        after,
        by: {
          $0.backgroundIdentity == $1.backgroundIdentity && $0.selectedItemID == $1.selectedItemID
            && $0.selectedItemWrite === $1.selectedItemWrite
            && $0.presenterValues == $1.presenterValues
        })
      {
        artifacts.latePresentationPortal = draft.graphRootIdentity
      }
    }
    return artifacts
  }

  @MainActor
  private static func frameHeadDropBlockers(
    _ draft: FrameHeadDraft
  ) -> Set<FrameDropEligibility.Blocker> {
    draft.transaction.draftDropEligibilityBlockers()
  }
}
