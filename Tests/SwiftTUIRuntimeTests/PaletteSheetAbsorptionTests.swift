import Testing

@testable import SwiftTUICore
@testable import SwiftTUIRuntime
@testable import SwiftTUIViews

/// Palette-command absorption.
///
/// These tests used to observe absorption through the `paletteSheet`
/// content builder, which A5 removed — a palette is declaration plus
/// command data plus the framework's own rendering. They now assert on the
/// rendered surface instead, which is a stronger claim: it shows the
/// absorbed commands reach the *rendering*, not merely a closure.
@MainActor
@Suite
struct PaletteSheetAbsorptionTests {
  private func surface(_ view: some View, identity: String) -> String {
    DefaultRenderer().render(
      view,
      context: .init(identity: testIdentity(identity)),
      proposal: .init(width: 60, height: 16)
    ).rasterSurface.lines.joined(separator: "\n")
  }

  @Test("paletteSheet renders the palette commands absorbed from its subtree")
  func paletteSheetRendersAbsorbedCommands() {
    let rendered = surface(
      EmptyView()
        .paletteCommand(name: "Alpha", action: {})
        .paletteCommand(name: "Beta", action: {})
        .paletteSheet("Palette", isPresented: Binding.constant(true)),
      identity: "absorption-root"
    )
    #expect(rendered.contains("Alpha"))
    #expect(rendered.contains("Beta"))
    // Contribution order is preserved for an empty query: Alpha's row
    // precedes Beta's in the rendered lines.
    let lines = rendered.split(separator: "\n", omittingEmptySubsequences: false)
    let alphaLine = lines.firstIndex { $0.contains("Alpha") }
    let betaLine = lines.firstIndex { $0.contains("Beta") }
    #expect(alphaLine != nil)
    #expect(betaLine != nil)
    if let alphaLine, let betaLine {
      #expect(alphaLine < betaLine)
    }
  }

  @Test("paletteSheet still receives palette commands after toolbar composition")
  func paletteSheetReceivesCommandsAfterToolbarComposition() {
    let rendered = surface(
      ToolbarView {
        Text("body")
          .toolbarItem(.init(title: "Palette", action: {}))
      }
      .paletteCommand(name: "Alpha", action: {})
      .toolbarStyle(DefaultBottomToolbarStyle())
      .paletteSheet("Palette", isPresented: Binding.constant(true)),
      identity: "toolbar-absorption-root"
    )
    #expect(rendered.contains("Alpha"))
  }

  @Test("paletteSheet clears absorbed commands so they do not re-bubble")
  func paletteSheetClearsAbsorbedCommands() {
    let view =
      EmptyView()
      .paletteCommand(name: "Inner", action: {})
      .paletteSheet("Inner", isPresented: Binding.constant(true))

    let context = ResolveContext(identity: testIdentity("clear-root"))
    let resolved = Resolver().resolve(AnyView(view), in: context)
    let leftover = resolved.preferenceValues[PaletteCommandsPreferenceKey.self]
    #expect(leftover.isEmpty)
  }

  @Test("a dismissed palette renders no command rows")
  func dismissedPaletteRendersNothing() {
    let rendered = surface(
      EmptyView()
        .paletteCommand(name: "Alpha", action: {})
        .paletteSheet("Palette", isPresented: Binding.constant(false)),
      identity: "absent-root"
    )
    #expect(!rendered.contains("Alpha"))
    #expect(!rendered.contains("Filter commands"))
  }
}

extension PaletteSheetAbsorptionTests {
  @Test("A pushed destination hides the root's commands and exposes its own")
  func paletteFollowsVisibleNavigationSurface() {
    let rendered = surface(
      NavigationStack(path: .constant([1])) {
        Text("root")
          .paletteCommand(name: "CoveredCommand", action: {})
          .navigationDestination(for: Int.self) { _ in
            Text("detail")
              .paletteCommand(name: "VisibleCommand", action: {})
          }
      }
      .paletteSheet("Commands", isPresented: .constant(true)),
      identity: "visible-navigation-palette"
    )
    #expect(rendered.contains("VisibleCommand"))
    #expect(!rendered.contains("CoveredCommand"))
  }

  @Test("A command realized during layout is present on the first open frame")
  func paletteFollowsLayoutRealization() {
    let rendered = surface(
      GeometryReader { proxy in
        Text("Content")
          .paletteCommand(name: "Width \(proxy.size.width)", action: {})
      }
      .paletteSheet("Commands", isPresented: .constant(true)),
      identity: "late-palette"
    )
    #expect(rendered.contains("Width 60"))
  }

  @Test("Only the fitted alternative contributes commands")
  func paletteUsesPlacedAlternative() {
    let rendered = surface(
      ViewThatFits(in: .horizontal) {
        Text("Oversized").frame(width: 100)
          .paletteCommand(name: "UnusedChoice", action: {})
        Text("Selected")
          .paletteCommand(name: "VisibleChoice", action: {})
      }.paletteSheet("Commands", isPresented: .constant(true)),
      identity: "palette-alternatives")
    #expect(rendered.contains("VisibleChoice"))
    #expect(!rendered.contains("UnusedChoice"))
  }

  @Test("The final preference fold excludes late commands of a closed palette")
  func closedPaletteClearsLatePreferences() {
    let closed = GeometryReader { _ in
      Text("Base").paletteCommand(name: "Private", action: {})
    }
    .paletteSheet("Closed", isPresented: .constant(false))
    let frame = DefaultRenderer().render(
      closed, proposal: .init(width: 60, height: 16))
    #expect(frame.resolvedTree.preferenceValues[PaletteCommandsPreferenceKey.self].isEmpty)
    let outer = DefaultRenderer().render(
      VStack { closed.paletteCommand(name: "Outer", action: {}) },
      proposal: .init(width: 60, height: 16))
    let names = outer.resolvedTree.preferenceValues[PaletteCommandsPreferenceKey.self].map(\.name)
    #expect(names == ["Outer"])
  }

  @Test("Empty command declarations introduce no extra stack spacing")
  func emptyCommandSourcesKeepStackSpacing() {
    let plain = VStack(spacing: 2) {
      Text("Top")
      Text("Bottom")
    }
    let declared = VStack(spacing: 2) {
      Text("Top")
      ForEach(0..<3, id: \.self) { index in
        EmptyView().paletteCommand(name: "Command \(index)", action: {})
      }
      Text("Bottom")
    }
    #expect(surface(plain, identity: "plain") == surface(declared, identity: "declared"))
  }

  @Test("A group keeps its layout and contributes once after its children")
  func groupContributionOrderAndLayout() throws {
    let source = ToolbarView {
      VStack(spacing: 2) {
        Group {
          Text("Top").paletteCommand(name: "First", action: {})
          Text("Bottom").paletteCommand(name: "Second", action: {})
        }
        .paletteCommand(name: "GroupOnly", action: {})
        .toolbarItem(.init(title: "GroupTool", action: {}))
      }
    }
    let strip = surface(source, identity: "group-toolbar")
    let lines = strip.split(separator: "\n", omittingEmptySubsequences: false)
    let top = try #require(lines.firstIndex { $0.contains("Top") })
    let bottom = try #require(lines.firstIndex { $0.contains("Bottom") })
    #expect(bottom - top == 3)
    #expect(strip.contains("GroupTool"))
    let palette = surface(
      source.paletteSheet("Show", isPresented: .constant(true)), identity: "group-palette")
    let rows = palette.split(separator: "\n")
    let first = try #require(rows.firstIndex { $0.contains("First") })
    let second = try #require(rows.firstIndex { $0.contains("Second") })
    let group = try #require(rows.firstIndex { $0.contains("GroupOnly") })
    #expect(first < second && second < group)
    #expect(rows.filter { $0.contains("GroupOnly") }.count == 1)
  }

  @Test("Empty ForEach children keep the toolbar and palette declarations they own")
  func emptyCommandSources() {
    let source = ToolbarView {
      VStack {
        ForEach(0..<3, id: \.self) { index in
          EmptyView()
            .toolbarItem(.init(title: "Tool\(index)", action: {}))
            .paletteCommand(name: "Entry\(index)", action: {})
        }
      }
    }
    let strip = surface(source, identity: "empty-tools")
    let commands = surface(
      source.paletteSheet("Entries", isPresented: .constant(true)),
      identity: "empty-commands")
    for index in 0..<3 {
      #expect(strip.contains("Tool\(index)"))
      #expect(commands.contains("Entry\(index)"))
    }
  }

  @Test("A closed inner palette absorbs commands discovered during layout")
  func closedPaletteAbsorbsLateCommands() {
    let rendered = surface(
      VStack {
        GeometryReader { _ in
          Text("Body").paletteCommand(name: "HiddenLate", action: {})
        }
        .paletteSheet("Inner", isPresented: .constant(false))
        GeometryReader { _ in
          Text("Other").paletteCommand(name: "VisibleLate", action: {})
        }
      }.paletteSheet("Outer", isPresented: .constant(true)),
      identity: "nested-late-palette")
    #expect(!rendered.contains("HiddenLate"))
    #expect(rendered.contains("VisibleLate"))
  }

  @Test("A closed inner palette absorbs its own commands")
  func closedInnerPaletteAbsorbsCommands() {
    let rendered = surface(
      Text("Content")
        .paletteCommand(name: "PrivateCommand", action: {})
        .paletteSheet("Inner", isPresented: .constant(false))
        .paletteCommand(name: "PublicCommand", action: {})
        .paletteSheet("Outer", isPresented: .constant(true)),
      identity: "nested-palette"
    )
    #expect(rendered.contains("PublicCommand"))
    #expect(!rendered.contains("PrivateCommand"))
  }
}

extension PaletteSheetAbsorptionTests {
  @Test("Toolbar and palette collect realized lazy rows without building offscreen content")
  func collectionFollowsRealizedRows() {
    @MainActor final class Counter {
      var indices = Set<Int>()
      @ViewBuilder func row(_ index: Int) -> some View {
        let _ = indices.insert(index)
        if index == 0 || index == 999 {
          Text("Row \(index)")
            .toolbarItem(.init(title: "Tool\(index)", action: {}))
            .paletteCommand(name: "Command\(index)", action: {})
        } else {
          Text("Row \(index)")
        }
      }
    }
    let counter = Counter()
    let view = ToolbarView {
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(0..<1_000, id: \.self) { index in counter.row(index) }
        }
      }
    }
    let strip = surface(view, identity: "lazy-toolbar")
    #expect(strip.contains("Tool0"))
    #expect(!strip.contains("Tool999"))
    let palette = surface(
      view.paletteSheet("Commands", isPresented: .constant(true)),
      identity: "lazy-palette")
    #expect(palette.contains("Command0"))
    #expect(!palette.contains("Command999"))
    #expect(counter.indices.contains(0))
    #expect(!counter.indices.contains(999))
  }
}
