// SPDX-FileCopyrightText: Copyright The Miniflux Authors. All rights reserved.
// SPDX-License-Identifier: Apache-2.0
// Ported from Miniflux internal/reader/readingtime (`readingtime.go`) (Apache-2.0); adapted for
// Swift/SQLite.

import Foundation

/// `EstimateReadingTime`: the minutes an article takes to read, rounded up.
///
/// The tags are stripped first. A text whose first hundred letters are at least half CJK — Han,
/// Hangul, Hiragana, Katakana, Yi or Bopomofo — is counted in characters at the CJK speed; any other
/// text is counted in the words `strings.Fields` splits at the default speed.
public enum ReadingTime {
    /// The reference's default reading speed for an account (`default_reading_speed`).
    public static let defaultSpeed = 265

    /// The reference's CJK reading speed for an account (`cjk_reading_speed`).
    public static let cjkSpeed = 500

    /// The estimate for `content` at the two speeds, in whole minutes rounded up.
    public static func estimate(content: String, defaultSpeed: Int = ReadingTime.defaultSpeed,
        cjkSpeed: Int = ReadingTime.cjkSpeed) -> Int {
        let text = StripTags.strip(content)
        if isCJK(text, limit: 100) {
            return (text.unicodeScalars.count + cjkSpeed - 1) / cjkSpeed
        }
        return (UnicodeSpace.fields(text).count + defaultSpeed - 1) / defaultSpeed
    }

    /// `isCJK`: only letters count, the count stops at the limit, and the text is CJK when more than
    /// half of the letters read are in the six scripts.
    static func isCJK(_ text: String, limit: Int) -> Bool {
        var letters = 0
        var cjk = 0
        for scalar in text.unicodeScalars {
            guard isLetter(scalar) else { continue }
            letters += 1
            if letters == limit { break }
            if isCJKLetter(scalar) { cjk += 1 }
        }
        return cjk > letters / 2
    }

    /// `unicode.Letter`: the five letter categories.
    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: true
        default: false
        }
    }

    /// The letters of `unicode.Han`, `Hangul`, `Hiragana`, `Katakana`, `Yi` and `Bopomofo`, merged
    /// into ranges from Go's Unicode 17 tables; only letters are listed, because only letters are read.
    private static let cjkLetterRanges: [ClosedRange<UInt32>] = [
        0x1100...0x11FF, 0x3005...0x3005, 0x303B...0x303B, 0x3041...0x3096, 0x309D...0x309F,
        0x30A1...0x30FA, 0x30FD...0x30FF, 0x3105...0x312F, 0x3131...0x318E, 0x31A0...0x31BF,
        0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0xA48C, 0xA960...0xA97C, 0xAC00...0xD7A3,
        0xD7B0...0xD7C6, 0xD7CB...0xD7FB, 0xF900...0xFA6D, 0xFA70...0xFAD9, 0xFF66...0xFF6F,
        0xFF71...0xFF9D, 0xFFA0...0xFFBE, 0xFFC2...0xFFC7, 0xFFCA...0xFFCF, 0xFFD2...0xFFD7,
        0xFFDA...0xFFDC, 0x16FE3...0x16FE3, 0x16FF2...0x16FF3, 0x1AFF0...0x1AFF3,
        0x1AFF5...0x1AFFB, 0x1AFFD...0x1AFFE, 0x1B000...0x1B122, 0x1B132...0x1B132,
        0x1B150...0x1B152, 0x1B155...0x1B155, 0x1B164...0x1B167, 0x20000...0x2A6DF,
        0x2A700...0x2B81D, 0x2B820...0x2CEAD, 0x2CEB0...0x2EBE0, 0x2EBF0...0x2EE5D,
        0x2F800...0x2FA1D, 0x30000...0x3134A, 0x31350...0x33479,
    ]

    private static func isCJKLetter(_ scalar: Unicode.Scalar) -> Bool {
        cjkLetterRanges.contains { $0.contains(scalar.value) }
    }
}
