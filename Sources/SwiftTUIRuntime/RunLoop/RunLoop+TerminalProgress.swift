import SwiftTUICore
import SwiftTUIViews

#if !canImport(WASILibc)
  extension TerminalProgress {
    var escapeSequence: String {
      switch self {
      case .normal(let percent): "\u{1B}]9;4;1;\(percent)\u{7}"
      case .failed(let percent): "\u{1B}]9;4;2;\(percent)\u{7}"
      case .indeterminate: "\u{1B}]9;4;3;0\u{7}"
      }
    }
  }

  extension RunLoop {
    /// Only successfully presented frames can change terminal status. Keep
    /// the heartbeat independent from animation and from view invalidation.
    func updateTerminalProgress(_ artifacts: FrameArtifacts) throws {
      guard runtimeConfiguration.output == .tui,
        let terminal = host.attachedTerminal as? POSIXTerminalHost,
        terminal.hasInteractiveSession
      else {
        stopProgressHeartbeat()
        return
      }
      let next = artifacts.resolvedTree.preferenceValues[TerminalProgressPreference.self]
      try terminal.setProgress(next?.escapeSequence)
      guard next != nil else {
        stopProgressHeartbeat()
        return
      }
      guard progressHeartbeat == nil else { return }
      let owner = LiveViewGraphRegistry.currentSessionOwner
      let tick = ConfinedValue<() -> Bool> { [weak self] in
        guard let self, !Task.isCancelled else { return false }
        guard let active = self.host.attachedTerminal as? POSIXTerminalHost,
          active.hasInteractiveSession, active.hasProgress
        else {
          self.progressHeartbeat = nil
          return false
        }
        do {
          try active.refreshProgress()
          return true
        } catch {
          // recovery-reported: terminal.outputFailed
          if let issue = RuntimeIssue.terminalOutputFailed(error, during: .present) {
            self.reportRuntimeIssue(issue)
          }
          self.progressHeartbeat = nil
          return false
        }
      }
      progressHeartbeat = Task {
        while !Task.isCancelled {
          do {
            try await LiveViewGraphRegistry.withoutSession {
              try await Task.sleep(for: .milliseconds(900))
            }
          } catch {
            // recovery-ok: cancellation ends the heartbeat without another write.
            return
          }
          guard !Task.isCancelled else { return }
          let keepGoing: Bool
          if let owner {
            keepGoing = await TerminalProgressHeartbeat.runTick(tick, on: owner)
          } else {
            keepGoing = await MainActor.run {
              tick.value(preferring: LiveViewGraphRegistry.mainActor.confinedValues)?() ?? false
            }
          }
          if !keepGoing { return }
        }
      }
    }

    func stopProgressHeartbeat() {
      progressHeartbeat?.cancel()
      progressHeartbeat = nil
    }
  }

  private enum TerminalProgressHeartbeat {
    static func runTick(
      _ tick: ConfinedValue<() -> Bool>,
      on owner: isolated any Actor
    ) -> Bool {
      tick.value()?() ?? false
    }
  }
#endif
