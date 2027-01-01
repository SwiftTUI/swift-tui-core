#if Macros
  import SwiftSyntax
  import SwiftSyntaxBuilder
  import SwiftSyntaxMacros

  struct StateMacro: PeerMacro, AccessorMacro {
    static func expansion(
      of node: AttributeSyntax,
      providingPeersOf declaration: some DeclSyntaxProtocol,
      in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
      let state: StateDeclaration
      do {
        state = try StateDeclaration(node, declaration, context)
      } catch {
        // recovery-ok: the accessor expansion diagnoses the same invalid declaration.
        return []
      }
      let name = state.property.name
      let type = state.property.type.map { "<\($0)>" } ?? ""
      // A style may isolate just this property. Peers don't inherit its attributes.
      let isolation = state.property.variable.hasAttribute("MainActor") ? "@MainActor " : ""
      let storage: DeclSyntax
      if state.hasSeed {
        let arguments = state.initializerArguments(seed: state.seed)
        storage = """
          \(raw: isolation)private var _\(raw: name) = SwiftTUIViews.State\(raw: type)(\(raw: arguments))
          """
      } else {
        storage = "\(raw: isolation)private var _\(raw: name): SwiftTUIViews.State\(raw: type)"
      }

      let access = state.property.access
      let modifier = isolation + (access.isEmpty ? "" : access + " ")
      let projection: DeclSyntax
      if let type = state.property.type {
        projection = """
          \(raw: modifier)var $\(raw: name): SwiftTUIViews.Binding<\(type)> {
            self._\(raw: name).projectedValue
          }
          """
      } else if let seed = state.seed {
        // An accessor macro retains initializer type inference. This expression
        // is never evaluated and the projection stores no second copy of state.
        projection = """
          @SwiftTUIViews._StateProjection
          \(raw: modifier)var $\(raw: name) = SwiftTUIViews.State(wrappedValue: \(seed)).projectedValue
          """
      } else {
        throw MacroExpansionErrorMessage("specify the type of this @State property")
      }
      return [storage, projection]
    }

    static func expansion(
      of node: AttributeSyntax,
      providingAccessorsOf declaration: some DeclSyntaxProtocol,
      in context: some MacroExpansionContext
    ) throws -> [AccessorDeclSyntax] {
      let state = try StateDeclaration(node, declaration, context)
      let name = state.property.name
      var accessors: [AccessorDeclSyntax] = []
      // Keep definite initialization and memberwise initialization for values
      // supplied by the caller. A private inline default lives on the peer only.
      if !state.hasSeed || (state.property.initialValue != nil && !state.isDeferred) {
        let arguments = state.initializerArguments(seed: "initialValue")
        accessors.append(
          """
          @storageRestrictions(initializes: _\(raw: name))
          init(initialValue) { _\(raw: name) = SwiftTUIViews.State(\(raw: arguments)) }
          """)
      }
      accessors.append("get { self._\(raw: name).wrappedValue }")
      let isClass = context.lexicalContext.first?.is(ClassDeclSyntax.self) == true
      let modifier = isClass ? "" : "nonmutating "
      accessors.append("\(raw: modifier)set { self._\(raw: name).wrappedValue = newValue }")
      return accessors
    }
  }

  private struct StateDeclaration {
    let property: StoredProperty
    let seed: ExprSyntax?
    let arguments: LabeledExprListSyntax
    let location: AbstractSourceLocation

    init(
      _ node: AttributeSyntax, _ declaration: some DeclSyntaxProtocol,
      _ context: some MacroExpansionContext
    ) throws {
      let property = try StoredProperty(declaration, macro: "State")
      let arguments = node.arguments?.as(LabeledExprListSyntax.self) ?? []
      let explicit = arguments.first { ["initialValue", "wrappedValue"].contains($0.label?.text) }
      if explicit != nil && property.initialValue != nil {
        throw MacroExpansionErrorMessage("provide the initial state value only once")
      }
      guard let location = context.location(of: node) else {
        throw MacroExpansionErrorMessage("cannot locate the @State declaration")
      }
      self.property = property
      self.arguments = arguments
      self.location = location
      seed =
        property.initialValue ?? explicit?.expression.trimmed
        ?? (property.type?.optionalValue != nil
          && !arguments.contains { $0.label?.text == "initialValueFactory" } ? "nil" : nil)
    }

    var hasSeed: Bool {
      seed != nil || arguments.contains { $0.label?.text == "initialValueFactory" }
    }
    var isDeferred: Bool {
      property.access == "private" && seed != nil
        && !arguments.contains { $0.label?.text == "dormantPolicy" }
    }

    func initializerArguments(seed: ExprSyntax?) -> String {
      var items: [String] = []
      if let seed {
        items.append(isDeferred ? "_deferredValue: { \(seed) }" : "wrappedValue: \(seed)")
      }
      for argument in arguments
      where ["initialValueFactory", "dormantPolicy"].contains(argument.label?.text) {
        items.append(argument.with(\.trailingComma, nil).trimmedDescription)
      }
      // Locations from the generated file would give unrelated fields the same slot.
      let defaults = [
        ("fileID", location.file), ("line", location.line), ("column", location.column),
      ]
      for (label, value) in defaults {
        let override = arguments.first { $0.label?.text == label }?.expression.trimmed
        items.append("\(label): \(override ?? value)")
      }
      return items.joined(separator: ", ")
    }
  }

  struct StateProjectionMacro: AccessorMacro {
    static func expansion(
      of node: AttributeSyntax,
      providingAccessorsOf declaration: some DeclSyntaxProtocol,
      in context: some MacroExpansionContext
    ) throws -> [AccessorDeclSyntax] {
      let property = try StoredProperty(declaration, macro: "StateProjection")
      return ["get { self._\(raw: property.name.dropFirst()).projectedValue }"]
    }
  }
#endif
