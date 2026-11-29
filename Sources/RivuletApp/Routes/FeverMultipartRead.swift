// Ported from Go's `mime.ParseMediaType` and `mime/multipart.Reader`, which
// `Request.ParseMultipartForm` reads through (Apache-2.0); adapted for Swift/SQLite.

import Foundation
import RivuletCore

/// The multipart half of the form read.
///
/// Go builds its own map from the body and puts it into `r.Form` only when the whole read is clean,
/// so a part that cannot be read takes the parts read before it with it: this read answers nothing
/// rather than the parts it managed to read. Only value parts land in `r.Form`; a part whose
/// filename parameter is not empty goes to `form.File`, and a part whose disposition is not
/// `form-data`, or that has no name, is skipped. The value is the part body as the bytes are
/// written, except for a part that declares `Content-Transfer-Encoding: quoted-printable`, which
/// `QuotedPrintable` decodes as the reference's reader does.
enum FeverMultipartRead {
    /// A value part as `r.Form` holds it.
    struct Value {
        let name: String
        let value: String
    }

    /// The media type and its parameters. `parameters` is nothing for the parameters this read
    /// reports an error for — a pair with no `=`, or one whose value is empty as written — and the
    /// type is still answered with that error, which is why `parsePostForm` reads its body for a
    /// content type whose parameters are malformed while the multipart half does not read the body.
    /// The disposition half swallows the error and keeps the type without the parameters, which is
    /// what leaves a part with a malformed disposition with no name. Only an empty media type is
    /// nothing at all, and `FormValue` discards both errors.
    struct Media {
        let type: String
        let parameters: [String: String]?
    }

    /// `mime.ParseMediaType`: the type is the token before the first `;` with its leading spaces
    /// and tabs taken off, and it is lowercased before it is compared. The parameters are the pairs
    /// after that `;`, with the names lowercased and the quotes taken off a quoted value. What the
    /// pins cannot show: a `;` inside a quoted value, which the reference reads as part of the
    /// value, and a lone quote, which is the value that drops the parameters.
    static func mediaType(_ value: String) -> Media? {
        let parts = value.split(separator: ";", omittingEmptySubsequences: false)
        let head = leadingLWS(parts.first ?? "")
        guard !head.isEmpty else { return nil }

        var parameters: [String: String]? = [:]
        for raw in parts.dropFirst() {
            // An empty parameter is nothing to read, which is what a trailing semicolon gives and
            // which `consumeMediaParam` does not report as an error. A pair with no `=`, or a value
            // that is empty as written, is `ErrInvalidMediaParameter`.
            let parameter = leadingLWS(raw)
            if parameter.isEmpty { continue }
            guard let equals = parameter.firstIndex(of: "=") else { return Media(
                type: String(head).lowercased(), parameters: nil) }
            let text = String(parameter[parameter.index(after: equals)...])
            let quoted = text.hasPrefix("\"") && text.hasSuffix("\"") && text.count >= 2
            let parameterValue = quoted ? String(text.dropFirst().dropLast()) : text
            guard quoted || !parameterValue.isEmpty else { return Media(
                type: String(head).lowercased(), parameters: nil) }
            parameters?[String(parameter[..<equals]).lowercased()] = parameterValue
        }
        return Media(type: String(head).lowercased(), parameters: parameters)
    }

    /// The value parts, in the order the body carries them, or nothing for a body this read cannot
    /// finish. The bytes are the part content as it is written: the escaping rule of the urlencoded
    /// half does not reach here, and a line ending can be a bare `LF` — which Go's reader
    /// switches to when the first delimiter line ends with one.
    static func parts(contentType: String, body: String) -> [Value]? {
        guard let media = mediaType(contentType), media.type == "multipart/form-data",
            let boundary = media.parameters?["boundary"] else { return nil }

        var reader = FeverMultipartReader(body: body, boundary: boundary)
        // `skipPreamble`: the reader scans until the first delimiter line.
        guard reader.skipPreamble() else { return nil }

        var values: [Value] = []
        while true {
            guard let headers = reader.readHeaders(),
                let content = reader.readContent() else { return nil }
            switch value(disposition: headers.disposition, encoding: headers.encoding,
                         data: content.data, ending: reader.ending) {
            case .skip, .file:
                break
            case .failure:
                return nil
            case .value(let read):
                values.append(read)
            }
            // The loop ends at the final boundary whether or not the part is kept, which is what
            // `nextPart` answers as EOF.
            if content.final { break }
        }
        return values
    }

    /// What one part contributes to `r.Form`.
    private enum PartValue {
        case skip
        case failure
        case value(Value)
        case file
    }

    /// One part as `ReadForm` sees it. `FormName` and `FileName`, both read from the same
    /// disposition: only `form-data` gives a name, and a part with no name is skipped with
    /// `continue`. `FileName` answers the empty string for a filename parameter that is empty, so
    /// only a non-empty one makes this a file part. A part with no name is skipped before the copy,
    /// so it is never decoded; a named part is copied whatever kind it is, so the error its decoder
    /// reports ends the read even for a file part, whose bytes this read never keeps.
    private static func value(disposition: String, encoding: String, data: String, ending: String)
        -> PartValue {
        let parsed = mediaType(disposition)
        let parameters = parsed?.parameters ?? [:]
        let name = parsed?.type == "form-data" ? (parameters["name"] ?? "") : ""
        if name.isEmpty { return .skip }
        // A body that begins with the delimiter itself is the empty value, which is Go's `total
        // == 0` branch of the scan rather than a failure.
        var value = data.isEmpty ? "" : String(data.dropLast(ending.count))
        // `newPart` puts the quoted-printable decoder in front of a part that declares the
        // encoding, and `ReadForm` copies through it. `Header.Del` takes the name away after the
        // comparison, which nothing here reads again.
        if encoding.lowercased() == "quoted-printable" {
            guard let decoded = QuotedPrintable.decode(value) else { return .failure }
            value = decoded
        }
        // Only value parts land in the form.
        if (parameters["filename"] ?? "").isEmpty { return .value(Value(name: name, value: value)) }
        return .file
    }

    /// `skipLWSPChar`: leading spaces and tabs, which is not the whole whitespace set — the line
    /// ending has to survive, because the delimiter rule reads it.
    static func leadingLWS(_ value: Substring) -> Substring {
        value.drop { $0 == " " || $0 == "\t" }
    }

    /// `trim`: spaces and tabs from both ends, which is what `readContinuedLineSlice` reads a header
    /// line as before `readMIMEHeader` takes the leading ones from the value.
    static func trimmedLWS(_ value: Substring) -> Substring {
        var trimmed = leadingLWS(value)
        while let last = trimmed.last, last == " " || last == "\t" { trimmed = trimmed.dropLast() }
        return trimmed
    }
}
