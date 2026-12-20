// Ported from golang.org/x/net/html (`parse.go`) (BSD-3-Clause), the tree builder goquery builds its
// documents with in Miniflux internal/reader/readability (Apache-2.0); adapted for Swift/SQLite.

extension ScraperFormattingGuard.Reader {
    // MARK: - The rules the list and the stack are read with

    /// `addFormattingElement`: the element goes on the stack, its attributes are sorted, and the Noah's Ark
    /// clause keeps three per family — the entry past the third of the same name and the same attributes is
    /// taken out of the list, and a marker stops the walk.
    func addFormattingElement(name: String, attributes: [HTMLAttribute]) throws {
        let entry = Entry(name: name, attributes: Self.sortAttributes(attributes))
        try insertElement(entry)

        var identicalElements = 0
        for member in list.reversed() {
            guard let other = listEntry(of: member) else { break }
            if other.name != entry.name { continue }
            if Self.attributesEqual(other.attributes, entry.attributes) {
                identicalElements += 1
                if identicalElements >= 3 { removeEntry(other) }
            }
        }
        list.append(.entry(entry))
    }

    /// `reconstructActiveFormattingElements`: the walk back to the last marker or to the first entry the
    /// stack already holds, then the entries after it put on the stack, which is what the limit counts.
    func reconstruct() throws {
        guard let top = listEntry(of: list.last), stack.last !== top, !onStack(top) else { return }

        // A paragraph can reopen hundreds of entries. Find the suffix once
        // without scanning the stack separately for each entry.
        let open = Set(stack.map(ObjectIdentifier.init))
        var start = list.endIndex
        while start > 0, let entry = listEntry(of: list[start - 1]),
              !open.contains(ObjectIdentifier(entry)) {
            start -= 1
        }
        guard stack.count + (list.count - start) <= ScraperDocument.maxOpenElements else {
            throw ScraperDocument.TooDeep()
        }
        for member in list[start...] {
            if case .entry(let entry) = member { stack.append(entry) }
        }
    }

    /// `clearActiveFormattingElements`: pop back to the marker, which is where a cell or a caption ends the
    /// entries the reference would reconstruct from it.
    func clearActiveFormattingElements() {
        while let member = list.popLast() {
            if case .marker = member { return }
        }
    }

    /// `inBodyEndTagFormatting`, read without its reparenting: the entry the list holds for the end tag is
    /// taken off both the list and the count when the stack holds no special element above it, and it stays
    /// counted when it does, which is where the reference's clone takes its place.
    func readEndTag(name: String) throws {
        // Steps 1-2: the top element of the name that the list does not hold is popped straight off the stack.
        if let top = stack.last, top.name == name, !inList(top) {
            stack.removeLast()
            return
        }

        guard let entry = lastListEntry(named: name) else {
            try readOtherEndTag(name: name)
            return
        }
        guard let index = stack.firstIndex(where: { $0 === entry }) else {
            removeEntry(entry)
            return
        }
        guard inDefaultScope(name: name) != nil else { return }
        if stack[(index + 1)...].contains(where: { Self.specialNames.contains($0.name) }) { return }

        stack.removeSubrange(index...)
        removeEntry(entry)
    }

    /// `inBodyEndTagOther`: cut the stack to the element of the name, stopping at a special element.
    func readOtherEndTag(name: String) throws {
        for index in stack.indices.reversed() {
            if stack[index].name == name {
                stack.removeSubrange(index...)
                return
            }
            if Self.specialNames.contains(stack[index].name) { break }
        }
    }

    /// The `a` rule of `inBodyIM`: the last `a` the list holds is closed, then taken off both the list and
    /// the stack, so 600 start tags for `a` keep one entry.
    func closeTheLastA() throws {
        guard let entry = lastListEntry(named: "a") else { return }
        try readEndTag(name: "a")
        removeEntry(entry)
        stack.removeAll { $0 === entry }
    }

    /// A list item closes another list item. A term or description closes either
    /// kind of definition list entry, up to the nearest special element.
    func removeThrough(_ name: String) {
        for index in stack.indices.reversed() {
            let open = stack[index].name
            let closes = name == "li" ? open == "li" : (open == "dd" || open == "dt")
            if closes {
                stack.removeSubrange(index...)
                return
            }
            if Self.listWalkNames.contains(open) { continue }
            if Self.specialNames.contains(open) { break }
        }
    }

    // MARK: - The stack of open elements

    func insertElement(name: String, attributes: [HTMLAttribute]) throws {
        try insertElement(Entry(name: name, attributes: attributes))
    }

    func insertElement(_ entry: Entry) throws {
        stack.append(entry)
        if stack.count > ScraperDocument.maxOpenElements { throw ScraperDocument.TooDeep() }
    }

    private func removeEntry(_ entry: Entry) { list.removeAll { listEntry(of: $0) === entry } }

    private func onStack(_ entry: Entry) -> Bool { stack.contains(where: { $0 === entry }) }

    private func inList(_ entry: Entry) -> Bool { list.contains(where: { listEntry(of: $0) === entry }) }

    private func listEntry(of member: ListMember?) -> Entry? {
        guard let member, case .entry(let entry) = member else { return nil }
        return entry
    }

    /// The last entry of the name in the list, stopping at the marker that ends the family.
    private func lastListEntry(named name: String) -> Entry? {
        for member in list.reversed() {
            if case .marker = member { return nil }
            if let entry = listEntry(of: member), entry.name == name { return entry }
        }
        return nil
    }

    // MARK: - The scopes

    func inDefaultScope(name: String) -> Int? { indexOfElementInScope(Self.defaultScope, name: name) }

    func inButtonScope(name: String) -> Int? { indexOfElementInScope(Self.buttonScope, name: name) }

    func inTableScope(name: String) -> Bool {
        indexOfElementInScope(Self.tableScope, name: name) != nil
    }

    @discardableResult
    func popUntil(_ scope: Scope, names: [String]) -> Bool {
        guard let index = indexOfElementInScope(scope, names: names) else { return false }
        stack.removeSubrange(index...)
        return true
    }

    private func indexOfElementInScope(_ scope: Scope, name: String) -> Int? {
        indexOfElementInScope(scope, names: [name])
    }

    private func indexOfElementInScope(_ scope: Scope, names: [String]) -> Int? {
        for index in stack.indices.reversed() {
            if names.contains(stack[index].name) { return index }
            if scope.stops.contains(stack[index].name) { return nil }
        }
        return nil
    }

    func clearStackToContext(_ scope: Scope) {
        for index in stack.indices.reversed() {
            if scope.stops.contains(stack[index].name) {
                stack.removeSubrange((index + 1)...)
                return
            }
        }
    }

    func generateImpliedEndTags(except excluded: String? = nil) {
        var index = stack.count - 1
        while index >= 0, stack[index].name != excluded, Self.impliedEndNames.contains(stack[index].name) { index -= 1 }
        stack.removeSubrange((index + 1)...)
    }
}
