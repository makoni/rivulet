// Ported from Miniflux internal/integration/integration.go (Apache-2.0); adapted for Swift/SQLite.

import Foundation
import Logging

extension IntegrationDispatcher {
    /// The five branches, in the reference's order, one method per provider. Internal, with the log and
    /// metadata helpers, because this extension is a separate file from ``IntegrationDispatcher``.
    ///
    /// A cancelled push — ``IntegrationDispatcher/shutdown()`` cancels the running ones — runs no branch
    /// after the one it was in (none at all when it was cancelled during its read), and Telegram's loop
    /// stops before its next entry.
    internal func runPushBranches(_ inputs: PushInputs, userID: Int, feedID: Int) async {
        let settings = inputs.settings
        let feed = IntegrationDispatcher.notificationFeed(from: inputs.feed,
            categoryTitle: inputs.categoryTitle)
        let entries = inputs.entries.map { entry in
            IntegrationDispatcher.notificationEntry(from: entry,
                enclosures: entry.id.flatMap { inputs.enclosures[$0] } ?? [])
        }
        let base = pushMetadata(userID: userID, feedID: feedID, count: entries.count)

        if Task.isCancelled { return }
        if settings.webhookEnabled { await pushWebhook(inputs, feed: feed, entries: entries, base: base) }
        if Task.isCancelled { return }
        if settings.ntfyEnabled && inputs.feed.ntfyEnabled {
            await pushNtfy(inputs, feed: feed, entries: entries, base: base)
        }
        if Task.isCancelled { return }
        if settings.appriseEnabled { await pushApprise(inputs, feed: feed, entries: entries, base: base) }
        if Task.isCancelled { return }
        if settings.pushoverEnabled && inputs.feed.pushoverEnabled {
            await pushPushover(inputs, feed: feed, entries: entries, base: base)
        }
        if Task.isCancelled { return }
        if settings.telegramBotEnabled {
            await pushTelegram(inputs, feed: feed, entries: entries, userID: userID)
        }
    }

    /// The Webhook branch: the feed's own url wins, and the account's applies when the feed has none.
    private func pushWebhook(_ inputs: PushInputs, feed: NotificationFeed,
        entries: [NotificationEntry], base: Logger.Metadata) async {
        let settings = inputs.settings
        let webhookURL = inputs.feed.webhookURL.isEmpty ? settings.webhookURL : inputs.feed.webhookURL
        let metadata = with(base, ["webhook_url": .string(webhookURL)])
        log(.debug, "Sending new entries to Webhook", metadata: metadata)

        do {
            try await WebhookClient(url: webhookURL, secret: settings.webhookSecret)
                .sendNewEntries(feed: feed, entries: entries, using: client)
        } catch {
            log(.warning, "Unable to send new entries to Webhook", metadata: with(metadata, error))
        }
    }

    /// The ntfy branch, with the feed's own topic winning and the feed's own priority.
    private func pushNtfy(_ inputs: PushInputs, feed: NotificationFeed,
        entries: [NotificationEntry], base: Logger.Metadata) async {
        let settings = inputs.settings
        let topic = inputs.feed.ntfyTopic.isEmpty ? settings.ntfyTopic : inputs.feed.ntfyTopic
        let metadata = with(base, ["topic": .string(topic)])
        log(.debug, "Sending new entries to Ntfy", metadata: metadata)

        do {
            try await NtfyClient(url: settings.ntfyURL, topic: topic,
                apiToken: settings.ntfyAPIToken, username: settings.ntfyUsername,
                password: settings.ntfyPassword, iconURL: settings.ntfyIconURL,
                priority: inputs.feed.ntfyPriority)
                .send(feed: feed, entries: entries, using: client)
        } catch {
            log(.warning, "Unable to send new entries to Ntfy", metadata: ["error": .string("\(error)")])
        }
    }

    /// The Apprise branch, with the feed's own services winning.
    private func pushApprise(_ inputs: PushInputs, feed: NotificationFeed,
        entries: [NotificationEntry], base: Logger.Metadata) async {
        let settings = inputs.settings
        log(.debug, "Sending new entries to Apprise", metadata: base)

        let services = inputs.feed.appriseServiceURLs.isEmpty ? settings.appriseServicesURL
            : inputs.feed.appriseServiceURLs
        do {
            try await AppriseClient(servicesURL: services, baseURL: settings.appriseURL)
                .send(feed: feed, entries: entries, using: client)
        } catch {
            log(.warning, "Unable to send new entries to Apprise",
                metadata: ["error": .string("\(error)")])
        }
    }

    /// The Pushover branch.
    private func pushPushover(_ inputs: PushInputs, feed: NotificationFeed,
        entries: [NotificationEntry], base: Logger.Metadata) async {
        let settings = inputs.settings
        log(.debug, "Sending new entries to Pushover", metadata: base)

        do {
            try await PushoverClient(user: settings.pushoverUser, token: settings.pushoverToken,
                priority: inputs.feed.pushoverPriority, device: settings.pushoverDevice,
                urlPrefix: settings.pushoverPrefix)
                .send(feed: feed, entries: entries, using: client)
        } catch {
            log(.warning, "Unable to send new entries to Pushover",
                metadata: ["error": .string("\(error)")])
        }
    }

    /// The Telegram branch, which sends one message per row and logs one line for each, as the
    /// reference's loop does. The reference's endpoint is a constant and the settings have no field for it,
    /// so there is nothing to pass here; `TelegramClient` keeps its own default.
    private func pushTelegram(_ inputs: PushInputs, feed: NotificationFeed,
        entries: [NotificationEntry], userID: Int) async {
        let settings = inputs.settings
        let telegram = TelegramClient(botToken: settings.telegramBotToken,
            chatID: settings.telegramBotChatID, topicID: settings.telegramBotTopicID,
            disableWebPagePreview: settings.telegramBotDisableWebPagePreview,
            disableNotification: settings.telegramBotDisableNotification,
            disableButtons: settings.telegramBotDisableButtons)

        for entry in entries {
            if Task.isCancelled { break }
            let metadata = entryMetadata(userID: userID, entryID: entry.id, url: entry.url)
            log(.debug, "Sending a new entry to Telegram", metadata: metadata)

            do {
                try await telegram.send(feed: feed, entry: entry, using: client)
            } catch {
                log(.error, "Unable to send entry to Telegram", metadata: with(metadata, error))
            }
        }
    }
}
