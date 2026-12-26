//// Values exchanged with an authorized file-memory transaction.
//// Paths are exact virtual keys. Never resolve them against the host.

import gleam/time/timestamp.{type Timestamp}

/// The harness chooses expiry for each write.
pub type Expiry {
  /// No automatic expiry.
  NoExpiry
  /// Invisible at and after this instant.
  ExpiresAt(Timestamp)
}

/// A file in one authorized namespace.
pub type File {
  /// Preserve text and expiry when moving a file.
  File(path: String, text: String, expiry: Expiry)
}

/// Presentation within an already authorized directory.
pub type Listing {
  /// Two levels excluding dot entries and node_modules.
  AnthropicListing
  /// Include a relative entry when this predicate accepts it.
  CustomListing(include: fn(Entry) -> Bool)
}

/// A path relative to the requested directory.
pub type Entry {
  /// Implicit directory containing visible files.
  DirectoryEntry(relative: String)
  /// One visible file.
  FileEntry(relative: String)
}

/// One-based inclusive file ranges decoded from the wire.
pub type Selection {
  /// No range supplied.
  WholeFile
  /// Start and end lines included.
  Lines(first: Int, last: Int)
  /// Start here and continue to the end.
  FromLine(first: Int)
}

/// Check the actor and lock the affected names before reading rows.
pub type Operation {
  /// Authorize a file or its permitted descendants.
  View(path: String, selection: Selection)
  /// Require an available name.
  Create(path: String)
  /// Require permission to read and edit.
  Replace(path: String)
  /// Require permission to read and insert.
  Insert(path: String)
  /// Authorize removal of this file.
  Delete(path: String)
  /// Check both names in the same namespace.
  Rename(path: String, destination: String)
}

/// A consistent, authorized projection supplied by the harness.
pub type Snapshot {
  /// Supply the current time and the expiry to use for a write.
  Snapshot(files: List(File), now: Timestamp, write_expiry: Expiry)
}

/// Apply only the specified delta in the same transaction.
pub type Change {
  /// Read result. Leave all rows untouched.
  Observed(text: String)
  /// Save the checked value with its current audience and source.
  Saved(file: File)
  /// Remove only these current files under the requested key.
  Deleted(path: String, keys: List(String))
  /// Move these exact pairs atomically, retaining sources and expiry.
  Moved(path: String, destination: String, pairs: List(#(String, String)))
}
