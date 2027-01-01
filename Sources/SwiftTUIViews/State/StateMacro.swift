#if Macros
  import SwiftTUICore

  /// Declares local view state backed by a private `State<Value>`.
  ///
  /// For `@State private var count = 0`, the macro stores `_count`, forwards
  /// `count` to its wrapped value and exposes `$count` as its projected binding.
  /// A private default runs only when a read needs a seed. Rebuilding the view
  /// over an initialized graph slot skips the default. Direct `State` construction
  /// and nonprivate properties keep their eager initialization.
  @attached(accessor, names: named(init), named(get), named(set))
  @attached(peer, names: prefixed(`_`), prefixed(`$`))
  public macro State(fileID: String = #fileID, line: UInt = #line, column: UInt = #column) =
    #externalMacro(module: "SwiftTUIMacros", type: "StateMacro")

  /// Declares local state with an explicit initial value.
  @attached(accessor, names: named(init), named(get), named(set))
  @attached(peer, names: prefixed(`_`), prefixed(`$`))
  public macro State<Value>(
    initialValue: Value, fileID: String = #fileID, line: UInt = #line, column: UInt = #column
  ) = #externalMacro(module: "SwiftTUIMacros", type: "StateMacro")

  /// Declares local state with an explicit wrapped value.
  @attached(accessor, names: named(init), named(get), named(set))
  @attached(peer, names: prefixed(`_`), prefixed(`$`))
  public macro State<Value>(
    wrappedValue: Value, fileID: String = #fileID, line: UInt = #line, column: UInt = #column
  ) = #externalMacro(module: "SwiftTUIMacros", type: "StateMacro")

  @attached(accessor, names: named(init), named(get), named(set))
  @attached(peer, names: prefixed(`_`), prefixed(`$`))
  package macro State(dormantPolicy: DormantStateSlotPolicy) =
    #externalMacro(module: "SwiftTUIMacros", type: "StateMacro")

  @attached(accessor, names: named(init), named(get), named(set))
  @attached(peer, names: prefixed(`_`), prefixed(`$`))
  package macro State<Value>(
    initialValueFactory: @MainActor () -> Value, dormantPolicy: DormantStateSlotPolicy
  ) = #externalMacro(module: "SwiftTUIMacros", type: "StateMacro")

  /// Supplies the binding getter when `@State` infers its value type.
  @_documentation(visibility: internal)
  @attached(accessor, names: named(get))
  public macro _StateProjection() =
    #externalMacro(module: "SwiftTUIMacros", type: "StateProjectionMacro")
#endif
