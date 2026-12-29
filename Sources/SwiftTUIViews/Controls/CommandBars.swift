public import SwiftTUICore

/// A filled, single-row status bar. When space is short, the middle
/// yields first, followed by the leading and finally the trailing slot.
public struct StatusBar<Leading: View, Middle: View, Trailing: View>: View {
  private let leading: Leading
  private let middle: Middle
  private let trailing: Trailing

  public init(
    @ViewBuilder leading: () -> Leading, @ViewBuilder middle: () -> Middle,
    @ViewBuilder trailing: () -> Trailing
  ) {
    self.leading = leading()
    self.middle = middle()
    self.trailing = trailing()
  }

  public var body: some View {
    HStack(spacing: 0) {
      leading.layoutPriority(1)
      middle.frame(maxWidth: .infinity, alignment: .center)
      trailing.layoutPriority(2)
    }
    .lineLimit(1)
    .frame(maxWidth: .infinity).frame(height: 1)
    .background(.terminalRow(.neutral, isOdd: true))
  }
}

/// A row of standard menus. Use the horizontal arrows to move between
/// triggers and Return to focus the first command. Up and Down wrap through
/// the commands. Return or Space runs one, and Escape cancels the menu.
/// Both activation and cancellation restore focus to the trigger.
public struct MenuBar: View {
  /// A menu command. The optional chord describes the application's binding.
  public struct Command: Sendable {
    let title: String
    let isChecked: Bool
    let chord: KeyPress?
    let perform: @MainActor @Sendable () -> Void

    public init(
      _ title: String, isChecked: Bool = false, chord: KeyPress? = nil,
      action: @escaping @MainActor @Sendable () -> Void
    ) {
      self.title = title
      self.isChecked = isChecked
      self.chord = chord
      perform = action
    }
  }

  public struct Item: Sendable {
    let title: String
    let commands: [Command]

    public init(_ title: String, commands: [Command]) {
      self.title = title
      self.commands = commands
    }
  }

  private let items: [Item]
  @FocusState private var active: Int?

  public init(_ items: [Item]) { self.items = items }

  public var body: some View {
    HStack(spacing: 1) {
      ForEach(items.indices, id: \.self) { index in
        Menu(items[index].title) { presentation in
          Entries(commands: items[index].commands, presentation: presentation) {
            active = index
          }
        }
        .focused($active, equals: index)
        .onKeyPress(.arrowLeft) { _ in
          active = index > 0 ? index - 1 : items.count - 1
          return .handled
        }
        .onKeyPress(.arrowRight) { _ in
          active = (index + 1) % items.count
          return .handled
        }
      }
    }
    .frame(height: 1)
  }

  private struct Entries: View {
    let commands: [Command]
    let presentation: Binding<Bool>
    let restoreFocus: @MainActor @Sendable () -> Void
    @Environment(\.chromeGlyphs) private var glyphs
    @FocusState private var selected: Int?

    private func close() {
      presentation.wrappedValue = false
      restoreFocus()
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(commands.indices, id: \.self) { index in
          let command = commands[index]
          let mark = command.isChecked ? glyphs.success : " "
          Button(mark + " " + command.title) {
            close()
            command.perform()
          }
          .systemHint(command.chord.map { KeyHint($0, "").keycap(using: glyphs) })
          .focused($selected, equals: index)
          .onKeyPress(.arrowUp) { _ in
            selected = index > 0 ? index - 1 : commands.count - 1
            return .handled
          }
          .onKeyPress(.arrowDown) { _ in
            selected = (index + 1) % commands.count
            return .handled
          }
        }
      }
      .onAppear {
        if let first = commands.indices.first { selected = first }
      }
      .onKeyPress(.escape) { _ in
        close()
        return .handled
      }
    }
  }
}
