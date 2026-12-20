// SPDX-FileCopyrightText: Copyright The Miniflux Authors. All rights reserved.
// SPDX-License-Identifier: Apache-2.0
// Ported from Miniflux internal/reader/sanitizer, which reads through golang.org/x/net/html
// (`escape.go`) (Apache-2.0 / BSD-3-Clause); adapted for Swift/SQLite.

import Foundation

/// Escape the same six ASCII scalars as the reference renderer. Iterating
/// scalars preserves a CR before a newline and escapes characters even when
/// followed by a combining mark.
enum HTMLEscape {
    private static let replacements: [Unicode.Scalar: String] = [
        "&": "&amp;",
        "<": "&lt;",
        ">": "&gt;",
        "\"": "&#34;",
        "'": "&#39;",
        "\r": "&#13;",
    ]

    static func escapeString(_ value: String) -> String {
        guard value.unicodeScalars.contains(where: { replacements[$0] != nil }) else { return value }

        var out = ""
        for scalar in value.unicodeScalars {
            if let replacement = replacements[scalar] {
                out += replacement
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}
