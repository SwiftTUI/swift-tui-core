import SwiftTUICore

enum PaletteSheetBoundary {}

/// Rebuilds the presentation payload on the frame's graph if realization or
/// selective evaluation changed the source after the trigger was resolved.
struct LatePaletteHost: Sendable, Equatable {
  let source: Identity
  let contributions: PaletteContributions
  let refresh: @MainActor @Sendable ([ActivePaletteCommand]) -> ResolvedNode

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.source == rhs.source && lhs.contributions == rhs.contributions
  }
}

/// The declaration supplies command data and source styling; this primitive
/// owns pointer handlers beneath its own lifetime and resolves one typed body.
struct PaletteStyleHost: PrimitiveView, IterativeResolvableView {
  let style: AnyPaletteStyle
  let title: String
  var commands: [ActivePaletteCommand]
  var sourceIdentity: Identity? = nil
  let terminalSize: CellSize
  let prominence: ControlProminence
  let styleEnvironment: StyleEnvironmentSnapshot
  let isPresented: @MainActor @Sendable () -> Bool
  let dismiss: @MainActor @Sendable () -> Void

  func makeResolveWork(in context: ResolveContext) -> ResolveWork<[ResolvedNode]> {
    let owner = ViewNodeContext.current?.stateOwnerHandle
    let isPresented = self.isPresented
    let dismiss = self.dismiss
    let dismissLive: @MainActor @Sendable () -> Void = {
      guard owner == nil || owner.flatMap(LiveViewGraphRegistry.node(for:)) != nil,
        isPresented()
      else { return }
      dismiss()
    }
    let intake = HandlerDescriptorIntake(context: context)
    let commandRoot = context.identity.child(.named("PaletteCommand"))
    let values = commands.map { command in
      let routeIdentity = commandRoot.appending(command.identity)
      let activate: @MainActor @Sendable () -> Void = {
        guard command.isEnabled,
          owner == nil || owner.flatMap(LiveViewGraphRegistry.node(for:)) != nil,
          isPresented()
        else { return }
        command.action()
        dismiss()
      }
      if command.isEnabled {
        intake.registerPointerHandler(route: runtimePrimaryRoute(for: routeIdentity)) { event in
          switch event.kind {
          case .down(.primary):
            activate()
            return .claimed
          case .up(.primary): return .claimed
          default: return .ignored
          }
        }
      }
      return PaletteStyleConfiguration.Command(
        contribution: command, routeIdentity: routeIdentity, activation: activate)
    }
    var configuration = PaletteStyleConfiguration(
      title: title, commands: values, terminalSize: terminalSize,
      controlProminence: prominence, styleEnvironment: styleEnvironment)
    configuration.bindDismissal(dismissLive)
    return style.resolveBody(
      configuration: configuration, in: context.child(component: .named("PaletteBody"))
    ).map { body in
      var node = ResolvedNode(
        identity: context.identity, kind: .view(.paletteStyleHost), children: [body],
        environmentSnapshot: context.environment, transactionSnapshot: context.transaction)
      if let sourceIdentity {
        let host = ViewNodeContext.current
        let descriptor = LatePaletteHost(
          source: sourceIdentity, contributions: PaletteContributions(commands: commands)
        ) { [weak host] updated in
          let resolve = {
            var refreshed = self
            refreshed.commands = updated
            var fresh = context.applyingCurrentFrameResolveInputs()
            fresh.withinChurnedSubtree = true
            return refreshed.resolveWork(in: fresh).run()
          }
          guard let graph = context.viewGraph else { return resolve() }
          return graph.withCapturedResolveLifetimeScope(hostedBy: host, resolve)
        }
        node.layoutMetadata = node.layoutMetadata.settingLayoutValue(
          descriptor, for: ObjectIdentifier(LatePaletteHost.self),
          debugName: "palette-host", debugValue: title)
      }
      return [node]
    }
  }
}
