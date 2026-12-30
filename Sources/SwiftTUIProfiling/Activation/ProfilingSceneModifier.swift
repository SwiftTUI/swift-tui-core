public import SwiftTUIRuntime

/// A scene wrapper that activates profiling when the runtime traverses its `body` during scene setup.
/// This traversal occurs before the runtime builds the first session.
/// Thus, it obeys the activation-order requirement. Activation is
/// idempotent, so repeated `body` access is safe.
///
/// Profiling activation is synchronized process-wide state, so the scene
/// conformance is nonisolated and works in both `@MainActor` apps and
/// `App.run(on:)` / custom-actor sessions.
public struct ProfilingScene<Wrapped: Scene>: Scene {
  public typealias Body = Wrapped

  private let wrapped: Wrapped
  private let config: ProfileConfig?

  init(wrapped: Wrapped, config: ProfileConfig?) {
    self.wrapped = wrapped
    self.config = config
  }

  public var body: Wrapped {
    ProfileActivation.shared.activateIfNeeded(config: config)
    return wrapped
  }
}

extension Scene {
  /// Enables env-gated profiling for this scene tree.
  ///
  /// With no argument, it reads `SWIFTTUI_PROFILE`.
  /// If the variable is not set, the modifier adds no sinks or timers, and the runtime registry stays empty.
  /// Pass an explicit ``ProfileConfig`` to activate regardless of the environment.
  ///
  /// To capture frames in a private directory, set `SWIFTTUI_DEBUG_DIR` to that
  /// directory and `SWIFTTUI_PROFILE` to `frames;tsv`. On POSIX, all file sinks
  /// require regular files and reject symbolic links at the destination.
  /// Sampling periods in the environment range from `1ms` to `86400s`.
  /// An invalid period disables the entire environment configuration.
  public func profiling(_ config: ProfileConfig? = nil) -> ProfilingScene<Self> {
    ProfilingScene(wrapped: self, config: config)
  }
}
