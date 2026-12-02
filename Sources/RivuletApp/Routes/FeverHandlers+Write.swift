// Ported from Miniflux internal/fever/handler.go (Apache-2.0); adapted for Swift/SQLite.

import RivuletCore
import Vapor

extension FeverHandlers {
    /// `handleWriteItems`: the guard reads the value the integer read answers, so a value it cannot
    /// read is the zero and the handler ends before the response builder runs. The switch has no
    /// default case, so a state name it does not have writes nothing. Only the `saved` branch sends the
    /// row to the dispatcher, as the reference's `SendEntry` call there does, and the handler does not
    /// wait for the send.
    func writeItem(form: FeverForm, userID: Int) async throws -> Response {
        let entryID = form.integer64(named: "id")
        guard entryID > 0 else { return Self.guarded() }

        let dispatcher = self.dispatcher

        do {
            // Upstream reads the row through its query builder, scoped to the account; here that is
            // the same read, and the guard runs after it, so a row the read does not find
            // writes nothing. The upstream read is `GetEntry()`, which loads the attachments, so the
            // dispatcher is asked to read them here.
            let events: [PreparedSaveEntry] = try await storage.withConnection { connection -> [PreparedSaveEntry] in
                let entries = EntryRepository(connection)
                let entry = try await entries
                    .list(EntryQuery(userID: userID, entryIDs: [Int(entryID)])).first
                guard let entry, let rowID = entry.id else { return [] }

                // The reference reads the settings after its toggle; here the read runs before it, so
                // the handler answers the 500 before writing and the document carries the state as the
                // handler read it — recorded in `docs/parity.md`.
                var prepared: [PreparedSaveEntry] = []
                if form.value(named: "as") == "saved", let dispatcher {
                    prepared = try await dispatcher.prepareSaveEntries(connection, userID: userID,
                        entries: [entry], readsEnclosures: true)
                }

                switch form.value(named: "as") {
                case "read": try await entries.setStatus(userID: userID, entryIDs: [rowID], status: .read)
                case "unread": try await entries.setStatus(userID: userID, entryIDs: [rowID], status: .unread)
                case "saved", "unsaved": try await entries.toggleStarred(userID: userID, entryID: rowID)
                default: break
                }

                return prepared
            }

            // The send is the reference's `go`: the handler does not wait for it, and an empty event list
            // does nothing. The dispatcher tracks the send so its `shutdown()` can cut it short.
            if let dispatcher {
                await dispatcher.startSaveEntries(events)
            }

            return answer()
        } catch {
            return GoogleReaderResponse.serverError(String(describing: error))
        }
    }

    /// `handleWriteFeeds`: the state name is not read on this branch, and the comparison against
    /// the instant is strictly before. The guard reads the value the integer read answers.
    func writeFeed(form: FeverForm, userID: Int) async throws -> Response {
        let feedID = form.integer64(named: "id")
        guard feedID > 0 else { return Self.guarded() }

        do {
            try await storage.withConnection { connection in
                try await EntryRepository(connection).markFeedAsRead(userID: userID, feedID: Int(feedID),
                    before: Int(form.integer64(named: "before")))
            }
            return answer()
        } catch {
            return GoogleReaderResponse.serverError(String(describing: error))
        }
    }

    /// `handleWriteGroups`: the three branches of the guard — below zero writes nothing, the zero
    /// is the user-wide write whatever the instant names, and a value marks the rows of that
    /// category before the instant.
    func writeGroup(form: FeverForm, userID: Int) async throws -> Response {
        let groupID = form.integer64(named: "id")
        guard groupID >= 0 else { return Self.guarded() }

        do {
            try await storage.withConnection { connection in
                let entries = EntryRepository(connection)
                if groupID == 0 {
                    try await entries.markAllAsRead(userID: userID)
                } else {
                    try await entries.markCategoryAsRead(userID: userID, categoryID: Int(groupID),
                        before: Int(form.integer64(named: "before")))
                }
            }
            return answer()
        } catch {
            return GoogleReaderResponse.serverError(String(describing: error))
        }
    }

    /// The answer every write branch ends with, which is also the answer for a row the read does
    /// not find: the base document, with the flag the transport read passed.
    private func answer() -> Response {
        GoogleReaderResponse.json(FeverShape.baseDocument(authenticated: 1, lastRefreshed: Self.now()))
    }
}
