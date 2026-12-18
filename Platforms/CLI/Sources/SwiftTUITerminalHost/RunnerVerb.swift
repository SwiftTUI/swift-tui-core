@_spi(Launch) public enum InstanceSelector: Equatable, Sendable {
  case mostRecent
  case pid(Int32)
  case name(String)
}

/// What the command line asks the runner to do.
///
/// The host that shows the app is not a verb. `RuntimeConfiguration.web` selects
/// the web host, and `RuntimeConfiguration.output` the form of the output.
@_spi(Launch) public enum RunnerVerb: Equatable, Sendable {
  case run(instanceName: String?)
  case listInstances
  case listScenes(selector: InstanceSelector)
  case attach(sceneID: String, selector: InstanceSelector)

}
