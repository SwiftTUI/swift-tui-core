import SwiftTUICore

enum PaletteSheetBoundary {}

/// Rebuilds the presentation payload on the frame's graph if realization or
/// selective evaluation changed the source after the trigger was resolved.
struct LatePaletteHost: Sendable, Equatable {
  let source: Identity
  let contributions: PaletteContributions
  let refresh: ConfinedValue<([ActivePaletteCommand]) -> ResolvedNode>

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
  let isPresented: () -> Bool
  let dismiss: () -> Void

  func makeResolveWork(in context: ResolveContext) -> ResolveWork<[ResolvedNode]> {
    let owner = ViewNodeContext.current?.stateOwnerHandle
    // The palette's own session registry: an action that outlives the host's
    // owner must not run.
    let liveGraphs = context.viewGraph?.liveGraphs
    let ownerIsLive = { owner == nil || owner.flatMap { liveGraphs?.node(for: $0) } != nil }
    let isPresented = self.isPresented
    let dismiss = self.dismiss
    let dismissLive: () -> Void = {
      guard ownerIsLive(),
        isPresented()
      else { return }
      dismiss()
    }
    let intake = HandlerDescriptorIntake(context: context)
    let commandRoot = context.identity.child(.named("PaletteCommand"))
    let values = commands.map { command in
      let routeIdentity = commandRoot.appending(command.identity)
      let commandAction = command.action.plainAction(preferring: context.confinedValueTable)
      let activate: () -> Void = {
        guard command.isEnabled, ownerIsLive(), isPresented() else { return }
        commandAction?()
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
        contribution: command,
        routeIdentity: routeIdentity,
        activation: { activate() }
      )
    }
    var configuration = PaletteStyleConfiguration(
      title: title,
      commands: values,
      terminalSize: terminalSize,
      controlProminence: prominence,
      styleEnvironment: styleEnvironment
    )
    configuration.bindDismissal { dismissLive() }
    return style.resolveBody(
      configuration: configuration, in: context.child(component: .named("PaletteBody"))
    ).map { body in
      var node = ResolvedNode(
        identity: context.identity, kind: .view(.paletteStyleHost), children: [body],
        environmentSnapshot: context.environment, transactionSnapshot: context.transaction)
      if let sourceIdentity {
        let host = ViewNodeContext.current
        let descriptor = LatePaletteHost(
          source: sourceIdentity,
          contributions: PaletteContributions(commands: commands),
          refresh: ConfinedValue { [weak host] updated in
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
        )
        node.layoutMetadata = node.layoutMetadata.settingLayoutValue(
          descriptor, for: ObjectIdentifier(LatePaletteHost.self),
          debugName: "palette-host", debugValue: title)
      }
      return [node]
    }
  }
}
