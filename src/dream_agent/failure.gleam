//// Machine-readable causes of configuration errors.

/// A problem in a definition supplied by the caller.
pub type ConfigFault {
  /// An object declares one property more than once.
  DuplicateField(name: String)
  /// Two choices have the same JSON string label.
  DuplicateChoice(label: String)
  /// A field continuation ended in a scalar or array instead of an object.
  InvalidFieldContinuation(name: String)
}
