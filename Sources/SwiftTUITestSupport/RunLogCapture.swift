import SwiftTUIRuntime

/// Run a synchronous launch operation with an isolated log and return its diagnostics.
@_spi(Testing) @MainActor
public func withRunLogCapture<T>(_ operation: () throws -> T) throws -> (T, String) {
  let capture = try TestOutputFile()
  let log = RunLog(files: nil, standardError: capture.descriptor)
  let result = try RunLog.$substitute.withValue(log, operation: operation)
  return (result, try capture.text())
}
