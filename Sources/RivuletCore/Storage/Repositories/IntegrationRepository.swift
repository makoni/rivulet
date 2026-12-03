// Ported from Miniflux internal/storage/integration.go (Apache-2.0); adapted for Swift/SQLite.
// The reference creates the `integrations` row with the user, so the read there never sees a
// missing row; this port creates the row on the first write, so the read answers the column
// defaults for an account that has none — the divergence `docs/parity.md` records.
import Foundation
import FluentKit
import SQLKit

/// Reads and writes one account's notification settings.
///
/// ``SQLiteStorage/withConnection(_:)`` — the repository takes the checked-out connection and
/// lives inside that checkout.
public struct IntegrationRepository {
    // Internal, not private: the statement is long enough that keeping it in one place is clearer
    // than splitting the file.
    let database: any Database

    /// Creates the repository around a checked-out connection.
    public init(_ database: any Database) {
        self.database = database
    }

    /// The account's settings, or ``IntegrationSettings/defaults`` when the account has no row.
    ///
    /// - Parameters:
    ///   - userID: The account the settings are read for.
    /// - Returns: The row as the settings, or the column defaults for an account with no row.
    public func settings(userID: Int) async throws -> IntegrationSettings {
        let row = try await RawSQL.sql(on: database).raw("""
            SELECT webhook_enabled, webhook_url, webhook_secret,
                ntfy_enabled, ntfy_url, ntfy_topic, ntfy_api_token, ntfy_username, ntfy_password,
                ntfy_icon_url, ntfy_internal_links,
                apprise_enabled, apprise_url, apprise_services_url,
                pushover_enabled, pushover_user, pushover_token, pushover_device, pushover_prefix,
                telegram_bot_enabled, telegram_bot_token, telegram_bot_chat_id, telegram_bot_topic_id,
                telegram_bot_disable_web_page_preview, telegram_bot_disable_notification,
                telegram_bot_disable_buttons
            FROM integrations
            WHERE user_id = \(bind: userID)
            """).first()
        guard let row else { return .defaults }

        let decoded = try IntegrationSettings(
            webhookEnabled: row.decode(column: "webhook_enabled", as: Bool.self),
            webhookURL: row.decode(column: "webhook_url", as: String.self),
            webhookSecret: row.decode(column: "webhook_secret", as: String.self),
            ntfyEnabled: row.decode(column: "ntfy_enabled", as: Bool.self),
            ntfyURL: row.decode(column: "ntfy_url", as: String.self),
            ntfyTopic: row.decode(column: "ntfy_topic", as: String.self),
            ntfyAPIToken: row.decode(column: "ntfy_api_token", as: String.self),
            ntfyUsername: row.decode(column: "ntfy_username", as: String.self),
            ntfyPassword: row.decode(column: "ntfy_password", as: String.self),
            ntfyIconURL: row.decode(column: "ntfy_icon_url", as: String.self),
            ntfyInternalLinks: row.decode(column: "ntfy_internal_links", as: Bool.self),
            appriseEnabled: row.decode(column: "apprise_enabled", as: Bool.self),
            appriseURL: row.decode(column: "apprise_url", as: String.self),
            appriseServicesURL: row.decode(column: "apprise_services_url", as: String.self),
            pushoverEnabled: row.decode(column: "pushover_enabled", as: Bool.self),
            pushoverUser: row.decode(column: "pushover_user", as: String.self),
            pushoverToken: row.decode(column: "pushover_token", as: String.self),
            pushoverDevice: row.decode(column: "pushover_device", as: String.self),
            pushoverPrefix: row.decode(column: "pushover_prefix", as: String.self),
            telegramBotEnabled: row.decode(column: "telegram_bot_enabled", as: Bool.self),
            telegramBotToken: row.decode(column: "telegram_bot_token", as: String.self),
            telegramBotChatID: row.decode(column: "telegram_bot_chat_id", as: String.self),
            telegramBotTopicID: row.decodeNil(column: "telegram_bot_topic_id")
                ? nil : row.decode(column: "telegram_bot_topic_id", as: Int.self),
            telegramBotDisableWebPagePreview: try row.decode(
                column: "telegram_bot_disable_web_page_preview", as: Bool.self),
            telegramBotDisableNotification: try row.decode(
                column: "telegram_bot_disable_notification", as: Bool.self),
            telegramBotDisableButtons: try row.decode(
                column: "telegram_bot_disable_buttons", as: Bool.self))
        return decoded
    }

    /// `HasSaveEntry` (`internal/storage/integration.go`): the flags that decide whether a saved entry can
    /// be sent. The reference reads the save integrations — of its twenty-four flags, the two this port
    /// stores are `webhook_enabled` and `apprise_enabled`; the ntfy, Pushover and Telegram flags are not
    /// part of the rule, which is what `docs/parity.md` records as the narrowed rule.
    ///
    /// The reference keeps `false` for a scan that reports a failure rather than passing the failure up, so
    /// this read is not throwing: a failing scan answers false. The two callers of the rule read that
    /// answer — `RestV1Handlers.integrationsStatus` and `RestV1Handlers.saveEntry` — and each pins it by
    /// dropping the `integrations` table so only this read can fail. The reference scans only the flag
    /// columns of the row; here the flags come from the whole settings row, which is the same answer for
    /// the same row.
    ///
    /// - Parameters:
    ///   - userID: The account the flags are read for.
    /// - Returns: Whether either of the two flags is on: false for an account with no row, false for a scan
    ///   that fails.
    public func hasSaveEntry(userID: Int) async -> Bool {
        // `result` stays false when the reference's scan fails, so the failure is kept here rather than
        // thrown.
        guard let settings = try? await settings(userID: userID) else { return false }
        return settings.webhookEnabled || settings.appriseEnabled
    }

    /// Writes the settings: the reference's update path writes every column of the row, so the
    /// write here is the whole settings value as it stands, against the key the row is keyed on.
    /// The row is created when the account has none, which is the port's own rule — the reference
    /// creates it with the user.
    ///
    /// - Parameters:
    ///   - settings: The settings as they stand after the run resolved them.
    ///   - userID: The account the row belongs to.
    public func save(_ settings: IntegrationSettings, userID: Int) async throws {
        try await RawSQL.sql(on: database).raw("""
            INSERT INTO integrations (user_id,
                webhook_enabled, webhook_url, webhook_secret,
                ntfy_enabled, ntfy_url, ntfy_topic, ntfy_api_token, ntfy_username, ntfy_password,
                ntfy_icon_url, ntfy_internal_links,
                apprise_enabled, apprise_url, apprise_services_url,
                pushover_enabled, pushover_user, pushover_token, pushover_device, pushover_prefix,
                telegram_bot_enabled, telegram_bot_token, telegram_bot_chat_id, telegram_bot_topic_id,
                telegram_bot_disable_web_page_preview, telegram_bot_disable_notification,
                telegram_bot_disable_buttons)
            VALUES (\(bind: userID),
                \(bind: settings.webhookEnabled), \(bind: settings.webhookURL),
                \(bind: settings.webhookSecret),
                \(bind: settings.ntfyEnabled), \(bind: settings.ntfyURL), \(bind: settings.ntfyTopic),
                \(bind: settings.ntfyAPIToken), \(bind: settings.ntfyUsername),
                \(bind: settings.ntfyPassword), \(bind: settings.ntfyIconURL),
                \(bind: settings.ntfyInternalLinks),
                \(bind: settings.appriseEnabled), \(bind: settings.appriseURL),
                \(bind: settings.appriseServicesURL),
                \(bind: settings.pushoverEnabled), \(bind: settings.pushoverUser),
                \(bind: settings.pushoverToken), \(bind: settings.pushoverDevice),
                \(bind: settings.pushoverPrefix),
                \(bind: settings.telegramBotEnabled), \(bind: settings.telegramBotToken),
                \(bind: settings.telegramBotChatID), \(bind: settings.telegramBotTopicID),
                \(bind: settings.telegramBotDisableWebPagePreview),
                \(bind: settings.telegramBotDisableNotification),
                \(bind: settings.telegramBotDisableButtons))
            ON CONFLICT (user_id) DO UPDATE SET
                webhook_enabled = excluded.webhook_enabled, webhook_url = excluded.webhook_url,
                webhook_secret = excluded.webhook_secret,
                ntfy_enabled = excluded.ntfy_enabled, ntfy_url = excluded.ntfy_url,
                ntfy_topic = excluded.ntfy_topic, ntfy_api_token = excluded.ntfy_api_token,
                ntfy_username = excluded.ntfy_username, ntfy_password = excluded.ntfy_password,
                ntfy_icon_url = excluded.ntfy_icon_url,
                ntfy_internal_links = excluded.ntfy_internal_links,
                apprise_enabled = excluded.apprise_enabled, apprise_url = excluded.apprise_url,
                apprise_services_url = excluded.apprise_services_url,
                pushover_enabled = excluded.pushover_enabled, pushover_user = excluded.pushover_user,
                pushover_token = excluded.pushover_token, pushover_device = excluded.pushover_device,
                pushover_prefix = excluded.pushover_prefix,
                telegram_bot_enabled = excluded.telegram_bot_enabled,
                telegram_bot_token = excluded.telegram_bot_token,
                telegram_bot_chat_id = excluded.telegram_bot_chat_id,
                telegram_bot_topic_id = excluded.telegram_bot_topic_id,
                telegram_bot_disable_web_page_preview =
                    excluded.telegram_bot_disable_web_page_preview,
                telegram_bot_disable_notification = excluded.telegram_bot_disable_notification,
                telegram_bot_disable_buttons = excluded.telegram_bot_disable_buttons
            """).run()
    }
}
