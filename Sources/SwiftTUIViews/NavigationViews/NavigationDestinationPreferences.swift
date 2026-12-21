import SwiftTUICore

// Navigation-destination preference plumbing.
//
// `.navigationDestination(...)` modifiers do not push views directly. They
// publish a `NavigationDestinationDeclaration` (or, on dismissal, a
// `NavigationDestinationPopEntry`) through a `PreferenceKey` so an enclosing
// `NavigationStack` can collect every declaration in its subtree and resolve
// the active destination chain. These are the value and key types carrying
// that information up the view tree.
//
// Split out of `NavigationStack.swift` so that file stays focused on the
// `NavigationStack` view, the destination modifiers, and the chain-resolution
// machinery. `navigationDestinationPopAction` stays behind: it depends on the
// file-scoped `private` `scopeDepth` helper.

@MainActor
package struct NavigationDestinationDeclaration: Sendable {
  package var sourceIdentity: Identity
  package var declarationIdentity: Identity
  package var instance: NavigationDestinationInstance?

  package init(
    sourceIdentity: Identity,
    declarationIdentity: Identity,
    instance: NavigationDestinationInstance?
  ) {
    self.sourceIdentity = sourceIdentity
    self.declarationIdentity = declarationIdentity
    self.instance = instance
  }
}

package struct NavigationDestinationDeclarationPreferenceValue: Sendable,
  CustomStringConvertible,
  CustomDebugStringConvertible
{
  package var declarations: [NavigationDestinationDeclaration] = []

  package var description: String {
    debugDescription
  }

  package var debugDescription: String {
    let sourcePaths = declarations.map(\.sourceIdentity.path)
    return "NavigationDestinationDeclarationPreferenceValue(\(sourcePaths))"
  }
}

package enum NavigationDestinationDeclarationPreferenceKey: PreferenceKey {
  package static let defaultValue = NavigationDestinationDeclarationPreferenceValue()

  package static func reduce(
    value: inout NavigationDestinationDeclarationPreferenceValue,
    nextValue: () -> NavigationDestinationDeclarationPreferenceValue
  ) {
    value.declarations.append(contentsOf: nextValue().declarations)
  }
}

@MainActor
package struct NavigationValueDestinationDeclaration: Sendable {
  package var sourceIdentity: Identity
  package var declarationIdentity: Identity
  package var valueTypeID: ObjectIdentifier
  package var valueTypeName: String
  package var makePayload:
    @MainActor @Sendable (AnyHashableSendable) -> NavigationDestinationPayload?

  package init(
    sourceIdentity: Identity,
    declarationIdentity: Identity,
    valueTypeID: ObjectIdentifier,
    valueTypeName: String,
    makePayload:
      @escaping @MainActor @Sendable (AnyHashableSendable) ->
      NavigationDestinationPayload?
  ) {
    self.sourceIdentity = sourceIdentity
    self.declarationIdentity = declarationIdentity
    self.valueTypeID = valueTypeID
    self.valueTypeName = valueTypeName
    self.makePayload = makePayload
  }
}

package struct NavigationValueDestinationPreferenceValue: Sendable,
  CustomStringConvertible,
  CustomDebugStringConvertible
{
  package var declarations: [NavigationValueDestinationDeclaration] = []

  package var description: String {
    debugDescription
  }

  package var debugDescription: String {
    let types = declarations.map(\.valueTypeName)
    return "NavigationValueDestinationPreferenceValue(\(types))"
  }
}

package enum NavigationValueDestinationPreferenceKey: PreferenceKey {
  package static let defaultValue = NavigationValueDestinationPreferenceValue()

  package static func reduce(
    value: inout NavigationValueDestinationPreferenceValue,
    nextValue: () -> NavigationValueDestinationPreferenceValue
  ) {
    value.declarations.append(contentsOf: nextValue().declarations)
  }
}

@MainActor
package struct NavigationDestinationInstance: Sendable {
  package var identity: Identity
  package var payload: NavigationDestinationPayload
  package var bindingID: AnyID?
  package var isActive: @MainActor @Sendable () -> Bool
  package var dismiss: @MainActor @Sendable () -> Void

  package init(
    identity: Identity,
    payload: NavigationDestinationPayload,
    bindingID: AnyID? = nil,
    isActive: @escaping @MainActor @Sendable () -> Bool = { true },
    dismiss: @escaping @MainActor @Sendable () -> Void
  ) {
    self.identity = identity
    self.payload = payload
    self.bindingID = bindingID
    self.isActive = isActive
    self.dismiss = dismiss
  }
}

@MainActor
package struct NavigationDestinationPopEntry: Sendable {
  package var scopeIdentity: Identity
  package var dismiss: @MainActor @Sendable () -> Void

  package init(
    scopeIdentity: Identity,
    dismiss: @escaping @MainActor @Sendable () -> Void
  ) {
    self.scopeIdentity = scopeIdentity
    self.dismiss = dismiss
  }
}

/// Reset a binding only after the frame that selected the winner commits.
/// A discarded draft must not dismiss a live (or replacement) destination.
@MainActor
package struct NavigationBindingReset: Sendable {
  private let isActive: @MainActor @Sendable () -> Bool
  private let reset: @MainActor @Sendable () -> Void

  init(_ instance: NavigationDestinationInstance) {
    isActive = instance.isActive
    reset = instance.dismiss
  }

  package func apply() {
    if isActive() { reset() }
  }
}

package struct NavigationDestinationPopPreferenceValue: Sendable,
  CustomStringConvertible,
  CustomDebugStringConvertible
{
  package var entries: [NavigationDestinationPopEntry]

  package var resets: [NavigationBindingReset]

  package init(
    entries: [NavigationDestinationPopEntry] = [], resets: [NavigationBindingReset] = []
  ) {
    self.entries = entries
    self.resets = resets
  }

  package var description: String {
    debugDescription
  }

  package var debugDescription: String {
    let paths = entries.map(\.scopeIdentity.path)
    return "NavigationDestinationPopPreferenceValue(\(paths))"
  }
}

package enum NavigationDestinationPopPreferenceKey: PreferenceKey {
  package static let defaultValue = NavigationDestinationPopPreferenceValue()

  package static func reduce(
    value: inout NavigationDestinationPopPreferenceValue,
    nextValue: () -> NavigationDestinationPopPreferenceValue
  ) {
    let next = nextValue()
    value.entries.append(contentsOf: next.entries)
    value.resets.append(contentsOf: next.resets)
  }
}
