// Ported from Miniflux internal/model/integration.go (Apache-2.0); adapted for Swift/SQLite.
// Only the five notification providers the port builds clients for are kept — webhook, ntfy,
// Apprise, Pushover and the Telegram bot — where the reference's model carries fields for every
// integration its web UI knows.
import Foundation

/// One account's notification settings: the columns of the `integrations` table, keyed by
/// `user_id`. The reference creates the row with the user; this port creates it on the first
/// write, so an account with no row answers ``defaults``.
public struct IntegrationSettings: Sendable, Equatable {
    /// The column defaults: every flag off, every text field empty, and the nullable topic id nil.
    public static let defaults = IntegrationSettings()

    /// Whether the account sends notifications through a webhook (upstream:
    /// `integrations.webhook_enabled`).
    public var webhookEnabled: Bool

    /// The account's webhook url (upstream: `integrations.webhook_url`); a feed's own url wins
    /// over it, and an empty value here means nothing is sent for a feed that has no url of its own.
    public var webhookURL: String

    /// The secret the receiving service signs with, so the operator can verify signatures
    /// (upstream: `integrations.webhook_secret`); empty means no secret was generated yet.
    public var webhookSecret: String

    /// Whether the account sends notifications through ntfy (upstream: `integrations.ntfy_enabled`);
    /// a send needs both this flag and the feed's own flag.
    public var ntfyEnabled: Bool

    /// The ntfy server to post to (upstream: `integrations.ntfy_url`).
    public var ntfyURL: String

    /// The account's default ntfy topic (upstream: `integrations.ntfy_topic`); a feed's own topic
    /// wins over it.
    public var ntfyTopic: String

    /// The ntfy api token, read as secure input (upstream: `integrations.ntfy_api_token`).
    public var ntfyAPIToken: String

    /// The ntfy basic-auth username (upstream: `integrations.ntfy_username`).
    public var ntfyUsername: String

    /// The ntfy basic-auth password, read as secure input (upstream: `integrations.ntfy_password`).
    public var ntfyPassword: String

    /// The icon url ntfy shows with the message (upstream: `integrations.ntfy_icon_url`).
    public var ntfyIconURL: String

    /// Whether a notification links to the reference's web UI instead of the article (upstream:
    /// `integrations.ntfy_internal_links`); stored as set, though this port has no web UI to link to.
    public var ntfyInternalLinks: Bool

    /// Whether the account sends notifications through Apprise (upstream:
    /// `integrations.apprise_enabled`).
    public var appriseEnabled: Bool

    /// The Apprise API to call (upstream: `integrations.apprise_url`).
    public var appriseURL: String

    /// The account's default Apprise services (upstream: `integrations.apprise_services_url`); a
    /// feed's own service urls win over them.
    public var appriseServicesURL: String

    /// Whether the account sends notifications through Pushover (upstream:
    /// `integrations.pushover_enabled`); a send needs both this flag and the feed's own flag.
    public var pushoverEnabled: Bool

    /// The Pushover user key (upstream: `integrations.pushover_user`).
    public var pushoverUser: String

    /// The Pushover app token, read as secure input (upstream: `integrations.pushover_token`).
    public var pushoverToken: String

    /// The Pushover device to send to; empty means all devices (upstream: `integrations.pushover_device`).
    public var pushoverDevice: String

    /// The Pushover API address the messages are posted to; empty means
    /// `https://api.pushover.net` (upstream: `integrations.pushover_prefix`).
    public var pushoverPrefix: String

    /// Whether the account sends notifications through the Telegram bot (upstream:
    /// `integrations.telegram_bot_enabled`).
    public var telegramBotEnabled: Bool

    /// The Telegram bot token, read as secure input (upstream: `integrations.telegram_bot_token`).
    public var telegramBotToken: String

    /// The Telegram chat the bot posts to (upstream: `integrations.telegram_bot_chat_id`).
    public var telegramBotChatID: String

    /// The topic within a forum chat (upstream: `integrations.telegram_bot_topic_id`), which the
    /// column can hold null; nil means no topic.
    public var telegramBotTopicID: Int?

    /// Whether the bot suppresses the web page preview (upstream:
    /// `integrations.telegram_bot_disable_web_page_preview`).
    public var telegramBotDisableWebPagePreview: Bool

    /// Whether the bot sends silently (upstream: `integrations.telegram_bot_disable_notification`).
    public var telegramBotDisableNotification: Bool

    /// Whether the bot suppresses its buttons (upstream: `integrations.telegram_bot_disable_buttons`).
    public var telegramBotDisableButtons: Bool

    /// Creates the settings with the column defaults for every field.
    public init(webhookEnabled: Bool = false, webhookURL: String = "", webhookSecret: String = "",
        ntfyEnabled: Bool = false, ntfyURL: String = "", ntfyTopic: String = "",
        ntfyAPIToken: String = "", ntfyUsername: String = "", ntfyPassword: String = "",
        ntfyIconURL: String = "", ntfyInternalLinks: Bool = false,
        appriseEnabled: Bool = false, appriseURL: String = "", appriseServicesURL: String = "",
        pushoverEnabled: Bool = false, pushoverUser: String = "", pushoverToken: String = "",
        pushoverDevice: String = "", pushoverPrefix: String = "",
        telegramBotEnabled: Bool = false, telegramBotToken: String = "",
        telegramBotChatID: String = "", telegramBotTopicID: Int? = nil,
        telegramBotDisableWebPagePreview: Bool = false, telegramBotDisableNotification: Bool = false,
        telegramBotDisableButtons: Bool = false) {
        self.webhookEnabled = webhookEnabled
        self.webhookURL = webhookURL
        self.webhookSecret = webhookSecret
        self.ntfyEnabled = ntfyEnabled
        self.ntfyURL = ntfyURL
        self.ntfyTopic = ntfyTopic
        self.ntfyAPIToken = ntfyAPIToken
        self.ntfyUsername = ntfyUsername
        self.ntfyPassword = ntfyPassword
        self.ntfyIconURL = ntfyIconURL
        self.ntfyInternalLinks = ntfyInternalLinks
        self.appriseEnabled = appriseEnabled
        self.appriseURL = appriseURL
        self.appriseServicesURL = appriseServicesURL
        self.pushoverEnabled = pushoverEnabled
        self.pushoverUser = pushoverUser
        self.pushoverToken = pushoverToken
        self.pushoverDevice = pushoverDevice
        self.pushoverPrefix = pushoverPrefix
        self.telegramBotEnabled = telegramBotEnabled
        self.telegramBotToken = telegramBotToken
        self.telegramBotChatID = telegramBotChatID
        self.telegramBotTopicID = telegramBotTopicID
        self.telegramBotDisableWebPagePreview = telegramBotDisableWebPagePreview
        self.telegramBotDisableNotification = telegramBotDisableNotification
        self.telegramBotDisableButtons = telegramBotDisableButtons
    }
}
