// Thread-confined ambient slots for synchronous resolve scopes.
//
// A synchronous call cannot suspend, so it cannot move between threads or
// interleave with another job on its thread. A slot that is set on entry to a
// synchronous scope and restored on exit therefore names an object owned by a
// frame that is still on the current thread's stack, in the same isolation
// domain as every reader below it. That is exactly the scope the resolve
// ambients (current view node, lifetime frame, body-change attribution,
// hot-reload schema capture) need, and it holds for any isolation: two
// sessions resolving concurrently on different threads each see only their
// own binding.
//
// Task locals do not fit: they require `Sendable` values (the engine objects
// are confined, non-`Sendable` classes), and a child task created during an
// evaluation would inherit the binding and could read it concurrently.
#if os(Windows)
  import WinSDK
#elseif canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Android)
  import Android
#elseif canImport(Musl)
  import Musl
#elseif canImport(WASILibc)
  import wasi_pthread
#endif

/// One thread-local slot holding an unretained reference to an object bound
/// by ``withValue(_:_:)``.
///
/// The slot never owns its object: ``withValue(_:_:)`` keeps the object alive
/// for the whole scope, and restores the previous binding before it returns,
/// so ``current`` only ever names an object that a live stack frame on this
/// thread retains.
package struct ThreadScopedReference<Object: AnyObject>: Sendable {
  #if os(Windows)
    private let key: DWORD
  #else
    private let key: pthread_key_t
  #endif

  package init() {
    #if os(Windows)
      let key = TlsAlloc()
      precondition(key != TLS_OUT_OF_INDEXES)
      self.key = key
    #else
      var key = pthread_key_t()
      let result = unsafe pthread_key_create(&key, nil)
      precondition(result == 0)
      self.key = key
    #endif
  }

  /// The object bound by the innermost enclosing ``withValue(_:_:)`` on this
  /// thread, or `nil`.
  package var current: Object? {
    guard let raw = unsafe rawValue else {
      return nil
    }
    return unsafe Unmanaged<Object>.fromOpaque(raw).takeUnretainedValue()
  }

  /// Whether any scope on this thread bound a non-nil object.
  package var isBound: Bool {
    unsafe rawValue != nil
  }

  /// Binds `object` for the duration of `body` on this thread.
  package func withValue<Result>(
    _ object: Object?,
    _ body: () throws -> Result
  ) rethrows -> Result {
    let previous = unsafe rawValue
    let raw = unsafe object.map { unsafe Unmanaged.passUnretained($0).toOpaque() }
    unsafe setRawValue(raw)
    defer { unsafe setRawValue(previous) }
    return try withExtendedLifetime(object) {
      try body()
    }
  }

  /// Makes `object` this thread's binding outside every ``withValue(_:_:)``
  /// scope, for the rest of the thread's life. The slot retains it and never
  /// releases it, so reserve this for process-lifetime objects, such as the
  /// registry of an isolation domain that owns this thread. Call it outside
  /// any scope; an existing binding is left in place.
  package func installThreadDefault(_ object: Object) {
    guard unsafe rawValue == nil else {
      return
    }
    unsafe setRawValue(Unmanaged.passRetained(object).toOpaque())
  }

  private var rawValue: UnsafeMutableRawPointer? {
    #if os(Windows)
      unsafe TlsGetValue(key)
    #else
      unsafe pthread_getspecific(key)
    #endif
  }

  private func setRawValue(_ value: UnsafeMutableRawPointer?) {
    #if os(Windows)
      let result = unsafe TlsSetValue(key, value)
      precondition(result)
    #else
      let result = unsafe pthread_setspecific(key, value)
      precondition(result == 0)
    #endif
  }
}

/// One object per thread, created on the thread's first access and kept for
/// the thread's life: a home for confined state that must outlive any one
/// synchronous scope (a strict per-thread frame stack, a test hook) without a
/// process-wide table. Each thread's object is retained by its slot and never
/// released, so keep these small.
package struct PerThreadInstance<Object: AnyObject>: Sendable {
  private let slot = ThreadScopedReference<Object>()
  private let make: @Sendable () -> Object

  package init(_ make: @escaping @Sendable () -> Object) {
    self.make = make
  }

  /// This thread's object.
  package var instance: Object {
    if let existing = slot.current {
      return existing
    }
    let created = make()
    slot.installThreadDefault(created)
    return created
  }
}

/// The box ``ThreadScopedValue`` binds; owned by the binding scope.
package final class ThreadScopedBox<Value> {
  package var value: Value

  package init(_ value: Value) {
    self.value = value
  }
}

@available(*, unavailable)
extension ThreadScopedBox: Sendable {}

/// A thread-confined ambient value for a synchronous scope: the value-typed
/// counterpart of ``ThreadScopedReference``. A `nil` binding hides any outer
/// binding for the scope.
package struct ThreadScopedValue<Value>: Sendable {
  private let slot = ThreadScopedReference<ThreadScopedBox<Value?>>()

  package init() {}

  /// The innermost value bound on this thread, or `nil`.
  package var current: Value? {
    slot.current?.value ?? nil
  }

  /// Whether an enclosing scope on this thread bound a box (even a `nil` one).
  package var isBound: Bool {
    slot.isBound
  }

  /// Binds `value` for the duration of `body` on this thread.
  package func withValue<Result>(
    _ value: Value?,
    _ body: () throws -> Result
  ) rethrows -> Result {
    try slot.withValue(ThreadScopedBox(value), body)
  }

  /// Replaces the innermost binding's value in place; a no-op when no scope
  /// is bound on this thread.
  package func setCurrent(_ value: Value?) {
    slot.current?.value = value
  }
}
