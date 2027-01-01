#if Macros
  /// Declares a writable value in an extension of `EnvironmentValues`,
  /// `FocusedValues`, `Transaction` or `ContainerValues`.
  ///
  /// The macro creates a private, distinct key for each property. Its accessors
  /// use the container's typed subscript, just like a handwritten key.
  /// Focused values have an optional type and start absent. Other values use
  /// the initializer as the key's default, or `nil` for an uninitialized optional.
  ///
  /// ```swift
  /// extension EnvironmentValues {
  ///   @Entry var indent: Int = 0
  /// }
  /// ```
  @attached(accessor)
  @attached(peer, names: prefixed(__Key_))
  public macro Entry() = #externalMacro(module: "SwiftTUIMacros", type: "EntryMacro")
#endif
