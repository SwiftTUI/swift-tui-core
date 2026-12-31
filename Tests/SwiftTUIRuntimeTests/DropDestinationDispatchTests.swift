import SwiftTUITestSupport
import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
@Suite
struct DropDestinationDispatchTests {
  private let paths = [DroppedPath("/tmp/file.txt")]

  @Test func locationFreePastePassesPathsWithNoPointerInformation() throws {
    let received = Box<[DroppedPath]>([])
    let receivedContext = Box<DropContext?>(nil)
    let h = try makeHarness {
      Text("body").focusable().dropDestination { paths, context in
        received.value = paths
        receivedContext.value = context
        return true
      }
    }
    defer { h.shutdown() }
    try h.focusText("body")
    #expect(h.runLoop.currentFocusScopePath().isEmpty)
    h.runLoop.handlePaste(PasteEvent(content: "/tmp/file.txt"))
    #expect(received.value == paths)
    #expect(receivedContext.value == DropContext())
  }

  @Test func locatedInputUsesPaddedNonFocusableBoundsAndNeverFallsBackOnAMiss() throws {
    let received = Box<[String]>([])
    let receivedContext = Box<DropContext?>(nil)
    let h = try makeHarness {
      VStack {
        Text("A").focusable().dropDestination { _ in
          received.value.append("A")
          return true
        }
        Text("B").padding(2).dropDestination { _, context in
          received.value.append("B")
          receivedContext.value = context
          return true
        }
      }
    }
    defer { h.shutdown() }
    try h.focusText("A")
    let label = try #require(h.point(forText: "B"))
    let pointer = PointerLocation.subCell(
      location: Point(x: label.x + 1.25, y: label.y),
      source: .webPixels,
      metrics: CellPixelMetrics(width: 8, height: 16, source: .reported))
    let context = DropContext(pointer: pointer, modifiers: .shift)
    _ = h.runLoop.handle(.input(.drop(paths: paths, context: context)))
    #expect(received.value == ["B"])
    #expect(receivedContext.value == context)
    let missed = h.runLoop.handleDrop(paths: paths, context: .init(location: .init(x: 39, y: 9)))
    #expect(!missed)
    #expect(received.value == ["B"])
    #expect(h.runLoop.handleDrop(paths: paths, context: .init()))
    #expect(received.value == ["B", "A"])
  }

  @Test(arguments: [true, false])
  func overlayReceivesDropsAheadOfItsBackgroundWhenEligible(hitTesting: Bool) throws {
    let received = Box<[String]>([])
    let h = try makeHarness {
      Text("base").dropDestination { _ in
        received.value.append("base")
        return true
      }.overlay {
        Text("over").dropDestination { _ in
          received.value.append("overlay")
          return true
        }.allowsHitTesting(hitTesting)
      }
    }
    defer { h.shutdown() }
    let point = try #require(h.point(forText: "over"))
    #expect(h.runLoop.handleDrop(paths: paths, context: .init(location: point)))
    #expect(received.value == [hitTesting ? "overlay" : "base"])
  }

  @Test func frontmostDeclineBubblesToEnclosingDestinationOnly() throws {
    let received = Box<[String]>([])
    let h = try makeHarness {
      ZStack {
        Text("back").dropDestination { _ in
          received.value.append("back")
          return true
        }
        Text("over").dropDestination { _ in
          received.value.append("over")
          return false
        }
        Text("gone").dropDestination { _ in
          received.value.append("disabled")
          return true
        }.disabled(true)
      }.dropDestination { _ in
        received.value.append("container")
        return true
      }
    }
    defer { h.shutdown() }
    let point = try #require(h.point(forText: "gone"))
    #expect(h.runLoop.handleDrop(paths: paths, context: .init(location: point)))
    #expect(received.value == ["over", "container"])
  }

  @Test(arguments: [true, false])
  func focusedLeafBubblesOnlyWhenDeclining(consume: Bool) throws {
    let received = Box<[String]>([])
    let h = try makeHarness {
      VStack {
        Text("body").focusable().id("rerooted").dropDestination { _ in
          received.value.append("inner")
          return consume
        }
      }.dropDestination { _ in
        received.value.append("outer")
        return true
      }
    }
    defer { h.shutdown() }
    try h.focusText("body")
    h.runLoop.handlePaste(PasteEvent(content: "/tmp/file.txt"))
    #expect(received.value == (consume ? ["inner"] : ["inner", "outer"]))
  }

  @Test func nestedSingleChildGroupsBubbleAndRebindAfterAnUpdate() throws {
    let received = Box<[String]>([])
    let h = try makeHarness { RebindingDropGroups(received: received) }
    defer { h.shutdown() }
    for version in 0...2 {
      try h.focusText("Target")
      h.runLoop.handlePaste(PasteEvent(content: "/tmp/file.txt"))
      #expect(received.value == ["inner-\(version)", "outer-\(version)"])
      received.value = []
      try h.clickText("Rebuild")
    }
  }

  @Test func splicedGroupKeepsItsLayoutAndOneDestinationAcrossBothChildren() throws {
    let received = Box<[String]>([])
    let h = try makeHarness {
      HStack(spacing: 3) {
        Group {
          Text("First").focusable().dropDestination { _ in
            received.value.append("inner")
            return false
          }
          Text("Second")
        }.dropDestination { _ in
          received.value.append("group")
          return true
        }
        Text("After")
      }
    }
    defer { h.shutdown() }
    #expect(h.frame.contains("First   Second   After"))
    let first = try #require(h.point(forText: "First"))
    let second = try #require(h.point(forText: "Second"))
    let after = try #require(h.point(forText: "After"))
    #expect(h.runLoop.handleDrop(paths: paths, context: .init(location: first)))
    #expect(received.value == ["inner", "group"])
    received.value = []
    #expect(h.runLoop.handleDrop(paths: paths, context: .init(location: second)))
    #expect(received.value == ["group"])
    let miss = h.runLoop.handleDrop(paths: paths, context: .init(location: after))
    #expect(!miss)
    #expect(received.value == ["group"])
    received.value = []
    _ = h.runLoop.focusTracker.clearFocus()
    #expect(h.runLoop.handleDrop(paths: paths, context: .init()))
    #expect(received.value == ["inner", "group"])
  }

  @Test func chainedDropsOnTheSameLeafBubbleInModifierOrder() throws {
    let received = Box<[String]>([])
    let h = try makeHarness {
      Text("Target")
        .dropDestination { _ in
          received.value.append("inner")
          return false
        }
        .dropDestination { _ in
          received.value.append("outer")
          return false
        }
    }
    defer { h.shutdown() }
    let consumed = h.runLoop.handleDrop(paths: paths, context: .init())
    #expect(!consumed)
    #expect(received.value == ["inner", "outer"])
  }

  @Test func oneVisibleChainCanHandlePasteWithOutsideFocusOrNoFocus() throws {
    let received = Box<[DroppedPath]>([])
    let h = try makeHarness {
      VStack {
        Text("outside").focusable()
        Text("drag files here").dropDestination { paths in
          received.value += paths
          return true
        }
      }
    }
    defer { h.shutdown() }
    try h.focusText("outside")
    h.runLoop.handlePaste(PasteEvent(content: "/tmp/file.txt"))
    #expect(received.value == paths)
    _ = h.runLoop.focusTracker.clearFocus()
    #expect(h.runLoop.handleDrop(paths: paths, context: .init()))
    #expect(received.value == paths + paths)
  }

  @Test func siblingDestinationsHaveNoLocationFreeWinner() throws {
    let received = Box(0)
    let h = try makeHarness {
      VStack {
        Text("A").dropDestination { _ in
          received.value += 1
          return true
        }
        Text("B").dropDestination { _ in
          received.value += 1
          return true
        }
      }
    }
    defer { h.shutdown() }
    #expect(!h.runLoop.handleDrop(paths: paths, context: .init()))
    #expect(received.value == 0)
  }

  @Test func sharedAncestorDeclinesOnceAndTextInputReceivesThePaste() throws {
    let received = Box<[String]>([])
    let text = Box("")
    let h = try makeHarness {
      VStack {
        TextField("Name", text: Binding(get: { text.value }, set: { text.value = $0 }))
          .id(testIdentity("field"))
        Text("child").dropDestination { _ in
          received.value.append("child")
          return false
        }
      }.dropDestination { _ in
        received.value.append("parent")
        return false
      }
    }
    defer { h.shutdown() }
    _ = h.runLoop.focusTracker.setFocus(to: testIdentity("field"))
    h.runLoop.handlePaste(PasteEvent(content: "/tmp/file.txt"))
    #expect(received.value == ["parent", "child"])
    #expect(text.value == "/tmp/file.txt")
    h.runLoop.handlePaste(PasteEvent(content: "ordinary text"))
    #expect(received.value == ["parent", "child"])
    #expect(text.value.contains("ordinary text"))
  }

  @Test func consumedPathNeverReachesFocusedTextInput() throws {
    let text = Box("")
    let received = Box<[DroppedPath]>([])
    let h = try makeHarness {
      TextField("Name", text: Binding(get: { text.value }, set: { text.value = $0 }))
        .id(testIdentity("field")).dropDestination { paths in
          received.value = paths
          return true
        }
    }
    defer { h.shutdown() }
    _ = h.runLoop.focusTracker.setFocus(to: testIdentity("field"))
    h.runLoop.handlePaste(PasteEvent(content: "/tmp/file.txt"))
    #expect(received.value == paths)
    #expect(text.value.isEmpty)
  }

  @Test func modalMissAndRefusalDoNotReachBackgroundDestinations() throws {
    let received = Box<[String]>([])
    let h = try makeHarness { ModalDropProbe(received: received) }
    defer { h.shutdown() }
    try h.clickText("Open")
    let modal = try #require(h.point(forText: "Modal"))
    #expect(!h.runLoop.handleDrop(paths: paths, context: .init(location: modal)))
    #expect(!h.runLoop.handleDrop(paths: paths, context: .init()))
    #expect(!h.runLoop.handleDrop(paths: paths, context: .init(location: .zero)))
    #expect(received.value == ["modal", "enclosing", "modal", "enclosing"])
    try h.pressKey(.init(.escape))
    #expect(h.runLoop.handleDrop(paths: paths, context: .init()))
    #expect(received.value == ["modal", "enclosing", "modal", "enclosing", "background"])
  }

  @Test func ownerStateAndEnvironmentSurviveDispatchUntilRemoval() throws {
    let h = try makeHarness { StatefulDropProbe().environment(\.dropLabel, "files") }
    defer { h.shutdown() }
    let destination = try #require(
      h.runLoop.routingSemanticSnapshot.dropDestinations.unambiguousPath.last)
    #expect(h.runLoop.handleDrop(paths: paths, context: .init()))
    try h.render()
    #expect(h.frame.contains("files-1"))
    try h.clickText("Remove")
    #expect(h.runLoop.liveDropDestinationRegistry.handler(at: destination) == nil)
    #expect(!h.runLoop.handleDrop(paths: paths, context: .init()))
  }

  private func makeHarness<Content: View>(
    @ViewBuilder content: @escaping () -> Content
  ) throws -> StressRuntimeHarness<Content> {
    try StressRuntimeHarness(
      rootIdentity: testIdentity("drop-root"), size: .init(width: 40, height: 10), content: content)
  }
}

@MainActor
private final class Box<Value> {
  var value: Value
  init(_ initial: Value) { value = initial }
}

@MainActor
private struct ModalDropProbe: @MainActor View {
  let received: Box<[String]>
  @State private var shown = false
  var body: some View {
    Button("Open") { shown = true }
      .frame(width: 40, height: 10)
      .dropDestination { _ in
        received.value.append("background")
        return true
      }
      .sheet(isPresented: $shown) {
        Text("Modal").dropDestination { _ in
          received.value.append("modal")
          return false
        }.dropDestination { _ in
          received.value.append("enclosing")
          return false
        }
      }
  }
}

private enum DropLabelKey: EnvironmentKey { static let defaultValue = "absent" }
extension EnvironmentValues {
  fileprivate var dropLabel: String {
    get { self[DropLabelKey.self] }
    set { self[DropLabelKey.self] = newValue }
  }
}

private struct StatefulDropProbe: View {
  @State private var attached = true
  @State private var result = "empty"
  @Environment(\.dropLabel) private var label
  var body: some View {
    VStack {
      Button("Remove") { attached = false }
      Text(result)
      if attached {
        Text("Destination").dropDestination { paths in
          result = "\(label)-\(paths.count)"
          return true
        }
      }
    }
  }
}

@MainActor
private struct RebindingDropGroups: @MainActor View {
  let received: Box<[String]>
  @State private var version = 0

  var body: some View {
    let current = version
    VStack {
      Button("Rebuild") { version += 1 }
      Group {
        Group {
          Text("Target").id(testIdentity("group-target")).focusable()
        }.dropDestination { _ in
          received.value.append("inner-\(current)")
          return false
        }
      }.dropDestination { _ in
        received.value.append("outer-\(current)")
        return true
      }
    }
  }
}
