#if Macros
  public import SwiftTUICore

  /// Synthesizes `Animatable` conformance and a writable `animatableData` witness.
  ///
  /// The macro combines mutable stored instance properties in declaration order.
  /// A field contributes its `Animatable` data, or its own value when it only
  /// conforms to `VectorArithmetic`. Mark other fields `@AnimatableIgnored`.
  /// One field contributes its data directly. Additional fields form nested
  /// `AnimatablePair` values. No fields gives `EmptyAnimatableData`.
  ///
  /// ```swift
  /// @Animatable
  /// struct Meter {
  ///   var level: Double
  ///   @AnimatableIgnored var label: String
  /// }
  /// ```
  @attached(extension, conformances: Animatable)
  @attached(member, names: named(animatableData))
  public macro Animatable() =
    #externalMacro(module: "SwiftTUIMacros", type: "AnimatableMacro")

  /// Excludes a property from `@Animatable` synthesis. Assigning a new
  /// `animatableData` leaves this property unchanged.
  @attached(peer)
  public macro AnimatableIgnored() =
    #externalMacro(module: "SwiftTUIMacros", type: "AnimatableIgnoredMacro")

  /// Supplies accessors for the compiler-inferred data type of `@Animatable`.
  @_documentation(visibility: internal)
  @attached(accessor)
  public macro _AnimatableData(_ names: String...) =
    #externalMacro(module: "SwiftTUIMacros", type: "AnimatableDataMacro")

  // Let the type checker select the field projection, including for generic
  // and inferred fields. A type with both conformances chooses its own witness.
  extension Animatable {
    @_documentation(visibility: internal)
    public var _swiftTUIAnimationVector: AnimatableData {
      get { animatableData }
      set { animatableData = newValue }
    }
  }

  extension VectorArithmetic {
    @_documentation(visibility: internal)
    public var _swiftTUIAnimationVector: Self {
      get { self }
      set { self = newValue }
    }
  }

  extension Animatable where Self: VectorArithmetic {
    @_documentation(visibility: internal)
    public var _swiftTUIAnimationVector: AnimatableData {
      get { animatableData }
      set { animatableData = newValue }
    }
  }
#endif
