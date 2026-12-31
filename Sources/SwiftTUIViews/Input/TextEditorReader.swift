import SwiftTUICore

/// Access to the most recently focused editor below a text editor reader.
///
/// The proxy revalidates the editor's identity and focus scope at each call.
/// It carries no text or selection. A removed editor, a new document, or
/// a different focused editor makes an old target unavailable.
public struct TextEditorActions: Sendable {
  private let bridge: ConfinedValue<TextEditorReaderScope>

  init(_ bridge: TextEditorReaderScope) { self.bridge = ConfinedValue(bridge) }

  /// Whether the active editor can perform this command now.
  public func canPerform(
    _ command: TextEditingCommand,
    isolation: isolated (any Actor)? = #isolation
  ) -> Bool {
    bridge.withValue(on: isolation) { $0.target?.canPerform(command) ?? false } ?? false
  }

  /// Executes a command using the same validation as the editor's own menu.
  @discardableResult
  public func perform(
    _ command: TextEditingCommand,
    isolation: isolated (any Actor)? = #isolation
  ) -> TextEditingResult {
    bridge.withValue(on: isolation) { bridge in
      guard let editor = bridge.target else { return .unavailable }
      return editor.dispatch {
        guard !editor.synchronize(), editor.canPerform(command) else { return .unavailable }
        editor.keys?.focusEditor?(editor.identity)
        return editor.perform(command)
      }
    } ?? .unavailable
  }

  /// The commands currently available in the editor's Edit menu.
  ///
  /// Read them in a view or in an action of a view. A property cannot take the
  /// isolation of its caller, so elsewhere this is empty.
  public var commands: [TextEditingCommand] { bridge.value()?.target?.availableActions ?? [] }

  /// The command's localized name in the target editor's menu.
  public func name(
    for command: TextEditingCommand,
    isolation: isolated (any Actor)? = #isolation
  ) -> String {
    bridge.withValue(on: isolation) { $0.target?.services.name(for: command) }
      .flatMap { $0 } ?? command.displayName
  }

  /// The active shortcut labels the originating keyboard can represent.
  /// Empty until the editor receives input from a known source.
  public func shortcuts(
    for command: TextEditingCommand,
    isolation: isolated (any Actor)? = #isolation
  ) -> [String] {
    bridge.withValue(on: isolation) { $0.target?.shortcutLabels(for: command) ?? [] } ?? []
  }
}

/// Gives buttons and menus access to a descendant editor while they have focus.
///
/// Place a toolbar and the editor in the same reader. Commands act on the
/// committed editor registration, including through a custom editor style.
public struct TextEditorReader<Content: View>: PrimitiveView, IterativeResolvableView {
  private let content: (TextEditorActions) -> Content
  private let authoringScope: CapturedSubviewScope
  @State(initialValueFactory: { TextEditorReaderScope() }, dormantPolicy: .transient)
  private var bridge: TextEditorReaderScope

  /// Builds content with an action proxy scoped to this reader.
  public init(@ViewBuilder content: @escaping (TextEditorActions) -> Content) {
    self.content = content
    authoringScope = makeCapturedSubviewScope()
  }

  package func makeResolveWork(in context: ResolveContext) -> ResolveWork<[ResolvedNode]> {
    withDynamicPropertyUpdateScope(self, for: context) {
      let bridge = self.bridge
      bridge.readerIdentity = context.identity
      bridge.parent = context.environmentValues.textEditorReaderScope
      let child = context.child(component: .named("TextEditorReaderContent"))
        .settingEnvironment(\.textEditorReaderScope, to: bridge)
      return withStateOwnerScope(authoringScope.stateOwnerScope) {
        let view = context.trackingObservableAccess { content(TextEditorActions(bridge)) }
        return view.resolveElementsWork(in: child)
      }
    }
  }
}

final class TextEditorReaderScope {
  weak var parent: TextEditorReaderScope?
  var readerIdentity: Identity?
  private var observed = false
  var observers: Set<Identity> {
    var result = parent?.observers ?? []
    if observed, let readerIdentity { result.insert(readerIdentity) }
    return result
  }
  private weak var registry: KeyHandlerRegistry?
  private weak var document: StateValueIdentity?
  private var identity: Identity?

  func register(_ editor: TextInputController) {
    registry = editor.keys
    document = editor.token
    identity = editor.identity
    parent?.register(editor)
  }

  var target: TextInputController? {
    observed = true
    guard let identity, let registry, let document,
      registry.lastEditorDocument == ObjectIdentifier(document),
      let editor = registry.textEditor(identity: identity) as? TextInputController,
      editor.token === document, editor.enabled, !editor.isSecure,
      registry.permitsEditorAction?(identity) != false
    else { return nil }
    if let focused = registry.currentFocus?(),
      let active = registry.textEditor(identity: focused), active.documentID != editor.documentID
    {
      self.document = nil
      return nil
    }
    return editor
  }
}

private enum EditorReaderKey: EnvironmentKey, UnattributedEnvironmentKey {
  static let defaultValue: ConfinedValue<TextEditorReaderScope>? = nil
}

extension EnvironmentValues {
  var textEditorReaderScope: TextEditorReaderScope? {
    get { self[EditorReaderKey.self]?.value() }
    set { self[EditorReaderKey.self] = newValue.map { ConfinedValue($0) } }
  }
}
