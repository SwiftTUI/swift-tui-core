import SwiftCompilerPlugin
import SwiftSyntaxMacros

@main
struct SwiftTUIPlugin: CompilerPlugin {
  let providingMacros: [any Macro.Type] = [
    AnimatableMacro.self,
    AnimatableDataMacro.self,
    AnimatableIgnoredMacro.self,
    EntryMacro.self,
    StateMacro.self,
    StateProjectionMacro.self,
  ]
}
