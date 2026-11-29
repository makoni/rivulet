import Foundation

/// A host and port pair the HTTP server listens on.
///
/// Mirrors Miniflux's `LISTEN_ADDR` for the single-address case: `127.0.0.1:8080`,
/// `:8080` (all interfaces), `[::1]:8080`. Upstream accepts a comma-separated list
/// (Unix socket paths included); Rivulet serves one TCP address and rejects lists
/// explicitly — see `docs/architecture.md`.
public struct ListenAddress: Equatable, Sendable, CustomStringConvertible {
    /// Bind host (`0.0.0.0` for all interfaces).
    public let host: String

    /// TCP port (`1...65535`).
    public let port: Int

    /// Creates an address.
    public init(host: String, port: Int) {
        self.host = host
        self.port = port
    }

    /// `host:port`, with brackets around IPv6 hosts.
    public var description: String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    /// Parses a `host:port` string as used by `LISTEN_ADDR`.
    ///
    /// Adapted from Miniflux `internal/config/parser.go` (`parseStringListValue`,
    /// Apache-2.0): one item; the comma-separated list form is rejected.
    static func parse(_ rawValue: String) throws -> ListenAddress {
        let value = try singleListedItem(from: rawValue)

        guard let colon = value.lastIndex(of: ":") else {
            throw invalid(rawValue: rawValue, reason: "expected host:port")
        }

        let normalizedHost = try normalizeHost(from: String(value[value.startIndex..<colon]), rawValue: rawValue)
        let parsedPort = try parsePort(from: String(value[value.index(after: colon)...]), rawValue: rawValue)

        return ListenAddress(host: normalizedHost, port: parsedPort)
    }

    /// The one item the value names, trimmed; a real list or nothing at all is rejected.
    private static func singleListedItem(from rawValue: String) throws -> String {
        // Upstream reads a comma-separated list, trimming items and dropping empty ones;
        // Rivulet serves exactly one TCP address and rejects real lists.
        let items = rawValue
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        guard let value = items.first else {
            throw invalid(rawValue: rawValue, reason: "expected host:port")
        }

        guard items.count == 1, !value.contains(" ") else {
            throw invalid(rawValue: rawValue,
                reason: "multiple listen addresses are not supported, provide a single host:port")
        }

        return value
    }

    /// The bind host, unbracketed when it is an IPv6 address, with the empty host meaning all
    /// interfaces.
    private static func normalizeHost(from host: String, rawValue: String) throws -> String {
        if host.hasPrefix("["), host.hasSuffix("]") {
            let inner = String(host.dropFirst().dropLast())
            guard !inner.isEmpty else {
                throw invalid(rawValue: rawValue, reason: "empty IPv6 host")
            }
            return inner
        }
        if host.contains(":") {
            throw invalid(rawValue: rawValue, reason: "IPv6 addresses must be bracketed, e.g. [::1]:8080")
        }
        return host.isEmpty ? "0.0.0.0" : host
    }

    /// The port, which must be a number in the TCP range.
    private static func parsePort(from portString: String, rawValue: String) throws -> Int {
        guard let port = Int(portString), (1...65535).contains(port) else {
            throw invalid(rawValue: rawValue, reason: "expected a port between 1 and 65535")
        }
        return port
    }

    /// A rejected value, named for `LISTEN_ADDR`.
    private static func invalid(rawValue: String, reason: String) -> ConfigError {
        ConfigError.invalidValue(variable: "LISTEN_ADDR", value: rawValue, reason: reason)
    }
}
