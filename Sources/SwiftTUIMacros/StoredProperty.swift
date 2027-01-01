#if Macros
  import SwiftSyntax
  import SwiftSyntaxMacros

  /// A single instance property before the compiler attaches accessors.
  struct StoredProperty {
    let name: String
    let binding: PatternBindingSyntax
    let variable: VariableDeclSyntax

    init(_ declaration: some DeclSyntaxProtocol, macro: String) throws {
      guard let variable = declaration.as(VariableDeclSyntax.self),
        variable.isInstanceVariable,
        variable.bindings.count == 1,
        let binding = variable.bindings.first,
        binding.accessorBlock == nil,
        let identifier = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.identifier
      else {
        throw MacroExpansionErrorMessage("@\(macro) requires one stored instance 'var'")
      }
      name = identifier.name
      self.binding = binding
      self.variable = variable
    }

    var access: String {
      variable.modifiers.first {
        $0.detail == nil && ["private", "fileprivate", "package", "public"].contains($0.name.text)
      }?.name.text ?? ""
    }

    var type: TypeSyntax? { binding.typeAnnotation?.type.trimmed }
    var initialValue: ExprSyntax? { binding.initializer?.value.trimmed }
  }

  extension VariableDeclSyntax {
    func hasAttribute(_ name: String) -> Bool {
      attributes.contains { $0.as(AttributeSyntax.self)?.attributeName.simpleName == name }
    }

    var isInstanceVariable: Bool {
      bindingSpecifier.tokenKind == .keyword(.var)
        && !modifiers.contains {
          [.keyword(.static), .keyword(.class), .keyword(.lazy)].contains($0.name.tokenKind)
        }
    }
  }

  extension TypeSyntax {
    var simpleName: String? {
      self.as(IdentifierTypeSyntax.self)?.name.text ?? self.as(MemberTypeSyntax.self)?.name.text
    }

    var optionalValue: TypeSyntax? {
      if let optional = self.as(OptionalTypeSyntax.self) { return optional.wrappedType }
      guard simpleName == "Optional" else { return nil }
      let arguments =
        self.as(IdentifierTypeSyntax.self)?.genericArgumentClause
        ?? self.as(MemberTypeSyntax.self)?.genericArgumentClause
      return arguments?.arguments.first?.argument.as(TypeSyntax.self)
    }
  }
#endif
