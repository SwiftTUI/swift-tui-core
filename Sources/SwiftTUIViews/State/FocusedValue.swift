public import SwiftTUICore

extension EnvironmentValues {
  package var capturedFocusedValues: FocusedValues { _focusedValues }

  package var focusedValues: FocusedValues {
    get { _focusedValues }
    set { _focusedValues = newValue }
  }
}

@propertyWrapper
@MainActor
/// Reads the nearest focused publisher, falling back to the active scene’s value.
public struct FocusedValue<Value: Sendable> {
  private let keyPath: KeyPath<FocusedValues, Value?>
  private var capture: CapturedFocusedValuesRoute?

  /// Creates a focused-value reader for `keyPath`.
  public init(
    _ keyPath: KeyPath<FocusedValues, Value?>
  ) {
    self.keyPath = keyPath
  }

  public var wrappedValue: Value? {
    focusedValueForAccess(capture, keyPath: keyPath)
  }
}

@propertyWrapper
@MainActor
/// Reads and writes a binding from the focused subtree or the active scene.
public struct FocusedBinding<Value: Sendable> {
  private let keyPath: KeyPath<FocusedValues, Binding<Value>?>
  private var capture: CapturedFocusedValuesRoute?

  /// Creates a focused-binding reader for `keyPath`.
  public init(
    _ keyPath: KeyPath<FocusedValues, Binding<Value>?>
  ) {
    self.keyPath = keyPath
  }

  private var currentBinding: Binding<Value>? {
    focusedValueForAccess(capture, keyPath: keyPath)
  }

  public var wrappedValue: Value? {
    get { currentBinding?.wrappedValue }
    nonmutating set {
      guard let newValue, let binding = currentBinding else {
        return
      }
      binding.wrappedValue = newValue
    }
  }

  public var projectedValue: Binding<Value>? {
    currentBinding
  }
}

/// Body reads retain evaluation attribution. Imperative readers select the
/// captured graph's live provider on every access, including fresh projections.
@MainActor
private func focusedValueForAccess<Value>(
  _ capture: CapturedFocusedValuesRoute?,
  keyPath: KeyPath<FocusedValues, Value?>
) -> Value? {
  if let reader = ViewNodeContext.current, HandlerInvocationScope.current == nil {
    let values = currentStateOwnerScope()?.focusedValues ?? capture?.snapshot ?? FocusedValues()
    return values.read(keyPath, for: reader)
  }
  let values =
    capture?.current ?? LiveFocusedValuesRegistry.overrideFocusedValues
    ?? currentStateOwnerScope()?.focusedValues ?? FocusedValues()
  return values[keyPath: keyPath]
}

/// A scene command set is evaluated outside the view graph. Supply its
/// uncaptured property wrappers with the same values as the inline builder.
@MainActor
package func withSceneCommandFocusedValues<Result>(
  _ values: FocusedValues,
  _ body: () -> Result
) -> Result {
  LiveFocusedValuesRegistry.withFocusedValuesOverride(values, body)
}

extension FocusedValue: CaptureBindableDynamicProperty {
  package mutating func bindCapture(_ context: DynamicPropertyCaptureContext) {
    capture = context.focusedValues
  }
}

extension FocusedBinding: CaptureBindableDynamicProperty {
  package mutating func bindCapture(_ context: DynamicPropertyCaptureContext) {
    capture = context.focusedValues
  }
}

extension View {
  public func focusedValue<Value: Sendable>(
    _ keyPath: WritableKeyPath<FocusedValues, Value?>,
    _ value: Value
  ) -> some View {
    modifier(
      FocusedValueWritingModifier(
        keyPath: keyPath,
        value: value
      )
    )
  }

  public func focusedValue<Value: Sendable>(
    _ keyPath: WritableKeyPath<FocusedValues, Value?>,
    _ value: Value?
  ) -> some View {
    modifier(
      FocusedValueWritingModifier(
        keyPath: keyPath,
        value: value
      )
    )
  }

  /// Publishes a default for the active scene, even without keyboard focus.
  /// The first scene publisher in tree order wins. A local focused value for
  /// the same key takes precedence while focus remains in its subtree.
  public func focusedSceneValue<Value: Sendable>(
    _ keyPath: WritableKeyPath<FocusedValues, Value?>,
    _ value: Value
  ) -> some View {
    modifier(FocusedValueWritingModifier(keyPath: keyPath, value: value, isSceneValue: true))
  }

  public func focusedSceneValue<Value: Sendable>(
    _ keyPath: WritableKeyPath<FocusedValues, Value?>,
    _ value: Value?
  ) -> some View {
    modifier(FocusedValueWritingModifier(keyPath: keyPath, value: value, isSceneValue: true))
  }
}

/// Focus convergence compares both the storage route and the current value.
/// Publisher provenance covers closure bindings without a source token.
extension Binding: MainActorFocusedValueEquatable where Value: Equatable {
  @MainActor
  package func isFocusedValueEqual(to other: Any) -> Bool {
    guard let other = other as? Binding<Value> else {
      return false
    }
    return bindingSourceID == other.bindingSourceID && wrappedValue == other.wrappedValue
  }
}

public struct FocusedValueWritingModifier<Value: Sendable>: IterativePrimitiveViewModifier {
  var keyPath: WritableKeyPath<FocusedValues, Value?>
  var value: Value?
  var isSceneValue = false

  package func makeResolveWork<Base: View>(
    content: ModifierResolveInputs<Base>,
    in context: ResolveContext
  ) -> ResolveWork<[ResolvedNode]> {
    return content.resolveWork(in: context).map { completed in
      let node = completed

      if let value {
        var focusedValues = FocusedValues()
        focusedValues[keyPath: keyPath] = value
        context.draftFocusedValuesRegistry?.register(
          identity: node.identity,
          descendantIdentities: isSceneValue ? nil : Set(node.collectIdentities()),
          values: focusedValues,
          isSceneValue: isSceneValue
        )
      }

      return [node]

    }
  }
}

extension FocusedValue: DynamicProperty {
  public func update(in context: DynamicPropertyContext) -> DynamicPropertyUpdateResult {
    .unchanged
  }
}

extension FocusedBinding: DynamicProperty {
  public func update(in context: DynamicPropertyContext) -> DynamicPropertyUpdateResult {
    .unchanged
  }
}
