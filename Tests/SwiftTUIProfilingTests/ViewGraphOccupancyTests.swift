import Synchronization
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIProfiling

@MainActor
@Suite
struct ViewGraphOccupancyTests {
  @Test("An empty ViewGraph reports a zero-count occupancy snapshot")
  func emptyGraphSnapshot() {
    let snapshot = ViewGraph().memoryMetricSnapshot
    #expect(snapshot.name == "ViewGraph.nodesByNodeID")
    #expect(snapshot.count == 0)
    #expect(snapshot.detail?["visitedNodeIDs"] == 0)
  }

  @Test("A synchronized occupancy provider is surfaced by the collector")
  func synchronizedProviderCollected() {
    let snapshot = Mutex(ViewGraph().memoryMetricSnapshot)
    let token = MemoryMetricRegistry.shared.register(
      ClosureMemoryMetricProvider { snapshot.withLock { $0 } }
    )
    withExtendedLifetime(token) {
      let snapshots = MemoryMetricCollector().collect()
      #expect(snapshots.contains { $0.name == "ViewGraph.nodesByNodeID" })
    }
  }
}
