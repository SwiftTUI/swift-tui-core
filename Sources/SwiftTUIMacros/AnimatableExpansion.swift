#if Macros
  import SwiftSyntax
  import SwiftSyntaxBuilder
  import SwiftSyntaxMacros

  struct AnimatableMacro: MemberMacro, ExtensionMacro {
    static func expansion(
      of node: AttributeSyntax,
      attachedTo declaration: some DeclGroupSyntax,
      providingExtensionsOf type: some TypeSyntaxProtocol,
      conformingTo protocols: [TypeSyntax],
      in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
      guard declaration.is(StructDeclSyntax.self), !protocols.isEmpty else { return [] }
      return [try ExtensionDeclSyntax("extension \(type): nonisolated SwiftTUIViews.Animatable {}")]
    }

    static func expansion(
      of node: AttributeSyntax,
      providingMembersOf declaration: some DeclGroupSyntax,
      conformingTo protocols: [TypeSyntax],
      in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
      guard let structure = declaration.as(StructDeclSyntax.self) else {
        throw MacroExpansionErrorMessage("@Animatable requires a struct")
      }
      var names: [String] = []
      for member in structure.memberBlock.members {
        guard let property = member.decl.as(VariableDeclSyntax.self),
          property.isInstanceVariable
        else { continue }
        if property.hasAttribute("AnimatableIgnored") { continue }
        for binding in property.bindings {
          guard let identifier = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier else {
            throw MacroExpansionErrorMessage("declare animatable fields with individual names")
          }
          // An explicit implementation wins, including a custom computed projection.
          if identifier.text == "animatableData" { return [] }
          if let block = binding.accessorBlock {
            guard case .accessors(let accessors) = block.accessors,
              accessors.allSatisfy({ ["willSet", "didSet"].contains($0.accessorSpecifier.text) })
            else { continue }
          }
          names.append(identifier.text)
        }
      }
      // The protocol already supplies the empty witness.
      guard !names.isEmpty else { return [] }
      let access =
        structure.modifiers.first {
          ["package", "public"].contains($0.name.text)
        }.map { $0.name.text + " " } ?? ""
      let arguments = names.map { "\"\($0)\"" }.joined(separator: ", ")
      // The accessor macro removes this initializer after type checking. Both
      // the getter and the type witness use the same tree, with no runtime casts.
      return [
        """
        @SwiftTUIViews._AnimatableData(\(raw: arguments))
        \(raw: access)nonisolated var animatableData = {
          func infer<Data: SwiftTUIViews.VectorArithmetic>(_: (Self) -> Data) -> Data { .zero }
          return infer { \(raw: vector(names, root: "$0")) }
        }()
        """
      ]
    }
  }

  /// Right-nested pairs keep the first field in `first` at each level.
  private func vector(_ names: [String], root: String) -> String {
    names.reversed().reduce("") { tail, name in
      let field = "\(root).\(name)._swiftTUIAnimationVector"
      return tail.isEmpty ? field : "SwiftTUIViews.AnimatablePair(\(field), \(tail))"
    }
  }

  struct AnimatableDataMacro: AccessorMacro {
    static func expansion(
      of node: AttributeSyntax,
      providingAccessorsOf declaration: some DeclSyntaxProtocol,
      in context: some MacroExpansionContext
    ) throws -> [AccessorDeclSyntax] {
      let names =
        node.arguments?.as(LabeledExprListSyntax.self)?.compactMap {
          $0.expression.as(StringLiteralExprSyntax.self)?.segments.first?.as(
            StringSegmentSyntax.self)?.content.text
        } ?? []
      guard !names.isEmpty else {
        throw MacroExpansionErrorMessage("use @Animatable on the enclosing struct")
      }
      var path = "newValue"
      var assignments: [String] = []
      for (index, field) in names.enumerated() {
        let source = index == names.count - 1 ? path : path + ".first"
        assignments.append("self.\(field)._swiftTUIAnimationVector = \(source)")
        path += ".second"
      }
      return [
        "get { \(raw: vector(names, root: "self")) }",
        "set { \(raw: assignments.joined(separator: "\n")) }",
      ]
    }
  }

  struct AnimatableIgnoredMacro: PeerMacro {
    static func expansion(
      of node: AttributeSyntax,
      providingPeersOf declaration: some DeclSyntaxProtocol,
      in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
      guard declaration.is(VariableDeclSyntax.self) else {
        throw MacroExpansionErrorMessage("@AnimatableIgnored requires a property")
      }
      return []
    }
  }
#endif
