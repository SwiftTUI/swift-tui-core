import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

@MainActor
@Suite
struct DropDestinationTests {
  @Test func aPlainViewOwnsTheRegistrationWithoutIntroducingFocusOrPointerRegions() {
    let registry = DropDestinationRegistry()
    let destination = Text("Files").dropDestination { _ in true }
    var context = ResolveContext(identity: testIdentity("drop-root"))
    context.draftDropDestinationRegistry = registry
    let resolved = Resolver().resolve(AnyView(destination), in: context)
    var pending = [resolved]
    var registered: [Identity] = []
    while let node = pending.popLast() {
      if node.semanticMetadata.isDropDestination {
        registered.append(node.identity)
        #expect(registry.handler(at: node.identity) != nil)
      }
      pending.append(contentsOf: node.children)
    }
    #expect(registered.count == 1)
    let snapshot = DefaultRenderer().render(
      destination, proposal: .init(width: 20, height: 8)
    ).semanticSnapshot
    #expect(snapshot.focusRegions.isEmpty)
    #expect(snapshot.interactionRegions.isEmpty)
    #expect(snapshot.dropDestinations.unambiguousPath.count == 1)
  }

  @Test func modifierOrderDeterminesThePlacedBounds() {
    let inside = DefaultRenderer().render(
      Text("Files").dropDestination { _ in true }.padding(2),
      proposal: .init(width: 20, height: 8)
    ).semanticSnapshot.dropDestinations
    let outside = DefaultRenderer().render(
      Text("Files").padding(2).dropDestination { _, _ in true },
      proposal: .init(width: 20, height: 8)
    ).semanticSnapshot.dropDestinations
    #expect(inside.path(at: .init(x: 0.5, y: 0.5)).isEmpty)
    #expect(inside.path(at: .init(x: 2.5, y: 2.5)).count == 1)
    #expect(outside.path(at: .init(x: 0.5, y: 0.5)).count == 1)
    #expect(outside.path(at: .init(x: 9, y: 0)).isEmpty)
  }

  @Test func spatialTargetsRespectInheritedClipsAndContentShapes() {
    var triangle = Path()
    triangle.move(to: .zero)
    triangle.addLine(to: .init(x: 6, y: 0))
    triangle.addLine(to: .init(x: 0, y: 6))
    triangle.close()
    let snapshot = DefaultRenderer().render(
      Text("Files").frame(width: 8, height: 6)
        .dropDestination { _ in true }
        .contentShape(triangle)
        .frame(width: 4, height: 6, alignment: .topLeading)
        .clipped(),
      proposal: .init(width: 20, height: 8)
    ).semanticSnapshot.dropDestinations
    #expect(snapshot.path(at: .init(x: 1, y: 1)).count == 1)
    #expect(snapshot.path(at: .init(x: 3.5, y: 4)).isEmpty)
    #expect(snapshot.path(at: .init(x: 4.5, y: 0.5)).isEmpty)
  }
}
