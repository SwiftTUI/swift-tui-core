/// Where a session runs the frame tail: layout (measure and place), then
/// semantics, draw and raster.
///
/// The frame head (resolve, animation injection, commit) always runs on the
/// session's own isolation. The tail is pure value work, so it can run there
/// too (``inline``) or on a task executor while the head awaits it
/// (``pool(_:)``). Either way the head awaits the tail as structured child
/// work: nothing outlives the frame, and the rendered output is the same.
///
/// The policy applies to the asynchronous render modes (`async`,
/// `async-no-cancel` and `async-no-drop`, see ``RuntimeRenderMode``). The
/// `sync` mode always runs the tail inline. Trees whose layout needs the
/// frame head mid-pass (live lazy sources, layout-dependent content, custom
/// layouts that cannot leave the session's isolation) lay out inline under
/// every policy.
public enum FrameTailPolicy: Sendable {
  /// Runs the tail on the session's isolation, without suspending.
  ///
  /// Uses no other thread, so it is the policy for single-threaded hosts
  /// (WASI), and it keeps a keystroke-to-write path free of executor hops.
  case inline

  /// Runs small frames inline and larger ones on ``sharedPool``.
  ///
  /// The work estimate is the number of resolved view nodes in the frame
  /// (`inlineBelow` is compared against it), which the frame head already
  /// knows when the tail starts. A frame with fewer nodes runs inline; any
  /// other frame runs as with ``pool(_:)``.
  case adaptive(inlineBelow: Int)

  /// Runs the tail on `executor` and suspends the session until it is done.
  ///
  /// Several sessions can share one executor; a session never creates its own
  /// threads. Pass ``sharedPool`` unless you need to keep frame work apart from
  /// other work.
  case pool(any TaskExecutor)

  /// The executor the library runs pooled frame tails on: the global
  /// concurrent executor.
  ///
  /// Its width follows the machine's core count, it is shared by every
  /// session in the process, and a frame tail that runs on it occupies one of
  /// its threads only while the tail computes.
  public static var sharedPool: any TaskExecutor {
    globalConcurrentExecutor
  }

  /// The policy a session uses unless configured otherwise: ``pool(_:)`` on
  /// ``sharedPool``, or ``inline`` on WASI.
  public static var `default`: Self {
    #if os(WASI)
      .inline
    #else
      .pool(sharedPool)
    #endif
  }
}

extension FrameTailPolicy: Equatable {
  /// Two pool policies are equal when they name the same executor instance.
  public static func == (lhs: Self, rhs: Self) -> Bool {
    switch (lhs, rhs) {
    case (.inline, .inline):
      true
    case (.adaptive(let lhs), .adaptive(let rhs)):
      lhs == rhs
    case (.pool(let lhs), .pool(let rhs)):
      lhs === rhs
    default:
      false
    }
  }
}

/// Where one frame's tail stages run, decided from the policy and the frame.
enum FrameTailPlacement {
  case inline
  case pool(any TaskExecutor)

  var offloads: Bool {
    if case .pool = self { true } else { false }
  }
}

extension FrameTailPolicy {
  /// Resolves the policy for a frame with `resolvedNodeCount` resolved view
  /// nodes.
  func placement(resolvedNodeCount: Int) -> FrameTailPlacement {
    switch self {
    case .inline:
      .inline
    case .adaptive(let inlineBelow):
      resolvedNodeCount < inlineBelow ? .inline : .pool(Self.sharedPool)
    case .pool(let executor):
      .pool(executor)
    }
  }
}
