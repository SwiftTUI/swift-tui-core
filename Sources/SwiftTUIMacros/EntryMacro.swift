#if Macros
  import SwiftSyntax
  import SwiftSyntaxBuilder
  import SwiftSyntaxMacros

  struct EntryMacro: PeerMacro, AccessorMacro {
    static func expansion(
      of node: AttributeSyntax,
      providingPeersOf declaration: some DeclSyntaxProtocol,
      in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
      do {
        let entry = try EntryDeclaration(declaration, context)
        return [
          """
          private nonisolated enum \(raw: entry.key): SwiftTUIViews.\(raw: entry.keyProtocol) {
            \(entry.member)
          }
          """
        ]
      } catch {
        // recovery-ok: the accessor expansion reports the invalid entry once.
        return []
      }
    }

    static func expansion(
      of node: AttributeSyntax,
      providingAccessorsOf declaration: some DeclSyntaxProtocol,
      in context: some MacroExpansionContext
    ) throws -> [AccessorDeclSyntax] {
      let entry = try EntryDeclaration(declaration, context)
      return [
        "get { self[\(raw: entry.key).self] }",
        "set { self[\(raw: entry.key).self] = newValue }",
      ]
    }
  }

  private struct EntryDeclaration {
    let key: String
    let keyProtocol: String
    let member: DeclSyntax

    init(_ declaration: some DeclSyntaxProtocol, _ context: some MacroExpansionContext) throws {
      let property = try StoredProperty(declaration, macro: "Entry")
      key = "__Key_" + property.name
      switch context.lexicalContext.first?.as(ExtensionDeclSyntax.self)?.extendedType.simpleName {
      case "EnvironmentValues": keyProtocol = "EnvironmentKey"
      case "Transaction": keyProtocol = "TransactionKey"
      case "ContainerValues": keyProtocol = "ContainerValueKey"
      case "FocusedValues":
        guard let value = property.type?.optionalValue,
          property.initialValue == nil
            || property.initialValue?.is(NilLiteralExprSyntax.self) == true
        else {
          throw MacroExpansionErrorMessage(
            "declare a focused @Entry with an optional type and omit its initial value")
        }
        keyProtocol = "FocusedValueKey"
        member = "typealias Value = \(value)"
        return
      default:
        throw MacroExpansionErrorMessage(
          "@Entry belongs in an extension of EnvironmentValues, FocusedValues, Transaction or ContainerValues"
        )
      }

      guard let value = property.initialValue ?? (property.type?.optionalValue != nil ? "nil" : nil)
      else {
        throw MacroExpansionErrorMessage("a nonoptional @Entry needs a default value")
      }
      let annotation = property.binding.typeAnnotation?.trimmed
      member = "static let defaultValue\(annotation) = \(value)"
    }
  }
#endif
