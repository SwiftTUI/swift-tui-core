import Testing

@testable import SwiftTUICore
@testable import SwiftTUIViews

@MainActor
@Suite
struct OverlayStackTests {
  @Test("A hosted declaration keeps its style and dismissal but reads the receiving frame's focus")
  func portalEnvironmentHandoff() throws {
    @MainActor final class Probe {
      var delivered: EnvironmentValues?
      var dismissals = 0
    }
    let probe = Probe()
    let portal = PresentationPortalState()
    var source = EnvironmentValues()
    source.focusedIdentity = testIdentity("PreviousFocus")
    source.pressedIdentity = testIdentity("PreviousPress")
    source.tintStyle = .color(.red)
    source.dismissAction = .init(presentation: "Parent") { probe.dismissals += 1 }
    portal.injectHandles(into: &source, hostIdentity: testIdentity("Portal"), invalidator: nil)

    var frame = EnvironmentValues()
    frame.focusedIdentity = testIdentity("CurrentFocus")
    frame.pressedIdentity = testIdentity("CurrentPress")
    frame.tintStyle = .color(.blue)
    var entry = overlayEntry(id: "notice", zIndex: 1, activationOrdinal: 1)
    entry.sourceEnvironmentValues = source
    entry.payload = PortalAttachmentPayload {
      EnvironmentReader(\.self) { values in
        let _ = { probe.delivered = values }()
        Text("Notice")
      }
    }
    _ = composeOverlayStackTree(
      baseNode: ResolvedNode(identity: testIdentity("Base"), kind: .view(.init("Base"))),
      entries: [entry], in: .init(identity: testIdentity("Portal"), environmentValues: frame))

    let delivered = try #require(probe.delivered)
    #expect(delivered.focusedIdentity == frame.focusedIdentity)
    #expect(delivered.pressedIdentity == frame.pressedIdentity)
    #expect(delivered.tintStyle == source.tintStyle)
    #expect(delivered.toastPresentationCoordinator.isAvailable)
    #expect(delivered.isPresented)
    delivered.dismiss()
    #expect(probe.dismissals == 1)
  }

  @Test("overlay stack orders entries and gates modal base interaction")
  func overlayStackOrdersEntriesAndGatesModalBase() throws {
    var baseSemantics = SemanticMetadata(focusScopeBoundary: true)
    baseSemantics.isFocusable = true
    let baseIdentity = testIdentity("Scene")
    let rootIdentity = testIdentity("PortalRoot")
    let baseNode = ResolvedNode(
      identity: baseIdentity,
      kind: .view(.init("Base")),
      semanticMetadata: baseSemantics
    )

    let stack = composeOverlayStackTree(
      baseNode: baseNode,
      entries: [
        overlayEntry(id: "later-low", zIndex: 1, activationOrdinal: 20),
        overlayEntry(id: "top", zIndex: 2, activationOrdinal: 1),
        overlayEntry(id: "earlier-low", zIndex: 1, activationOrdinal: 10),
      ],
      in: .init(identity: rootIdentity)
    )

    let base = try #require(stack.children.first)
    let overlays = try #require(stack.children.last)

    #expect(stack.kind == .view(.overlayStack))
    #expect(stack.semanticMetadata.focusScopeBoundary)
    #expect(stack.semanticMetadata.focusScopeIdentity == baseIdentity)
    #expect(base.identity == baseIdentity)
    #expect(base.semanticMetadata.interactionAvailability == .disabled(reason: .modalOverlay))
    #expect(
      overlays.children.map(\.identity.path) == [
        "\(rootIdentity.path)/PortalHost/overlays/entry:top",
        "\(rootIdentity.path)/PortalHost/overlays/entry:earlier-low",
        "\(rootIdentity.path)/PortalHost/overlays/entry:later-low",
      ])
  }

  @Test("overlay entries expose typed declaration owner edge and structural stable keys")
  func overlayEntriesExposeDeclarationOwnerEdgeAndStructuralStableKeys() throws {
    let baseNode = ResolvedNode(
      identity: testIdentity("Scene", "Base"),
      kind: .view(.init("Base"))
    )
    let portalContext = ResolveContext(identity: testIdentity("PortalRoot"))
    let rekeyedContext = portalContext.replacingIdentity(with: testIdentity("RuntimePortalRoot"))
    let sourceStructuralPath = StructuralPath(identity: testIdentity("Scene", "Owner"))
    let sourceEntity = EntityIdentity("owner")
    let portalEntryID = PortalEntryID(
      sourceIdentity: testIdentity("Scene", "Owner"),
      sourceStructuralPath: sourceStructuralPath,
      sourceEntityIdentity: sourceEntity,
      token: .family(.sheet)
    )

    let stack = composeOverlayStackTree(
      baseNode: baseNode,
      entries: [
        overlayEntry(
          id: "legacy-entry-id",
          portalEntryID: portalEntryID,
          zIndex: 1,
          activationOrdinal: 1
        )
      ],
      in: rekeyedContext
    )

    let overlays = try #require(stack.children.last)
    let entry = try #require(overlays.children.first)
    let ownerEdge = try #require(entry.declarationOwnerEdge)

    #expect(stack.identity == rekeyedContext.identity)
    #expect(stack.structuralPath == portalContext.structuralPath)
    #expect(stack.structuralEdgeRole == .stackingContext)
    #expect(stack.surfaceComposition.stableKey == "overlay-stack:\(portalContext.structuralPath)")
    #expect(overlays.surfaceComposition.stableKey == "overlay-host:\(overlays.structuralPath)")
    #expect(entry.structuralEdgeRole == .detachedOverlayEntry)
    #expect(entry.surfaceComposition.stableKey == portalEntryID.placementStableKey)
    #expect(ownerEdge.sourceIdentity == testIdentity("Scene", "Owner"))
    #expect(ownerEdge.sourceStructuralPath == sourceStructuralPath)
    #expect(ownerEdge.sourceEntityIdentity == sourceEntity)
    #expect(ownerEdge.placementRoot == entry.structuralPath)
    #expect(ownerEdge.token == .family(.sheet))
  }

  private func overlayEntry(
    id: String,
    portalEntryID: PortalEntryID? = nil,
    zIndex: Int,
    activationOrdinal: Int
  ) -> OverlayStackEntry {
    OverlayStackEntry(
      id: .unowned(id),
      portalEntryID: portalEntryID,
      ordering: .init(
        zIndex: zIndex,
        activationOrdinal: activationOrdinal,
        stableTieBreaker: id
      ),
      kindName: "TestOverlay",
      modalPolicy: id == "top" ? .disablesBaseInteraction : .nonModal,
      acceptsEscape: true,
      dismiss: ConfinedAction(perform: {}),
      payload: PortalAttachmentPayload {
        Text(id)
      }
    )
  }
}
