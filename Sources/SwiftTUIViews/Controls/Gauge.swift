public import SwiftTUICore

/// A read-only value in a range, such as disk capacity or temperature.
///
/// ```swift
/// Gauge(value: 35, in: 0...100) {
///   Text("Storage")
/// } currentValueLabel: {
///   Text("35 GB")
/// } minimumValueLabel: {
///   Text("0")
/// } maximumValueLabel: {
///   Text("100 GB")
/// }
/// .gaugeStyle(.linearCapacity)
/// ```
///
/// The style receives a fraction. Accessibility receives the clamped value,
/// original bounds and optional current-value label, even in a compact style.
public struct Gauge<
  Label: View, CurrentValueLabel: View, MinimumValueLabel: View,
  MaximumValueLabel: View
>: PrimitiveView, IterativeResolvableView {
  private let value: Double
  private let bounds: ClosedRange<Double>
  private let label: Label
  private let current: CurrentValueLabel
  private let minimum: MinimumValueLabel
  private let maximum: MaximumValueLabel
  private let scope: StateOwnerScope?

  /// Creates a gauge with a caption and a numeric range.
  public init<V: BinaryFloatingPoint>(
    value: V, in bounds: ClosedRange<V> = 0...1, @ViewBuilder label: () -> Label
  )
  where
    CurrentValueLabel == EmptyView, MinimumValueLabel == EmptyView,
    MaximumValueLabel == EmptyView
  {
    self.init(value: value, in: bounds, label: label, currentValueLabel: { EmptyView() })
  }

  /// Creates a gauge with a caption and a description of its value.
  public init<V: BinaryFloatingPoint>(
    value: V, in bounds: ClosedRange<V> = 0...1,
    @ViewBuilder label: () -> Label,
    @ViewBuilder currentValueLabel: () -> CurrentValueLabel
  ) where MinimumValueLabel == EmptyView, MaximumValueLabel == EmptyView {
    self.init(
      value: value, in: bounds, label: label, currentValueLabel: currentValueLabel,
      minimumValueLabel: { EmptyView() }, maximumValueLabel: { EmptyView() })
  }

  /// Creates a gauge with labels for the current value and both endpoints.
  public init<V: BinaryFloatingPoint>(
    value: V, in bounds: ClosedRange<V> = 0...1,
    @ViewBuilder label: () -> Label,
    @ViewBuilder currentValueLabel: () -> CurrentValueLabel,
    @ViewBuilder minimumValueLabel: () -> MinimumValueLabel,
    @ViewBuilder maximumValueLabel: () -> MaximumValueLabel
  ) {
    let lower = Double(bounds.lowerBound)
    let upper = Double(bounds.upperBound)
    let range = lower.isFinite && upper.isFinite ? lower...upper : 0.0...1.0
    let number = Double(value)
    self.bounds = range
    self.value =
      number.isNaN ? range.lowerBound : min(max(number, range.lowerBound), range.upperBound)
    self.scope = currentStateOwnerScope()
    self.label = label()
    current = currentValueLabel()
    minimum = minimumValueLabel()
    maximum = maximumValueLabel()
  }

  package func makeResolveWork(in context: ResolveContext) -> ResolveWork<[ResolvedNode]> {
    withDynamicPropertyUpdateScope(self, for: context) {
      let configuration = GaugeStyleConfiguration(
        value: Double.controlFraction(value, bounds: bounds),
        label: .init(stateOwnerScope: scope, accessibilityContext: label is Text ? nil : context) {
          label.authoredAccessibilityLabel()
        },
        currentValueLabel: isEmptyView(current)
          ? nil
          : .init(
            stateOwnerScope: scope, accessibilityContext: current is Text ? nil : context
          ) { current.authoredAccessibilityValueLabel() },
        minimumValueLabel: isEmptyView(minimum) ? nil : .init(stateOwnerScope: scope) { minimum },
        maximumValueLabel: isEmptyView(maximum) ? nil : .init(stateOwnerScope: scope) { maximum },
        styleEnvironment: context.environmentValues.styleEnvironmentSnapshot)
      var semantics = SemanticMetadata(accessibilityRole: .progressBar).namingControl(with: label)
      semantics.accessibilityControl = .init(
        actions: [], value: .number(value), minimum: bounds.lowerBound, maximum: bounds.upperBound)
      if configuration.currentValueLabel != nil {
        semantics.accessibilityValueLabel = .owner(
          fallback: (current as? Text).map {
            $0.semanticMetadata.accessibilityHidden
              ? "" : $0.semanticMetadata.accessibilityLabel ?? $0.content
          })
      }
      return context.environmentValues.gaugeStyle.box.resolveGauge(
        configuration, in: context.child(component: .named("GaugeBody"))
      ).flatMap { child in
        retainingAuthoredAccessibilitySlot(
          in: child, slot: configuration.label, required: !(label is Text), context: context)
      }.flatMap { child in
        guard let slot = configuration.currentValueLabel else { return .value(child) }
        return retainingAuthoredAccessibilitySlot(
          in: child, slot: slot, required: !(current is Text), isValue: true, context: context)
      }.map { child in
        [
          ResolvedNode(
            identity: context.identity, kind: .view(.init("Gauge")), children: [child],
            environmentSnapshot: context.environment, transactionSnapshot: context.transaction,
            semanticMetadata: semantics)
        ]
      }
    }
  }
}

/// The normalized fraction and authored labels supplied to a gauge style.
public struct GaugeStyleConfiguration: Sendable {
  /// A label that retains its declared state scope.
  public typealias Label = ProgressViewStyleConfiguration.Label
  public typealias CurrentValueLabel = ProgressViewStyleConfiguration.CurrentValueLabel
  public typealias MinimumValueLabel = Label
  public typealias MaximumValueLabel = Label

  /// A fraction in `0...1`. A zero-width range gives zero.
  public let value: Double
  public let label: Label
  public let currentValueLabel: CurrentValueLabel?
  public let minimumValueLabel: MinimumValueLabel?
  public let maximumValueLabel: MaximumValueLabel?
  public let styleEnvironment: StyleEnvironmentSnapshot
}

/// Defines the appearance of a read-only gauge.
public protocol GaugeStyle: Sendable {
  typealias Configuration = GaugeStyleConfiguration
  associatedtype Body: View
  @ViewBuilder @MainActor func makeBody(configuration: Configuration) -> Body
  @_documentation(visibility: internal)
  static var _gaugeStyleValueTypeWitness: Void { get }
}

extension GaugeStyle {
  @_documentation(visibility: internal)
  public static var _gaugeStyleValueTypeWitness: Void { () }
}

extension GaugeStyle where Self: AnyObject {
  @_documentation(visibility: internal)
  @available(
    *, unavailable,
    message: "SwiftTUI styles must be value types; a class cannot conform to GaugeStyle"
  )
  public static var _gaugeStyleValueTypeWitness: Void { () }
}

protocol GaugeStyleBox: AnyStyleBox {
  @MainActor func resolveGauge(_ configuration: GaugeStyleConfiguration, in context: ResolveContext)
    -> ResolveWork<ResolvedNode>
}

extension ConcreteStyleBox: GaugeStyleBox where S: GaugeStyle {
  @MainActor
  func resolveGauge(_ configuration: GaugeStyleConfiguration, in context: ResolveContext)
    -> ResolveWork<ResolvedNode>
  {
    resolveBody(configuration: configuration, styleLabel: String(reflecting: S.self), in: context) {
      style, configuration in style.makeBody(configuration: configuration)
    }
  }
}

struct StoredGaugeStyle: TypedReuseEqualityProviding, Sendable {
  let box: any GaugeStyleBox
  func isEqualForReuse(to other: any Sendable) -> Bool {
    guard let other = other as? Self else { return false }
    return box.isEqualForReuse(to: other.box)
  }
}

private enum GaugeStyleKey: EnvironmentKey, ReaderAttributedEnvironmentKey {
  static let defaultValue = StoredGaugeStyle(
    box: ConcreteStyleBox(style: LinearCapacityGaugeStyle()))
}

extension EnvironmentValues {
  var gaugeStyle: StoredGaugeStyle {
    get { self[GaugeStyleKey.self] }
    set { self[GaugeStyleKey.self] = newValue }
  }
}

extension View {
  /// Sets the gauge treatment for this subtree.
  public func gaugeStyle<S: GaugeStyle>(_ style: S) -> some View {
    environment(\.gaugeStyle, StoredGaugeStyle(box: ConcreteStyleBox(style: style)))
  }
}

/// A horizontal capacity bar flanked by optional bounds.
public struct LinearCapacityGaugeStyle: GaugeStyle, ReuseTransparentStyle {
  public init() {}
  @MainActor
  public func makeBody(configuration: Configuration) -> some View {
    let environment = configuration.styleEnvironment
    let fill = SubcellFill(length: configuration.value * 12, tier: environment.glyphTier)
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 1) {
        configuration.label
        if let slot = configuration.currentValueLabel { slot }
      }
      HStack(spacing: 1) {
        if let slot = configuration.minimumValueLabel { slot }
        HStack(spacing: 0) {
          Text(String(fill.map(\.glyph))).foregroundStyle(.tint)
          Text(String(repeating: environment.metricCell(\.metricTrack), count: 12 - fill.count))
            .foregroundStyle(.separator)
        }
        if let slot = configuration.maximumValueLabel { slot }
      }
    }
  }
}

/// A one-row gauge with a five-step ring, name and optional current value.
public struct AccessoryCircularGaugeStyle: GaugeStyle, ReuseTransparentStyle {
  public init() {}
  @MainActor
  public func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 1) {
      Text(configuration.styleEnvironment.progressRing(fraction: configuration.value))
        .foregroundStyle(.tint)
      configuration.label
      if let slot = configuration.currentValueLabel { slot }
    }
  }
}

extension GaugeStyle where Self == LinearCapacityGaugeStyle {
  /// The default capacity treatment.
  public static var automatic: Self { .init() }
  /// A horizontal capacity treatment.
  public static var linearCapacity: Self { .init() }
}

extension GaugeStyle where Self == AccessoryCircularGaugeStyle {
  /// A compact circular gauge.
  public static var accessoryCircular: Self { .init() }
}
