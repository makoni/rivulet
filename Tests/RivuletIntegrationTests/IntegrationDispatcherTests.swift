// `IntegrationDispatcher.pushEntries` against the stub server: the five branches, their flag rules, the
// per-feed overrides, the priorities, the entry order and the logged failures.
//
// What these pins can fail on, each checked by patching the rule and reverting: the flag rule of every
// provider — sent when the flag is on, nothing and nothing logged when it is off; the two-flag rule of
// ntfy and Pushover, which a patch that read only the account's flag, or only the feed's, fails on; the
// three overrides (webhook url, ntfy topic, Apprise service urls), which a patch that always read the
// account's setting fails on, and their empty case, which a patch that always read the feed's row fails
// on; the two priorities, which a patch that read the settings instead of the row fails on; the entry
// order, which a read ordered by the rows fails on — the fixture seeds the hashes so the row order and
// the hash order differ; the branch order and the failure isolation, which a patch that stopped at the
// first failing provider fails on, and whose recorded line a patch that wrote another level or another
// key set fails on; the enclosures reaching the document, which a conversion that dropped them fails on;
// the empty hash list, which a send that built a document for no rows fails on; Telegram's per-entry
// loop, which a patch that sent only the first row fails on; and the message the failing settings read
// gets, which a patch that let that read fail as part of the whole read fails on — the pin drops the
// `integrations` table so only that read can fail, as the other suites that pin it do.
//
// What these pins cannot show: a missing feed row, which answers nothing and so cannot be told apart
// from the flag rule at the stub; the single checkout itself; that the send is not awaited, which is the
// caller's rule and is pinned by `RefreshNotificationTests`; and for Telegram what the stub answered,
// because the reference's endpoint is a constant and the settings have no field for it, so the branch
// cannot be pointed at the stub — its pins read the recorded lines instead, and the request is refused by
// the address policy before any socket is dialed, which is what keeps the suite off the network.
import FluentKit
import Foundation
import Logging
import Testing
@testable import RivuletCore

@Suite struct IntegrationDispatcherTests {
    init() {
        TestLogging.bootstrapOnce()
    }

    private let hookPath = "/hook"
    private let feedHookPath = "/feed-hook"
    private let ntfyPath = "/ntfy"
    private let apprisePath = "/apprise/notify"
    private let pushoverPath = "/pushover/1/messages.json"

    private enum Provider: CaseIterable {
        case webhook, ntfy, apprise, pushover, telegram

        /// The name the reference's message for the push uses.
        var sentName: String {
            switch self {
            case .webhook: "Webhook"
            case .ntfy: "Ntfy"
            case .apprise: "Apprise"
            case .pushover: "Pushover"
            case .telegram: "Telegram"
            }
        }
    }

    /// One case: the settings, what the feed's own row carries, and the hashes the send is given.
    private struct Values {
        var settings: IntegrationSettings = .defaults
        var feedWebhookURL = ""
        var feedNtfyEnabled = false
        var feedNtfyTopic = ""
        var feedNtfyPriority = 3
        var feedPushoverEnabled = false
        var feedPushoverPriority = 0
        var feedAppriseServices = ""
        var hashes: [String] = ["h1", "h2"]
    }

    private struct IDs {
        let userID: Int
        let feedID: Int
    }

    // MARK: - The flag rule

    @Test func eachPointedProviderSendsWhenItsFlagIsOnAndLogsTheSendAtDebug() async throws {
        for provider in [Provider.webhook, Provider.ntfy, Provider.apprise, Provider.pushover] {
            // ntfy and Pushover need the feed's own flag too, so the case gives it to them.
            try await withCase(values: values(provider, hashes: ["h1"], feedNtfyEnabled: true,
                feedPushoverEnabled: true)) { server, dispatcher, ids, log in
                await dispatcher.pushEntries(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h1"])

                #expect(server.received(for: path(of: provider)).count == 1, "\(provider): the flag is on")
                let line = try #require(log.lines().first)
                #expect(line.level == .debug, "the reference logs the send itself at Debug")
                #expect(line.message == "Sending new entries to \(provider.sentName)",
                    "the message the reference writes")
                #expect(line.metadata.keys.sorted() == keysBeforeSend(of: provider),
                    "the keys the reference gives before the send")
            }

            try await withCase(values: values(provider, flag: false, hashes: ["h1"],
                feedNtfyEnabled: true, feedPushoverEnabled: true)) { server, dispatcher, ids, log in
                await dispatcher.pushEntries(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h1"])
                #expect(server.received(for: path(of: provider)).isEmpty, "\(provider): the flag is off")
                #expect(log.lines().isEmpty, "no branch ran, so the reference logged nothing")
            }
        }
    }

    @Test func telegramRunsItsBranchWhenItsFlagIsOnAndNothingWhenItIsOff() async throws {
        // Only the recorded lines can be read here: the endpoint is the reference's constant, so the
        // branch cannot reach the stub and its send fails at the address policy.
        try await withCase(values: values(Provider.telegram, hashes: ["h1"]), allowPrivateNetworks: false) {
            server, dispatcher, ids, log in
            await dispatcher.pushEntries(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h1"])

            let lines = log.lines()
            #expect(lines.count == 2, "the send is logged, then its failure")
            #expect(lines[0].message == "Sending a new entry to \(Provider.telegram.sentName)")
            #expect(lines[0].level == .debug, "the reference logs the send itself at Debug")
            #expect(lines[0].metadata.keys.sorted() == keysBeforeSend(of: Provider.telegram))
            #expect(lines[1].message == "Unable to send entry to \(Provider.telegram.sentName)")
            #expect(lines[1].level == .error, "the reference's `Error` for a failed Telegram send")
        }

        try await withCase(values: values(Provider.telegram, flag: false, hashes: ["h1"])) {
            server, dispatcher, ids, log in
            await dispatcher.pushEntries(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h1"])
            for key in behaviors().keys {
                #expect(server.received(for: key).isEmpty)
            }
            #expect(log.lines().isEmpty, "no branch ran, so the reference logged nothing")
        }
    }

    @Test func ntfyAndPushoverNeedBothTheAccountsFlagAndTheFeedsOwn() async throws {
        for provider in [Provider.ntfy, Provider.pushover] {
            // The account's flag on, the feed's own off.
            try await withCase(values: values(provider, hashes: ["h1"])) { server, dispatcher, ids, _ in
                await dispatcher.pushEntries(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h1"])
                #expect(server.received(for: path(of: provider)).isEmpty, "\(provider): the feed is off")
            }

            // The feed's flag on, the account's off.
            var feedOn = values(provider, flag: false, hashes: ["h1"])
            feedOn.feedNtfyEnabled = true
            feedOn.feedPushoverEnabled = true
            try await withCase(values: feedOn) { server, dispatcher, ids, _ in
                await dispatcher.pushEntries(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h1"])
                #expect(server.received(for: path(of: provider)).isEmpty, "\(provider): the account is off")
            }

            // Both on.
            var both = values(provider, hashes: ["h1"])
            both.feedNtfyEnabled = true
            both.feedPushoverEnabled = true
            try await withCase(values: both) { server, dispatcher, ids, _ in
                await dispatcher.pushEntries(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h1"])
                #expect(server.received(for: path(of: provider)).count == 1, "\(provider): both are on")
            }
        }
    }

    @Test func pushEntriesWithNoHashesSendsNothing() async throws {
        try await withCase(values: values(Provider.webhook, hashes: [])) { server, dispatcher, ids, log in
            await dispatcher.pushEntries(userID: ids.userID, feedID: ids.feedID, entryHashes: [])
            for key in behaviors().keys {
                #expect(server.received(for: key).isEmpty, "the reference returns before it reads")
            }
            #expect(log.lines().isEmpty)
        }
    }

    // MARK: - The overrides and the priorities

    @Test func theFeedsWebhookURLWinsOverTheAccountsAndTheAccountsAppliesWhenTheFeedHasNone() async throws {
        // The feed's url names a different path, so the pin reads which path was answered.
        var feedWins = values(Provider.webhook, hashes: ["h1"])
        feedWins.feedWebhookURL = feedHookPath
        try await withCase(values: feedWins) { server, dispatcher, ids, _ in
            await dispatcher.pushEntries(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h1"])
            #expect(server.received(for: feedHookPath).count == 1, "the feed's url wins")
            #expect(server.received(for: hookPath).isEmpty)
        }

        try await withCase(values: values(Provider.webhook, hashes: ["h1"])) { server, dispatcher, ids, _ in
            await dispatcher.pushEntries(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h1"])
            #expect(server.received(for: hookPath).count == 1, "the account's url applies")
        }
    }

    @Test func theFeedsNtfyTopicWinsOverTheAccountsAndTheAccountsAppliesWhenTheFeedHasNone() async throws {
        var feedWins = values(Provider.ntfy, hashes: ["h1"], feedNtfyEnabled: true)
        feedWins.feedNtfyTopic = "feed-topic"
        try await withCase(values: feedWins) { server, dispatcher, ids, _ in
            await dispatcher.pushEntries(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h1"])
            #expect(body(of: server, path: ntfyPath).contains("\"topic\":\"feed-topic\""))
        }

        try await withCase(values: values(Provider.ntfy, hashes: ["h1"], topic: "account-topic",
            feedNtfyEnabled: true)) { server, dispatcher, ids, _ in
            await dispatcher.pushEntries(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h1"])
            #expect(body(of: server, path: ntfyPath).contains("\"topic\":\"account-topic\""))
        }
    }

    @Test func theFeedsAppriseServicesWinOverTheAccountsAndTheAccountsApplyWhenTheFeedHasNone() async throws {
        var feedWins = values(Provider.apprise, hashes: ["h1"])
        feedWins.feedAppriseServices = "feed-service"
        try await withCase(values: feedWins) { server, dispatcher, ids, _ in
            await dispatcher.pushEntries(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h1"])
            #expect(body(of: server, path: apprisePath).contains("\"urls\":\"feed-service\""))
        }

        try await withCase(values: values(Provider.apprise, hashes: ["h1"],
            service: "account-service")) { server, dispatcher, ids, _ in
            // The feed's row has none, so the settings' value is what reaches the body.
            await dispatcher.pushEntries(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h1"])
            #expect(body(of: server, path: apprisePath).contains("\"urls\":\"account-service\""))
        }
    }

    @Test func theFeedsPrioritiesReachTheBody() async throws {
        try await withCase(values: values(Provider.ntfy, hashes: ["h1"], feedNtfyEnabled: true,
            feedNtfyPriority: 4)) { server, dispatcher, ids, _ in
            await dispatcher.pushEntries(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h1"])
            #expect(body(of: server, path: ntfyPath).contains("\"priority\":4"))
        }

        try await withCase(values: values(Provider.pushover, hashes: ["h1"], feedPushoverEnabled: true,
            feedPushoverPriority: 1)) { server, dispatcher, ids, _ in
            await dispatcher.pushEntries(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h1"])
            #expect(body(of: server, path: pushoverPath).contains("\"priority\":1"))
        }
    }

    // MARK: - Order, failure isolation, logged failures

    @Test func theEntriesReachTheBodyInTheOrderOfTheHashes() async throws {
        try await withCase(values: values(Provider.webhook, hashes: ["h2", "h1"])) {
            server, dispatcher, ids, _ in
            await dispatcher.pushEntries(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h2", "h1"])

            let sent = body(of: server, path: hookPath)
            let second = try #require(sent.range(of: "\"hash\":\"h2\""))
            let first = try #require(sent.range(of: "\"hash\":\"h1\""))
            #expect(second.lowerBound < first.lowerBound, "the order of the hashes, not of the rows")
            #expect(sent.contains("\"url\":\"https://example.com/media\""),
                "the enclosures the read added to each row")
        }
    }

    @Test func aFailingProviderDoesNotStopTheNextBranchAndItsFailureIsLogged() async throws {
        var webhook = values(Provider.webhook, hashes: ["h1"])
        webhook.settings.ntfyEnabled = true
        webhook.feedNtfyEnabled = true
        webhook.settings.ntfyURL = ntfyPath
        webhook.settings.ntfyTopic = "account-topic"

        var behaviors = behaviors()
        behaviors[hookPath] = StubFeedServer.Behavior(status: 500, body: Data("no".utf8))

        try await withCase(behaviors: behaviors, values: webhook) { server, dispatcher, ids, log in
            await dispatcher.pushEntries(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h1"])

            #expect(server.received(for: hookPath).count == 1, "the first branch ran and failed")
            #expect(server.received(for: ntfyPath).count == 1, "the next branch still ran")

            let failure = try #require(log.lines().first { $0.message
                == "Unable to send new entries to \(Provider.webhook.sentName)" })
            #expect(failure.level == .warning, "the reference's `Warn`")
            #expect(failure.metadata.keys.sorted()
                == ["error", "feed_id", "nb_entries", userKey, "webhook_url"],
                "the attribute keys the reference gives")
        }
    }

    @Test func telegramSendsOneRequestPerEntryAndAFailingEntryDoesNotStopTheNext() async throws {
        try await withCase(values: values(Provider.telegram, hashes: ["h1", "h2"]),
            allowPrivateNetworks: false) { server, dispatcher, ids, log in
            await dispatcher.pushEntries(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h1", "h2"])

            // One Debug line per row, then one Error line per row: the loop sent both rows and did
            // not stop at the first failure. The snapshot is read as strings so each expectation names
            // the level, the message and the keys of one line together.
            let sendKeys = [entryKey, entryURLKey, userKey]
            let failureKeys = [entryKey, entryURLKey, errorKey, userKey]
            let observed = log.lines().map { "\($0.level)|\($0.message)|\($0.metadata.keys.sorted())" }
            #expect(observed == [
                "debug|Sending a new entry to \(Provider.telegram.sentName)|\(sendKeys)",
                "error|Unable to send entry to \(Provider.telegram.sentName)|\(failureKeys)",
                "debug|Sending a new entry to \(Provider.telegram.sentName)|\(sendKeys)",
                "error|Unable to send entry to \(Provider.telegram.sentName)|\(failureKeys)",
            ], "one send per row, then its failure, at Debug then at Error")
        }
    }

    @Test func aFailingSettingsReadWritesTheReferenceLineForThatCaseAndRunsNoBranch() async throws {
        // The table is dropped after the settings row is written, so the settings read is the only read
        // that can fail: the dispatcher's other reads are on other tables. The reference logs its own line
        // for this case and goes on without running a branch, so the pin reads that one line and no
        // arrival. A patch that reported the failure through the dispatcher's other message, or that wrote
        // another level or another key set, fails here, and so does one that went on to the branches.
        try await withCase(values: values(Provider.webhook, hashes: ["h1"]),
            droppedSettingsTable: true) { server, dispatcher, ids, log in
            await dispatcher.pushEntries(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h1"])

            let observed = log.lines().map { "\($0.level)|\($0.message)|\($0.metadata.keys.sorted())" }
            let keys = [errorKey, feedKey, userKey].sorted()
            #expect(observed == ["error|Fetching integrations failed; the refresh process will go on, "
                + "but no integrations will run this time|\(keys)"],
                "the one line the reference writes for this case")
            for key in behaviors().keys {
                #expect(server.received(for: key).isEmpty, "no branch ran")
            }
        }
    }

    // MARK: - Helpers

    private let userKey = "user_id"
    private let entryKey = "entry_id"
    private let entryURLKey = "entry_url"
    private let feedKey = "feed_id"
    private let countKey = "nb_entries"
    private let errorKey = "error"

    private func path(of provider: Provider) -> String {
        switch provider {
        case .webhook: return hookPath
        case .ntfy: return ntfyPath
        case .apprise: return apprisePath
        case .pushover: return pushoverPath
        case .telegram:
            // Never read: Telegram's endpoint is the reference's constant, so this branch cannot be
            // pointed at the stub.
            return "/telegram"
        }
    }

    /// The keys the reference attaches before the send, for one provider.
    private func keysBeforeSend(of provider: Provider) -> [String] {
        switch provider {
        case .webhook: [feedKey, countKey, userKey, "webhook_url"].sorted()
        case .ntfy: [feedKey, countKey, userKey, "topic"].sorted()
        case .apprise: [feedKey, countKey, userKey].sorted()
        case .pushover: [feedKey, countKey, userKey].sorted()
        case .telegram: [entryKey, entryURLKey, userKey].sorted()
        }
    }

    private func behaviors() -> [String: StubFeedServer.Behavior] {
        [
            hookPath: StubFeedServer.Behavior(body: Data("ok".utf8)),
            feedHookPath: StubFeedServer.Behavior(body: Data("ok".utf8)),
            ntfyPath: StubFeedServer.Behavior(body: Data("ok".utf8)),
            apprisePath: StubFeedServer.Behavior(body: Data("ok".utf8)),
            pushoverPath: StubFeedServer.Behavior(body: Data("ok".utf8)),
        ]
    }

    /// One provider's settings with its flag as the case names it, and the values the pins read. Every
    /// url field names a path on the stub, which is where the provider is pointed.
    private func values(_ provider: Provider, flag: Bool = true, hashes: [String] = ["h1", "h2"],
        topic: String = "topic", service: String = "service", feedNtfyEnabled: Bool = false,
        feedNtfyPriority: Int = 3, feedPushoverEnabled: Bool = false, feedPushoverPriority: Int = 0,
        feedAppriseServices: String = "") -> Values {
        var settings = IntegrationSettings.defaults

        switch provider {
        case .webhook:
            settings.webhookEnabled = flag
            settings.webhookURL = hookPath
            settings.webhookSecret = "s3cret"
        case .ntfy:
            settings.ntfyEnabled = flag
            settings.ntfyURL = ntfyPath
            settings.ntfyTopic = topic
        case .apprise:
            settings.appriseEnabled = flag
            settings.appriseURL = "/apprise"
            settings.appriseServicesURL = service
        case .pushover:
            settings.pushoverEnabled = flag
            settings.pushoverPrefix = "/pushover"
            settings.pushoverUser = "po-user"
            settings.pushoverToken = "po-token"
        case .telegram:
            settings.telegramBotEnabled = flag
            settings.telegramBotToken = "123:abc"
            settings.telegramBotChatID = "-100123"
        }

        return Values(settings: settings, feedNtfyEnabled: feedNtfyEnabled,
            feedNtfyPriority: feedNtfyPriority, feedPushoverEnabled: feedPushoverEnabled,
            feedPushoverPriority: feedPushoverPriority, feedAppriseServices: feedAppriseServices,
            hashes: hashes)
    }

    private func body(of server: StubFeedServer, path: String) -> String {
        String(decoding: server.received(for: path).first?.body ?? Data(), as: UTF8.self)
    }

    /// Seeds the graph, saves the settings as the case names them, and runs `body` with the dispatcher
    /// and the recorder its logger writes into.
    ///
    /// `allowPrivateNetworks` is the address rule the client runs with, and the resolver is the seam it
    /// resolves through: every lookup answers 127.0.0.1, so no pin can leave the process for a real one.
    /// Telegram's host is refused when the guard is on, which is how its pins read a failed send without
    /// dialing a socket on the reference's constant endpoint. `droppedSettingsTable` removes the table
    /// after the settings row is written, so only the settings read can fail while every other read still
    /// works.
    private func withCase(values: Values, allowPrivateNetworks: Bool = true,
        droppedSettingsTable: Bool = false,
        _ body: (StubFeedServer, IntegrationDispatcher, IDs, RecordingLogHandler) async throws -> Void
    ) async throws {
        try await withCase(behaviors: behaviors(), values: values,
            allowPrivateNetworks: allowPrivateNetworks, droppedSettingsTable: droppedSettingsTable, body)
    }

    private func withCase(behaviors: [String: StubFeedServer.Behavior], values: Values,
        allowPrivateNetworks: Bool = true, droppedSettingsTable: Bool = false,
        _ body: (StubFeedServer, IntegrationDispatcher, IDs, RecordingLogHandler) async throws -> Void
    ) async throws {
        try await withMigratedStorage { _, storage in
            try await FetchTestSupport.withServer(behaviors: behaviors) { server in
                try await IntegrationTestSupport.withClient(
                    allowPrivateNetworks: allowPrivateNetworks,
                    resolver: CountingResolver(answer: try #require(NetworkAddress.parse("127.0.0.1")))
                ) { client in
                    let ids = try await storage.withConnection { connection in
                        let userID = try await seedUser(connection)
                        let categoryID = try await seedCategory(connection, userID: userID, title: "Tech")
                        let feedID = try await seedFeed(connection, userID: userID,
                            categoryID: categoryID, url: "https://example.com/feed.xml")

                        try await IntegrationRepository(connection)
                            .save(resolved(values.settings, on: server), userID: userID)

                        if droppedSettingsTable {
                            try await sqlDatabase(connection).raw("DROP TABLE integrations").run()
                        }

                        let feed = try #require(await FeedRepository(connection).fetch(id: feedID))
                        feed.webhookURL = values.feedWebhookURL.isEmpty ? ""
                            : server.url(values.feedWebhookURL).absoluteString
                        feed.ntfyEnabled = values.feedNtfyEnabled
                        feed.ntfyTopic = values.feedNtfyTopic
                        feed.ntfyPriority = values.feedNtfyPriority
                        feed.pushoverEnabled = values.feedPushoverEnabled
                        feed.pushoverPriority = values.feedPushoverPriority
                        feed.appriseServiceURLs = values.feedAppriseServices
                        try await feed.update(on: connection)

                        for hash in ["h1", "h2"] {
                            let entryID = try await seedEntry(connection, userID: userID, feedID: feedID,
                                hash: hash, title: "T-\(hash)", url: "https://example.com/\(hash)")
                            try await insertAttachment(connection, entryID: entryID)
                        }

                        return IDs(userID: userID, feedID: feedID)
                    }

                    let recorder = RecordingLogHandler()
                    let dispatcher = IntegrationDispatcher(storage: storage, client: client,
                        logger: recorder.logger())
                    try await body(server, dispatcher, ids, recorder)
                }
            }
        }
    }

    /// The settings with every url field resolved to the stub.
    private func resolved(_ settings: IntegrationSettings, on server: StubFeedServer)
        -> IntegrationSettings {
        var resolved = settings
        resolved.webhookURL = settings.webhookURL.isEmpty ? ""
            : server.url(settings.webhookURL).absoluteString
        resolved.ntfyURL = settings.ntfyURL.isEmpty ? "" : server.url(settings.ntfyURL).absoluteString
        resolved.appriseURL = settings.appriseURL.isEmpty ? ""
            : server.url(settings.appriseURL).absoluteString
        resolved.pushoverPrefix = settings.pushoverPrefix.isEmpty ? ""
            : server.url(settings.pushoverPrefix).absoluteString
        return resolved
    }

    /// One attachment on a row, so the pin can read that the enclosures reached the document.
    private func insertAttachment(_ connection: any Database, entryID: Int) async throws {
        try await sqlDatabase(connection).raw("""
            INSERT INTO enclosures (entry_id, url, mime_type, size)
            VALUES (\(bind: entryID), 'https://example.com/media', 'image/png', 128)
            """).run()
    }
}
