// Ported from Go's `mime/multipart.Reader`, which `Request.ParseMultipartForm` reads through
// (Apache-2.0); adapted for Swift/SQLite.

/// The line cursor `FeverMultipartRead.parts` reads a multipart body with: the rest of the body,
/// the line ending in use (Go's reader switches to a bare `LF` when the first delimiter line ends
/// with one), and how many parts have been read.
struct FeverMultipartReader {
    private var rest: Substring
    private(set) var ending = "\r\n"
    private let marker: String
    private let finalMarker: String
    private var partsRead = 0

    init(body: String, boundary: String) {
        rest = body[...]
        marker = "--" + boundary
        finalMarker = marker + "--"
    }

    /// The next line, terminator included, or nothing at the end of the body.
    mutating func line() -> Substring? {
        guard !rest.isEmpty else { return nil }
        // The newline is read as a scalar, not as a grapheme: `\r\n` is one `Character` in
        // Swift, so the grapheme view cannot find the newline on its own.
        guard let found = rest.range(of: "\n") else {
            // A run that ends without a line ending is what the reader reports as a failure, so
            // the line is returned as it is and nothing is left to read.
            let whole = rest
            rest = Substring("")
            return whole
        }
        let whole = rest[rest.startIndex..<found.upperBound]
        rest = rest[found.upperBound...]
        return whole
    }

    /// `isFinalBoundary`, which is `^--boundary--[ \t]*(\r\n)?$`.
    func isFinalBoundary(_ candidate: Substring) -> Bool {
        guard candidate.hasPrefix(finalMarker) else { return false }
        let tail = FeverMultipartRead.leadingLWS(candidate.dropFirst(finalMarker.count))
        return tail.isEmpty || tail == ending
    }

    /// `isBoundaryDelimiterLine`, which is `^--boundary--[ \t]*` followed by the line ending. On
    /// the first part the reader switches to a bare LF, which is the rule the pins read.
    mutating func isDelimiterLine(_ candidate: Substring) -> Bool {
        guard candidate.hasPrefix(marker) else { return false }
        // `skipLWSPChar` removes leading spaces and tabs only, so the line ending is
        // still read.
        let tail = FeverMultipartRead.leadingLWS(candidate.dropFirst(marker.count))
        if partsRead == 0 && tail == "\n" { ending = "\n" }
        return tail == ending
    }

    /// `skipPreamble`: scans to the first delimiter line; false when there is none.
    mutating func skipPreamble() -> Bool {
        while let read = line() {
            if isDelimiterLine(read) { partsRead += 1; return true }
        }
        return false
    }

    /// The part headers up to the empty line that ends them: the first Content-Disposition and the
    /// first Content-Transfer-Encoding. Nothing when a header line has no colon. `Header.Get` takes
    /// the first value with a name, so this name keeps the first line it reads.
    mutating func readHeaders() -> (disposition: String, encoding: String)? {
        var disposition = ""
        var encoding = ""
        while let read = line() {
            if read == ending { break }
            // `readMIMEHeader` reports a ProtocolError for a line with no colon, and
            // `ReadForm` returns it, so the whole body read fails rather than this line
            // being skipped.
            // `readContinuedLineSlice` reads the header line without its terminator and `trim`
            // takes the spaces and tabs from both ends of it, and `readMIMEHeader` then takes the
            // leading ones from the value.
            let headerLine = FeverMultipartRead.trimmedLWS(
                read.hasSuffix(ending) ? read.dropLast(ending.count) : read)
            guard let colon = headerLine.firstIndex(of: ":") else { return nil }
            let header = String(headerLine[headerLine.startIndex..<colon]).lowercased()
            let value = String(FeverMultipartRead.leadingLWS(headerLine[headerLine.index(after: colon)...]))
            if header == "content-disposition" {
                if disposition.isEmpty { disposition = value }
            } else if header == "content-transfer-encoding" && encoding.isEmpty {
                encoding = value
            }
        }
        return (disposition, encoding)
    }

    /// The part content up to the next delimiter line, and whether that delimiter was the final
    /// one. Nothing when the body ends before a delimiter or the content does not end with a line
    /// ending.
    mutating func readContent() -> (data: String, final: Bool)? {
        var data = ""
        var closed = false
        var final = false
        // Go's scan returns the bytes before the match, so the line ending that comes before it is
        // not part of the value, and a body that runs into the delimiter without one is the failure
        // this read reports.
        while let read = line() {
            if isFinalBoundary(read) { final = true; closed = true; break }
            if isDelimiterLine(read) { closed = true; break }
            data += String(read)
        }
        guard closed, data.isEmpty || data.hasSuffix(ending) else { return nil }
        partsRead += 1
        return (data, final)
    }
}
