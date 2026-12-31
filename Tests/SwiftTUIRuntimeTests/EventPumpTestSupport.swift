@testable import SwiftTUIRuntime

extension RunLoop {
  /// An event pump whose loops already run, for tests that drive the pump
  /// directly instead of through ``RunLoop/run()``. The run owns these loops
  /// as child tasks (`withEventPump`); a test that keeps the old
  /// "make, then `defer { cancel() }`" shape gets them as test-owned tasks
  /// that the returned pump's `cancel` also cancels.
  func makeTestEventPump() -> EventPump {
    var pump = makeEventPump()
    let tasks = pump.workers.map { worker in
      Task.detached { await worker() }
    }
    let cancel = pump.cancel
    pump.cancel = {
      cancel()
      for task in tasks { task.cancel() }
    }
    pump.workers = []
    return pump
  }
}
