#if Macros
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
#else
  // A whole-package build still links every macro executable. No client
  // loads this entry point when the Macros trait is off.
  @main
  struct SwiftTUIPlugin {
    static func main() {}
  }
#endif
