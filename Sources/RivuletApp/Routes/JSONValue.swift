// Ported from Go's `encoding/json` encoder, which `internal/http/response.JSON` writes through
// (Apache-2.0); adapted for Swift/SQLite. The writer itself moved to RivuletCore as `JSONDocument`,
// because RivuletCore already has a reader tree named `JSONValue`; this name is kept for the client
// API files that build documents with it.

import Foundation
import RivuletCore

/// The document the client APIs write: the writer, under its name here. See ``JSONDocument``.
typealias JSONValue = JSONDocument
