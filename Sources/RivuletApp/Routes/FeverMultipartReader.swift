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
    /// first Content-Transfer-Encoding. Nothing when `readMIMEHeader` reports a ProtocolError for a
    /// line. `Header.Get` takes the first value with a name, so this name keeps the first line it reads.
    /// The block is read without its line terminator whatever that terminator is, as `readLineSlice`
    /// reads it, so it does not follow the reader's `ending`; the part content and the delimiter lines
    /// do. The block ends at the line that is empty once that terminator is dropped.
    mutating func readHeaders() -> (disposition: String, encoding: String)? {
        var disposition = ""
        var encoding = ""
        var firstLine = true
        while let read = line() {
            // `readLineSlice` drops the terminator before `readMIMEHeader` looks at the line, whether
            // the line ended with `CRLF` or a bare `LF`, and the empty line left by that drop ends the
            // block.
            let bareLine = Self.withoutTerminator(read)
            if bareLine.isEmpty { break }
            // `readMIMEHeader` checks the first line of the block for a leading space or tab before it
            // reads it; a later line beginning with one is a continuation, which this read does not
            // fold into the line before it.
            if firstLine && (bareLine.hasPrefix(" ") || bareLine.hasPrefix("\t")) { return nil }
            firstLine = false
            // `readMIMEHeader` reports a ProtocolError for a line with no colon, and
            // `ReadForm` returns it, so the whole body read fails rather than this line
            // being skipped.
            // `readContinuedLineSlice` reads the header line without its terminator and `trim`
            // takes the spaces and tabs from both ends of it, and `readMIMEHeader` then takes the
            // leading ones from the value.
            let headerLine = FeverMultipartRead.trimmedLWS(bareLine)
            guard let colon = headerLine.firstIndex(of: ":") else { return nil }
            let key = headerLine[headerLine.startIndex..<colon]
            let rawValue = headerLine[headerLine.index(after: colon)...]
            guard Self.isValidKey(key), Self.isValidValue(rawValue) else { return nil }
            let header = String(key).lowercased()
            let value = String(FeverMultipartRead.leadingLWS(rawValue))
            if header == "content-disposition" {
                if disposition.isEmpty { disposition = value }
            } else if header == "content-transfer-encoding" && encoding.isEmpty {
                encoding = value
            }
        }
        return (disposition, encoding)
    }

    /// `readLineSlice`: the line as textproto reads it, with the terminator taken off whether the line
    /// ended with `CRLF` or a bare `LF`. `CRLF` is one `Character` in Swift, so both forms are named
    /// here, and a run that ends without a terminator is the line as it is.
    private static func withoutTerminator(_ read: Substring) -> Substring {
        if read.last == "\r\n" || read.last == "\n" { return read.dropLast() }
        return read
    }

    /// `validHeaderFieldByte`: the RFC 7230 token bytes — the digits, the letters and the fifteen
    /// others the mask in Go names.
    private static let tokenKeyBytes: Set<UInt8> = Set(
        "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ!#$%&'*+-.^_`|~".utf8)

    /// `canonicalMIMEHeaderKey` for the key it answers ok for: an empty key is not ok, and a byte
    /// outside `tokenKeyBytes` is the failure, except a space — go.dev/issue/34540 accepts a key with
    /// a space before the colon while it leaves it uncanonicalized, so this read compares it as it is
    /// and it does not match the name.
    private static func isValidKey(_ key: Substring) -> Bool {
        !key.isEmpty && key.utf8.allSatisfy { Self.tokenKeyBytes.contains($0) || $0 == 0x20 }
    }

    /// `validHeaderValueByte`: 0x20–0x7E, the tab and every byte from 0x80 (`obs-text`), read on the
    /// UTF-8 bytes rather than the characters, so the control bytes and `0x7F` are the failure.
    private static func isValidValue(_ value: Substring) -> Bool {
        value.utf8.allSatisfy { $0 == 0x09 || ($0 >= 0x20 && $0 <= 0x7E) || $0 >= 0x80 }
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
