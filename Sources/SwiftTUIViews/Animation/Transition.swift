public import SwiftTUICore

/// A description of how a view changes while it appears and disappears.
///
/// A transition is a function from a phase to a view. Implement
/// ``body(content:phase:)`` to return `content` with the modifiers that the
/// phase calls for, and attach the transition with ``View/transition(_:)-(T)``:
///
/// ```swift
/// struct Dim: Transition {
///   func body(content: Content, phase: TransitionPhase) -> some View {
///     content.opacity(phase.isIdentity ? 1 : 0.3)
///   }
/// }
///
/// Text("Saved").transition(Dim())
/// ```
///
/// A transition is a value type: a struct or an enum. A conforming type is
/// `Sendable`, which a type that declares the conformance in its primary
/// declaration already is, because the protocol is isolated to the main
/// actor.
///
/// While the view is present it shows the body of the
/// ``TransitionPhase/identity`` phase. When the view is inserted inside an
/// animation it appears through the body of ``TransitionPhase/willAppear``
/// and moves to the identity body. On removal it moves from the last
/// drawing to the body of ``TransitionPhase/didDisappear``. Matching views
/// interpolate modifier values such as opacity, styles, padding, offset,
/// frame and clip paths. Values that cannot interpolate switch immediately.
///
/// Inside a stable root such as a stack, a branch present in only one
/// phase fades in or out. The destination controls layout. The outgoing
/// branch is drawn without mounting it or taking space from other views.
/// Keep `content` in a stable position and put phase-specific decorations
/// beside it. A separate top-level view unique to the starting phase has
/// no destination root to host its drawing.
///
/// A view or a view modifier in the body that conforms to `Animatable`
/// animates its `animatableData` in the same way: from the data the
/// `willAppear` body gives it on insertion, and to the data the
/// `didDisappear` body gives it on removal. Its body runs on each visible
/// frame with the interpolated data, so it can draw what no
/// modifier value interpolates to. ``AnyTransition/modifier(active:identity:)``
/// is the short form for one such modifier.
///
/// SwiftTUI first resolves the live identity body to find the destination
/// and determine whether the insertion animates. If it does, SwiftTUI
/// evaluates `willAppear` separately to find the starting data, then runs
/// the live view or modifier with that data so it keeps its state and
/// dependencies. Only the last result reaches the screen.
///
/// Each frame draws the current sample of the selected animation, including
/// one attached directly to the transition on a plain state change. The
/// first frame at or after the transition ends shows the exact insertion
/// destination or omits the departing view. With no departing content left
/// to draw, SwiftTUI skips both the `animatableData` setter and the body
/// on that frame. Their last value can fall short of the `didDisappear`
/// target. Use an animation completion to observe the end of the transition.
///
/// Only sites at the same identity and position with the same data type
/// share samples. If either phase lacks a site or the types differ, each
/// body uses its own authored data. Other matching sites keep animating.
/// No sample from a replaced type is forwarded to the new one.
///
/// A `GeometryReader` can place `content` and fade it in either direction.
/// For example, `GeometryReader { _ in content.opacity(phase.isIdentity ? 1 : 0) }`
/// samples the opacity on the content boundary, using the reader's placed
/// size. A lazy stack or grid can omit that boundary when a row is outside
/// the visible window. Keep `content` outside the lazy container when its
/// removal must always draw, and apply the transition to individual rows.
///
/// Put an animating view or modifier directly in the transition body.
/// A view created during layout inside a `GeometryReader` or a lazy stack
/// row has no matching data from the other phase. It draws with the
/// destination value while siblings outside that container can animate.
/// Move the conformer above the reader or lazy stack and pass its sampled
/// value into the content closure. For one modifier shared by several
/// views, apply it to a stack that contains them. An unwrapped `Group`
/// can animate each view's style separately without interpolating the
/// shared modifier's data.
///
/// SwiftTUI ends the life of the view when its removal starts: that frame
/// cancels its tasks, runs `onDisappear` and drops its state, where SwiftUI
/// waits for the removal to end. The removal then draws the view as it was
/// last drawn, inside the `didDisappear` body. That body is drawn and not
/// mounted, so a view it adds shows its initial state and runs nothing.
@MainActor
public protocol Transition: Sendable {
  /// The type of view that ``body(content:phase:)`` returns.
  associatedtype Body: View

  /// The stand-in for the view that the transition is applied to.
  typealias Content = TransitionContent<Self>

  /// Returns the view to show for `content` in `phase`.
  ///
  /// SwiftTUI calls this method with ``TransitionPhase/identity`` to build
  /// the views on screen. It calls it with ``TransitionPhase/willAppear``
  /// when an insertion starts, to read the modifier values of that phase, and
  /// with ``TransitionPhase/didDisappear`` when a removal starts, to build
  /// the views the removal draws. When the result holds a view or a modifier
  /// that conforms to `Animatable`, a removal calls it with `didDisappear`
  /// again on each frame it draws, to evaluate that view or modifier with
  /// the frame's data. The calls for `willAppear` and `didDisappear` have no
  /// view state: a `@State` property in a view the body adds reads its
  /// initial value there, and no lifecycle handler, task or action of the
  /// result ever runs.
  ///
  /// Treat the phase as input to drawing. The calls are not lifecycle
  /// events. SwiftTUI first builds the live identity tree, then evaluates
  /// ``TransitionPhase/willAppear`` if the insertion plays. A body with
  /// animatable data can run again with the starting sample on that frame.
  /// A change that snaps needs only the identity body on insertion
  /// and no body on removal. SwiftUI on macOS can evaluate the active
  /// phases even on a plain write and can evaluate `willAppear` first.
  ///
  /// During removal, SwiftTUI proposes the last on-screen size to the body
  /// so constrained text keeps its wrapping. Reserve space in the identity
  /// phase for extra views or place them in an overlay. The frozen content
  /// keeps its environment. A new foreground or tint can still change at
  /// draw time, while other environment writes such as `underline` cannot
  /// change that content. Omitting a style does not clear its frozen value.
  ///
  /// An outer opacity multiplies the body's opacity. Outer clips and draw
  /// effects follow the body's own. The body keeps any surface, layout or
  /// matched-geometry metadata it changes between phases. Otherwise the
  /// outer value survives. Wrap the transition in a container if both
  /// levels must control the same metadata.
  ///
  /// Views added by the removal body are drawing only, including controls.
  /// They cannot regain focus, run tasks or receive input after dismissal.
  /// To preserve a value in the drawing, capture it in the transition
  /// while the view is mounted. A diagnostic for ignored handlers is
  /// best-effort and does not determine whether they run.
  ///
  /// - Parameters:
  ///   - content: A stand-in for the view the transition is applied to. Place
  ///     it in the result as you would place any view.
  ///   - phase: The phase to describe.
  @ViewBuilder @MainActor
  func body(content: Content, phase: TransitionPhase) -> Body

  /// The properties of this transition type. The default has
  /// ``TransitionProperties/hasMotion`` set to `true`.
  @MainActor
  static var properties: TransitionProperties { get }

  /// Value-type conformance guard; never implement it. The unconstrained
  /// extension below witnesses it for every struct and enum, and the
  /// `Self: AnyObject` overload is unavailable, so a class conformance fails
  /// to compile (plan 2026-08-29-001).
  @_documentation(visibility: internal)
  static var _transitionValueTypeWitness: Void { get }
}

extension Transition {
  @_documentation(visibility: internal)
  public static var _transitionValueTypeWitness: Void { () }
}

extension Transition where Self: AnyObject {
  @_documentation(visibility: internal)
  @available(
    *, unavailable,
    message:
      "SwiftTUI transitions must be value types (a struct or an enum); a class cannot conform to Transition"
  )
  public static var _transitionValueTypeWitness: Void { () }
}

extension Transition {
  /// The default properties: the transition has motion.
  public static var properties: TransitionProperties {
    TransitionProperties()
  }

  /// Returns the body of this transition for `content` in `phase`.
  ///
  /// Use this method inside the body of another transition to build on an
  /// existing one:
  ///
  /// ```swift
  /// func body(content: Content, phase: TransitionPhase) -> some View {
  ///   OpacityTransition().apply(content: content.padding(1), phase: phase)
  /// }
  /// ```
  ///
  /// Inside an animated transition, moves use the placed size of the
  /// view you pass and scales clip around their anchor. Applying an active
  /// phase directly outside a transition host supports only opacity and
  /// fixed offsets.
  public func apply<V: View>(content: V, phase: TransitionPhase) -> some View {
    TransitionBodyHost(
      transition: self,
      content: TransitionContentSource(
        ModifierResolveInputs(base: content, authoringScope: makeCapturedSubviewScope())
      ),
      phase: phase
    )
  }

  /// Attaches an animation to this transition.
  ///
  /// The animation replaces the animation of the transaction for this
  /// transition, on insertion and on removal. It also plays when the state
  /// change has no animation. Pass `nil` to make the transition snap.
  /// `withAnimation(nil)` and reduced motion still disable the transition.
  ///
  /// In SwiftTUI this includes the position of a move or offset. Attaching
  /// one curve to a combined move and fade keeps both effects in step, even
  /// on a plain state change. SwiftUI on macOS can instead take the position
  /// curve from the transaction.
  ///
  /// An attachment on a combination fills only channels that still
  /// inherit. A prior request on opacity, position, scale or a custom body
  /// stays in effect, including an explicit `nil`. A disabled transaction
  /// suppresses all channels. The completion waits for the last channel.
  public func animation(_ animation: Animation?) -> some Transition {
    AnimatedTransition(base: self, animation: animation)
  }

  /// Combines this transition with another.
  ///
  /// The body of `other` wraps the body of this transition. The result has
  /// motion when either part has motion. Opacity, position, scale and
  /// custom body changes keep separate timing. Parts that share a channel
  /// compose before animation and use its first explicit request. A later
  /// scale replaces the earlier one, timing included. Nested custom bodies
  /// share one clock because both can write the same modifier value.
  public func combined<T: Transition>(with other: T) -> some Transition {
    CombinedTransition(first: self, second: other)
  }
}

/// The phase a transition body describes.
public enum TransitionPhase: Hashable, Sendable {
  /// The view is about to appear. An insertion animates from the modifier
  /// values of this phase to those of ``identity``.
  case willAppear
  /// The view is present.
  case identity
  /// The view has disappeared. A removal animates from the state on screen
  /// to this phase.
  case didDisappear

  /// Whether this phase is ``identity``.
  public var isIdentity: Bool {
    self == .identity
  }

  /// A number for the phase: `-1` for ``willAppear``, `0` for ``identity``
  /// and `1` for ``didDisappear``.
  public var value: Double {
    switch self {
    case .willAppear: -1
    case .identity: 0
    case .didDisappear: 1
    }
  }
}

/// The properties a ``Transition`` type declares about itself.
public struct TransitionProperties: Sendable {
  /// Whether the transition moves or resizes the view.
  ///
  /// It is `false` for ``OpacityTransition`` and ``IdentityTransition`` and
  /// `true` for the other built-in transitions. A combination has motion when
  /// any part has motion.
  ///
  /// SwiftTUI carries this value and does not act on it. Under
  /// `accessibilityReduceMotion` no transition plays, whatever the value is:
  /// the view appears and disappears at once.
  public var hasMotion: Bool

  /// Creates the properties of a transition.
  public init(hasMotion: Bool = true) {
    self.hasMotion = hasMotion
  }
}

extension View {
  /// Associates a transition with this view for insertion and removal.
  ///
  /// This overload accepts any ``Transition``, including the result of
  /// ``Transition/combined(with:)`` and ``Transition/animation(_:)``. It
  /// erases the value with ``AnyTransition/init(_:)``, so a built-in
  /// transition type behaves exactly as the matching ``AnyTransition`` value.
  public func transition<T: Transition>(_ transition: T) -> some View {
    self.transition(AnyTransition(transition))
  }
}

// MARK: - Built-in transitions as static members

extension Transition where Self == OpacityTransition {
  /// A transition that fades the view in and out.
  public static var opacity: OpacityTransition { Self() }
}

extension Transition where Self == IdentityTransition {
  /// A transition that changes nothing: the view appears and disappears at
  /// once.
  nonisolated public static var identity: IdentityTransition { Self() }
}

extension Transition where Self == SlideTransition {
  /// A transition that moves the view in from its leading edge and out
  /// toward its trailing edge.
  public static var slide: SlideTransition { Self() }
}

extension Transition where Self == ScaleTransition {
  /// A transition that scales the view from and to a nearly collapsed size
  /// around its center.
  public static var scale: ScaleTransition { Self(1e-5) }

  /// A transition that scales the view from and to `scale` around `anchor`.
  public static func scale(_ scale: Double, anchor: UnitPoint = .center) -> Self {
    Self(scale, anchor: anchor)
  }
}

extension Transition where Self == MoveTransition {
  /// A transition that moves the view in from `edge` and back out to it.
  public static func move(edge: Edge) -> Self {
    Self(edge: edge)
  }
}

extension Transition where Self == OffsetTransition {
  /// A transition that shifts the view by `offset` cells.
  public static func offset(_ offset: CellSize) -> Self {
    Self(offset)
  }

  /// A transition that shifts the view by `x` columns and `y` rows.
  public static func offset(x: Int = 0, y: Int = 0) -> Self {
    offset(CellSize(width: x, height: y))
  }
}

extension Transition where Self == PushTransition {
  /// A transition that fades and moves the view in from `edge`, and fades
  /// and moves it out toward the opposite edge.
  public static func push(from edge: Edge) -> Self {
    Self(edge: edge)
  }
}
