// Ported from Miniflux internal/http/response/builder.go (`formatContentDisposition`) and Go's
// standard library `mime` (`FormatMediaType`) (Apache-2.0 / BSD-3-Clause); adapted for Swift/SQLite.

/// The `Content-Disposition` value the reference's `WithInline` writes: the type, then the file
/// name as `mime.FormatMediaType` writes one parameter — bare when it is a token, quoted with `"`
/// and `\` escaped when it is printable ASCII, and as an RFC 2231 `filename*=utf-8''` value with
/// every byte outside the attribute characters percent-encoded when it holds anything else.
enum ContentDisposition {
    /// `formatContentDisposition`: the type alone for an empty name.
    static func value(type: String, filename: String) -> String {
        if filename.isEmpty { return type }

        var out = type + "; filename"
        let bytes = Array(filename.utf8)
        if needsEncoding(bytes) {
            out += "*=utf-8''"
            for byte in bytes {
                if byte <= 0x20 || byte >= 0x7F || byte == UInt8(ascii: "*") || byte == UInt8(ascii: "'")
                    || byte == UInt8(ascii: "%") || isTSpecial(byte) {
                    out += "%" + String(byte, radix: 16, uppercase: true).leftPadded(to: 2)
                } else {
                    out += String(UnicodeScalar(byte))
                }
            }
            return out
        }

        out += "="
        if isToken(bytes) { return out + filename }

        out += "\""
        for character in filename {
            if character == "\"" || character == "\\" { out += "\\" }
            out.append(character)
        }
        return out + "\""
    }

    /// `needsEncoding`: a byte below space other than a tab, or above `~`.
    private static func needsEncoding(_ bytes: [UInt8]) -> Bool {
        bytes.contains { ($0 < 0x20 || $0 > 0x7E) && $0 != 0x09 }
    }

    /// `isToken`: not empty, and every byte a printable ASCII character outside the specials.
    private static func isToken(_ bytes: [UInt8]) -> Bool {
        !bytes.isEmpty && bytes.allSatisfy { $0 > 0x20 && $0 < 0x7F && !isTSpecial($0) }
    }

    /// `isTSpecial`: the RFC 1521 and RFC 2045 specials.
    private static func isTSpecial(_ byte: UInt8) -> Bool {
        "()<>@,;:\\\"/[]?=".utf8.contains(byte)
    }
}

private extension String {
    func leftPadded(to width: Int) -> String {
        count >= width ? self : String(repeating: "0", count: width - count) + self
    }
}
