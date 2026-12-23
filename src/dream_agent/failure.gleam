//// Machine-readable causes of definition and input errors.

import gleam/dynamic/decode.{type DecodeError as TypeError}
import gleam/json.{type DecodeError}

/// A problem in a definition supplied by the caller.
pub type ConfigFault {
  /// An object declares one property more than once.
  DuplicateField(name: String)
  /// Two choices have the same JSON string label.
  DuplicateChoice(label: String)
  /// A field continuation ended in a scalar or array instead of an object.
  InvalidFieldContinuation(name: String)
}

/// A location in the input, independent of the spelling of property names.
pub type PathPart {
  /// An exact JSON object key, including dots and digits.
  Field(String)
  /// A zero-based array position.
  Index(Int)
}

/// A typed reason for rejection at a particular point in a document.
pub type InputFault {
  /// The JSON parser rejected the document. Its diagnostic may include input.
  MalformedJson(DecodeError)
  /// The JSON value did not have the declared type.
  WrongType(List(TypeError))
  /// A required key was absent.
  MissingField
  /// The object contained a key outside the schema.
  UnexpectedField
  /// A string did not identify a declared choice.
  UnknownChoice
  /// A field continuation changed the definition in response to input.
  ChangedDefinition
}

/// A path in root-to-leaf order and the reason decoding failed there.
pub type SchemaFault {
  /// An empty path refers to the entire document.
  SchemaFault(path: List(PathPart), reason: InputFault)
}
