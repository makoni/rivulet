// Ported from golang.org/x/net/html (`parse.go`) (BSD-3-Clause), the tree builder goquery builds its
// documents with in Miniflux internal/reader/readability (Apache-2.0); adapted for Swift/SQLite.

import Foundation

/// Counts open HTML elements before SwiftSoup can expand a long list of
/// active formatting elements. For example, each new paragraph may reopen
/// formatting left over from all previous paragraphs.
///
/// This is a preflight check, not a second DOM. It tracks the stack, active
/// formatting entries, scope markers and the three-identical-entries rule.
/// It approximates malformed tables, templates, foreign content and adoption
/// agency reparenting. ScraperDocument also checks the tree SwiftSoup builds.
enum ScraperFormattingGuard {
    /// Reads the page as the reference reads it and answers with its error for a document whose stack of open
    /// elements passes the limit.
    ///
    /// - Parameters:
    ///   - html: The page with normalized line endings.
    ///   - onStartTag: Observes source attributes before SwiftSoup can reorder them.
    /// - Throws: ``ScraperDocument/TooDeep`` when the count passes ``ScraperDocument/maxOpenElements``.
    static func check(_ html: String, onStartTag: (HTMLToken) -> Void = { _ in }) throws {
        let reader = Reader()
        var mode = Reader.Mode.beforeHTML
        let tokenizer = HTMLTokenizer(html)
        while let token = tokenizer.next() {
            if token.kind == .startTag || token.kind == .selfClosingStartTag {
                onStartTag(token)
            }
            mode = try reader.read(token, mode: mode)
        }
    }

    /// The state the count is read on: the list, the stack, and the mode the next token is read with.
    final class Reader {
        /// One member of the list: an entry, or the marker `scopeMarker` the list holds between families.
        enum ListMember {
            case entry(Entry)
            case marker
        }

        /// An entry of the list: its name, its attributes in the order `attrCompare` gives them. A class, because
        /// the reference compares an entry by its identity — `p.oe.index(n)` and `p.afe.index(n)` find the same
        /// entry, not a copy of it, and a reconstructed entry takes the place of the one it was copied from.
        final class Entry {
            let name: String
            let attributes: [HTMLAttribute]

            init(name: String, attributes: [HTMLAttribute]) {
                self.name = name
                self.attributes = attributes
            }
        }

        /// One scope of `indexOfElementInScope`: the tags it stops at, which are also the tags
        /// `clearStackToContext` stops at for the three table scopes.
        struct Scope {
            var stops: Set<String>
        }

        /// The modes the count is read through. `ignoreTheRemainingTokens` is not one of them: it reads a token
        /// without putting anything on the stack, which is where the reference enters it only for foreign content.
        enum Mode {
            case beforeHTML, beforeHead, inHead, afterHead, inBody, inTable, inTableBody, inRow, inCell, text
        }

        var list: [ListMember] = []
        var stack: [Entry] = []

        /// The head element, which `afterHeadIM` puts back on the stack for the tokens it reads in head.
        private let head = Entry(name: "head", attributes: [])
        private var originalMode: Mode = .inBody
        private var selfClosing = false

        func read(_ token: HTMLToken, mode: Mode) throws -> Mode {
            // A comment, and a doctype the tokenizer reports as one, change nothing the count reads, and a
            // self-closing start tag is read as a start tag by `parseCurrentToken`.
            var token = token
            if token.kind == .comment { return mode }
            selfClosing = token.kind == .selfClosingStartTag
            if selfClosing { token.kind = .startTag }

            switch mode {
            case .beforeHTML: return try beforeHTML(token, mode: mode)
            case .beforeHead: return try beforeHead(token, mode: mode)
            case .inHead: return try inHead(token, mode: mode)
            case .afterHead: return try afterHead(token, mode: mode)
            case .inBody: return try inBody(token, mode: mode)
            case .inTable: return try inTable(token, mode: mode)
            case .inTableBody: return try inTableBody(token, mode: mode)
            case .inRow: return try inRow(token, mode: mode)
            case .inCell: return try inCell(token, mode: mode)
            case .text:
                guard token.kind == .endTag else { return .text }
                stack.removeLast()
                return originalMode
            }
        }

        // MARK: - The insertion modes the count depends on

        private func beforeHTML(_ token: HTMLToken, mode: Mode) throws -> Mode {
            if token.kind == .text, token.data.containsOnlyWhitespace { return .beforeHTML }
            if token.kind == .startTag, token.name == "html" {
                try insertElement(name: "html", attributes: token.attributes)
                return .beforeHead
            }
            // Any other token gets the implied `html` element first, then is read again in the head.
            try insertElement(name: "html", attributes: [])
            return try beforeHead(token, mode: .beforeHead)
        }

        private func beforeHead(_ token: HTMLToken, mode: Mode) throws -> Mode {
            if token.kind == .text, token.data.containsOnlyWhitespace { return .beforeHead }
            if token.kind == .startTag, token.name == "head" {
                try insertElement(head)
                return .inHead
            }
            if token.kind == .startTag, token.name == "html" { return try inBody(token, mode: .inBody) }
            // The `html` element is already counted, so only the implied `head` goes on the stack here.
            try insertElement(head)
            return try inHead(token, mode: .inHead)
        }

        private func inHead(_ token: HTMLToken, mode: Mode) throws -> Mode {
            if token.kind == .text, token.data.containsOnlyWhitespace { return .inHead }
            if token.kind == .startTag {
                if token.name == "html" { return try inBody(token, mode: .inBody) }
                if Reader.headVoidNames.contains(token.name) {
                    try insertElement(name: token.name, attributes: token.attributes)
                    stack.removeLast()
                    return mode
                }
                if Reader.rawTextNames.contains(token.name) {
                    try insertElement(name: token.name, attributes: token.attributes)
                    originalMode = mode
                    return .text
                }
                if token.name == "head" { return .inHead }
                if token.name == "template" {
                    try insertElement(name: "template", attributes: token.attributes)
                    list.append(.marker)
                    return .inHead
                }
            }
            // Every other token is the implied end tag for the head, which is what `inHeadIM` answers with.
            stack.removeLast()
            return try afterHead(token, mode: .afterHead)
        }

        private func afterHead(_ token: HTMLToken, mode: Mode) throws -> Mode {
            if token.kind == .text, token.data.containsOnlyWhitespace { return .afterHead }
            if token.kind == .startTag {
                if token.name == "html" { return try inBody(token, mode: .inBody) }
                if token.name == "body" {
                    try insertElement(name: "body", attributes: token.attributes)
                    return .inBody
                }
                if Reader.headReprocessNames.contains(token.name) {
                    // `afterHeadIM` puts the head back on the stack for these and takes it off after the token.
                    try insertElement(head)
                    let next = try inHead(token, mode: .afterHead)
                    stack.removeAll { $0 === head }
                    return next
                }
                if token.name == "head" { return .afterHead }
            }
            if token.kind == .endTag, !Reader.brAndDocumentNames.contains(token.name) { return .afterHead }
            try insertElement(name: "body", attributes: [])
            return try inBody(token, mode: .inBody)
        }

        /// The rules for the body, reached from any mode. `inBodyIM` leaves the insertion mode alone unless one
        /// of its own cases sets it, so the mode the rules were reached through is what the tokens after are read
        /// with — which is what keeps a cell open while the content inside it is read.
        private func inBody(_ token: HTMLToken, mode: Mode) throws -> Mode {
            switch token.kind {
            case .text:
                // `inBodyIM` does not trim the text, so the reference reconstructs for whitespace too.
                if !token.data.isEmpty { try reconstruct() }
                return mode
            case .startTag: return try inBodyStartTag(token, mode: mode)
            case .endTag: return try inBodyEndTag(token, mode: mode)
            case .selfClosingStartTag, .comment: return mode
            }
        }

        // MARK: - The rules for the body

        /// A slash closes SVG and MathML elements. HTML integration points
        /// switch their children back to the normal HTML start-tag rules.
        private func closesForeignElement(_ name: String) -> Bool {
            if name == "svg" || name == "math" { return true }
            if ScraperForeignContent.breakoutElements.contains(name) { return false }
            for element in stack.reversed() {
                switch element.name {
                case "svg", "math": return true
                case "desc", "foreignobject", "title": return false
                case "mi", "mo", "mn", "ms", "mtext":
                    return ScraperForeignContent.mathTextIntegrationExceptions.contains(name)
                default: continue
                }
            }
            return false
        }

        private func inBodyStartTag(_ token: HTMLToken, mode: Mode) throws -> Mode {
            if selfClosing, closesForeignElement(token.name) {
                if token.name == "svg" || token.name == "math" { try reconstruct() }
                try insertElement(name: token.name, attributes: token.attributes)
                stack.removeLast()
                return mode
            }
            // `inBodyIM` reads an `image` start tag as `img`, which is void, so the element is counted at the
            // insert and popped there, as the reference does.
            let name = token.name == "image" ? "img" : token.name
            // `html` and `body` copy attributes onto what is already counted, and `frameset` is read by a mode
            // the guard does not port.
            if name == "html" || name == "body" || name == "frameset" { return mode }
            if Reader.headReprocessNames.contains(name) { return try inHead(token, mode: mode) }
            if Reader.blockStartNames.contains(name) || name == "pre" || name == "listing" || name == "form" {
                popUntil(Reader.buttonScope, names: ["p"])
                try insertElement(name: name, attributes: token.attributes)
                return mode
            }
            if Reader.headNames.contains(name) {
                popUntil(Reader.buttonScope, names: ["p"])
                if Reader.headNames.contains(stack.last?.name ?? "") { stack.removeLast() }
                try insertElement(name: name, attributes: token.attributes)
                return mode
            }
            if name == "li" || name == "dd" || name == "dt" {
                removeThrough(name)
                popUntil(Reader.buttonScope, names: ["p"])
                try insertElement(name: name, attributes: token.attributes)
                return mode
            }
            if name == "button" {
                if inDefaultScope(name: "button") != nil {
                    generateImpliedEndTags()
                    popUntil(Reader.defaultScope, names: ["button"])
                }
                try reconstruct()
                try insertElement(name: name, attributes: token.attributes)
                return mode
            }
            if Reader.formattingElements.contains(name) {
                if name == "a" { try closeTheLastA() }
                try reconstruct()
                if name == "nobr", inDefaultScope(name: "nobr") != nil {
                    try readEndTag(name: "nobr")
                    try reconstruct()
                }
                try addFormattingElement(name: name, attributes: token.attributes)
                return mode
            }
            if Reader.tableOnlyNames.contains(name) { return mode }

            if name == "table" {
                // Cells and captions introduce formatting markers. The table itself does not.
                popUntil(Reader.buttonScope, names: ["p"])
                try insertElement(name: name, attributes: token.attributes)
                return .inTable
            }

            if name == "option" || name == "optgroup" {
                if inDefaultScope(name: "select") != nil {
                    generateImpliedEndTags(except: name == "option" ? "optgroup" : nil)
                } else if stack.last?.name == "option" {
                    stack.removeLast()
                }
            }

            // The default case: the list is read before the element goes on the stack, which is where an entry
            // ends up above the element instead of below it.
            try reconstruct()
            try insertElement(name: name, attributes: token.attributes)
            if Reader.markerNames.contains(name) { list.append(.marker) }
            if Reader.rawTextNames.contains(name) {
                originalMode = mode
                return .text
            }
            if Reader.voidNames.contains(name) { stack.removeLast() }
            return mode
        }

        private func inBodyEndTag(_ token: HTMLToken, mode: Mode) throws -> Mode {
            let name = token.name
            if name == "body" || name == "html" { return mode }
            if Reader.formattingElements.contains(name) { try readEndTag(name: name); return mode }
            if Reader.markerNames.contains(name) {
                if popUntil(Reader.defaultScope, names: [name]) { clearActiveFormattingElements() }
                return mode
            }
            if Reader.blockEndNames.contains(name) {
                if inDefaultScope(name: name) != nil {
                    generateImpliedEndTags()
                    popUntil(Reader.defaultScope, names: [name])
                }
                return mode
            }
            if name == "p" {
                // The reference inserts a `p` for a `</p>` when none is in the button scope, then closes it.
                if inButtonScope(name: "p") == nil { try insertElement(name: "p", attributes: []) }
                popUntil(Reader.buttonScope, names: ["p"])
                return mode
            }
            if name == "li" { popUntil(Reader.listItemScope, names: ["li"]); return mode }
            if name == "dd" || name == "dt" { popUntil(Reader.defaultScope, names: [name]); return mode }
            if Reader.headNames.contains(name) { popUntil(Reader.defaultScope, names: Reader.headNames) }
            try readOtherEndTag(name: name)
            return mode
        }

        private func inTable(_ token: HTMLToken, mode: Mode) throws -> Mode {
            if token.kind == .startTag {
                if token.name == "table" {
                    return popUntil(Reader.tableScope, names: ["table"]) ? .inTable : .inBody
                }
                let tableEntryName = token.name == "col" ? "colgroup" : token.name
                if Reader.tableInsertNames.contains(tableEntryName) {
                    clearStackToContext(Reader.tableScope)
                    try insertElement(name: tableEntryName, attributes: token.attributes)
                    if tableEntryName == "caption" { list.append(.marker) }
                    // The caption and the column-group modes the reference enters here are read as the body,
                    // since they insert nothing else the count can see.
                    return tableEntryName == "caption" || tableEntryName == "colgroup" ? .inBody : .inTableBody
                }
                if token.name == "tr" || token.name == "td" || token.name == "th" {
                    // `inTableIM` implies a `tbody` for these, then reads the token again in the table-body mode.
                    clearStackToContext(Reader.tableScope)
                    try insertElement(name: "tbody", attributes: [])
                    return try inTableBody(token, mode: .inTableBody)
                }
            }
            if token.kind == .endTag, token.name == "table" {
                return popUntil(Reader.tableScope, names: ["table"]) ? .inTable : .inBody
            }
            return try inBody(token, mode: mode)
        }

        private func inTableBody(_ token: HTMLToken, mode: Mode) throws -> Mode {
            if token.kind == .startTag, token.name == "tr" {
                clearStackToContext(Reader.tableBodyScope)
                try insertElement(name: "tr", attributes: token.attributes)
                return .inRow
            }
            if token.kind == .startTag, token.name == "td" || token.name == "th" {
                try insertElement(name: "tr", attributes: [])
                return try inRow(token, mode: .inRow)
            }
            if token.kind == .startTag, Reader.cellStartNames.contains(token.name) {
                return popUntil(Reader.tableScope, names: ["tbody", "thead", "tfoot"]) ? .inTable : .inTableBody
            }
            if token.kind == .endTag, token.name == "table" {
                return popUntil(Reader.tableScope, names: ["tbody", "thead", "tfoot"]) ? .inTable : .inTableBody
            }
            if token.kind == .endTag, Reader.cellStartNames.contains(token.name) {
                if inTableScope(name: token.name) { clearStackToContext(Reader.tableBodyScope) }
                return .inTableBody
            }
            return try inBody(token, mode: mode)
        }

        private func inRow(_ token: HTMLToken, mode: Mode) throws -> Mode {
            if token.kind == .startTag, token.name == "td" || token.name == "th" {
                clearStackToContext(Reader.rowScope)
                try insertElement(name: token.name, attributes: token.attributes)
                list.append(.marker)
                return .inCell
            }
            if token.kind == .endTag, token.name == "tr", inTableScope(name: "tr") {
                clearStackToContext(Reader.rowScope)
                stack.removeLast()
                return .inTableBody
            }
            return try inTable(token, mode: mode)
        }

        private func inCell(_ token: HTMLToken, mode: Mode) throws -> Mode {
            if token.kind == .endTag, token.name == "td" || token.name == "th" {
                if popUntil(Reader.tableScope, names: [token.name]) { clearActiveFormattingElements() }
                return .inRow
            }
            if token.kind == .startTag, Reader.cellStartNames.contains(token.name) {
                if popUntil(Reader.tableScope, names: ["td", "th"]) { clearActiveFormattingElements() }
                return .inRow
            }
            return try inBody(token, mode: mode)
        }
    }
}

private extension String {
    /// `strings.TrimLeft(d, whitespace)`: whether the text is only the characters the reference trims away, which
    /// is where the modes before body insert nothing.
    var containsOnlyWhitespace: Bool {
        allSatisfy { $0 == " " || $0 == "\n" || $0 == "\r" || $0 == "\t" || $0 == "\u{0C}" }
    }
}
