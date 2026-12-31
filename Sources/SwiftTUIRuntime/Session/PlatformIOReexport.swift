// Re-exports `DedicatedThreadExecutor` (POSIX only; WASI is single-threaded)
// so a session owner can name it from `SwiftTUIRuntime` or `SwiftTUI`. The
// module's other public symbol is `TerminalSignal`.
@_exported public import SwiftTUIPlatformIO
