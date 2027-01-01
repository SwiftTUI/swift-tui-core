#if Macros
  import SwiftTUIViews
  import Testing

  extension EnvironmentValues {
    @Entry fileprivate var macroCount = 3
    @Entry fileprivate var otherMacroCount: Int = 3
    @Entry fileprivate var macroNote: String?
  }

  extension FocusedValues {
    @Entry fileprivate var macroSelection: String?
    @Entry fileprivate var otherMacroSelection: String? = nil
  }

  extension Transaction {
    @Entry fileprivate var macroSource: String = "program"
  }

  extension ContainerValues {
    @Entry fileprivate var macroIndent: Int = 0
  }

  struct AuthoringMacroTests {
    @Test("entries have separate keys, writable paths and value semantics")
    func entries() {
      var environment = EnvironmentValues()
      let original = environment
      environment[keyPath: \.macroCount] += 2
      #expect(environment.macroCount == 5)
      #expect(environment.otherMacroCount == 3)
      #expect(original.macroCount == 3)
      #expect(environment.macroNote == nil)
      environment.macroNote = "note"
      #expect(environment.macroNote == "note")

      var focus = FocusedValues()
      #expect(focus.macroSelection == nil)
      focus.macroSelection = "row"
      #expect(focus.macroSelection == "row")
      #expect(focus.otherMacroSelection == nil)
      focus.macroSelection = nil
      #expect(focus == FocusedValues())

      var transaction = Transaction()
      #expect(transaction.macroSource == "program")
      transaction.macroSource = "keyboard"
      #expect(transaction.macroSource == "keyboard")
      #expect(Transaction().macroSource == "program")

      var child = ContainerValues()
      #expect(child.macroIndent == 0)
      child.macroIndent += 2
      #expect(child.macroIndent == 2)
      #expect(ContainerValues().macroIndent == 0)
    }

    @MainActor
    private struct Counter {
      static var initializations = 0

      static func seed() -> Int {
        initializations += 1
        return 7
      }

      @State private var count = Counter.seed()
      @State private var title: String?
      @State private var supplied: Int
      @State(initialValue: 9) private var explicit: Int
      @State(wrappedValue: 2) private var wrapped: Int

      init(supplied: Int) { self.supplied = supplied }

      var binding: Binding<Int> { $count }
      var storage: State<Int> { _count }
      var values: [Int] { [count, supplied, explicit, wrapped] }
      var optional: Binding<String?> { $title }
      func increment() { count += 1 }
    }

    @Test("private state delays the seed and shares one wrapper with its projection")
    @MainActor
    func state() {
      Counter.initializations = 0
      let counter = Counter(supplied: 8)
      let binding = counter.binding
      #expect(Counter.initializations == 0)
      #expect(counter.values == [7, 8, 9, 2])
      counter.increment()
      #expect(binding.wrappedValue == 8)
      binding.wrappedValue = 12
      #expect(counter.storage.wrappedValue == 12)
      #expect(counter.values == [12, 8, 9, 2])
      #expect(counter.optional.wrappedValue == nil)
      counter.optional.wrappedValue = "row"
      #expect(counter.optional.wrappedValue == "row")
      #expect(Counter.initializations == 1)

      let replaced = Counter(supplied: 1)
      replaced.binding.wrappedValue = 4
      #expect(replaced.storage.wrappedValue == 4)
      #expect(Counter.initializations == 1)
    }

    @Test("an explicit conformance and inferred fields round-trip in declaration order")
    func data() {
      var meter = Meter(progress: Scalar(value: 0.5), label: "kept")
      let vector: AnimatablePair<Double, AnimatablePair<Int, AnimatableArray<Double>>> =
        meter.animatableData
      #expect(vector == .init(0.5, .init(10, .init([2, 5]))))
      meter.animatableData = .init(0.75, .init(20, .init([6, 7])))
      #expect(meter.progress.value == 0.75)
      #expect(meter.remaining == 80)
      #expect(meter.samples.elements == [6, 7])
      #expect(meter.label == "kept")
    }

    @Test("empty and handwritten witnesses retain the protocol's behavior")
    func witnesses() {
      var empty = Empty()
      empty.animatableData = EmptyAnimatableData()
      #expect(empty.label == "still")
      var custom = Custom()
      custom.animatableData = 0.5
      #expect(custom.value == 1)
    }
  }

  @Animatable
  private struct Scalar: Animatable {
    var value: Double
  }

  @Animatable
  private struct Meter<Field: Animatable> {
    var progress: Field
    @AnimatableIgnored var label: String
    var width = 10
    var samples = AnimatableArray([2.0, 5.0])
    let limit = 100
    static var axis: String { "horizontal" }
    var remaining: Int { limit - width }
  }

  @Animatable
  private struct Empty {
    @AnimatableIgnored var label = "still"
  }

  @Animatable
  private struct Custom {
    var value = 0.0
    var animatableData: Double {
      get { value / 2 }
      set { value = newValue * 2 }
    }
  }
#endif
