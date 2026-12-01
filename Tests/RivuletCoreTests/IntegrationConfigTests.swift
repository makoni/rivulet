import Foundation
import Testing
import RivuletCore

/// `INTEGRATION_ALLOW_PRIVATE_NETWORKS`, the escape hatch the notification integrations read
/// (`internal/config/options.go:302` in the reference, default false). It is read with the same
/// boolean rule as the other variables, so the pins here are the default, the accepted words, and a
/// value that fails like the other booleans fail.
@Suite struct IntegrationConfigTests {
    private func environment(_ overrides: [String: String] = [:]) -> [String: String] {
        var env = overrides
        env["DATABASE_URL"] = "/tmp/rivulet-test.db"
        return env
    }

    @Test func integrationAllowPrivateNetworksDefaultsToFalse() throws {
        let config = try Config.load(environment: environment())
        #expect(!config.integrationAllowPrivateNetworks)
    }

    @Test func integrationAllowPrivateNetworksAcceptsTheBooleanWordsLikeTheOtherBooleans() throws {
        let truthy = ["1", "yes", "true", "on", "TRUE", "Yes", "ON", " 1 "]
        for value in truthy {
            let config = try Config.load(environment: environment(["INTEGRATION_ALLOW_PRIVATE_NETWORKS": value]))
            #expect(config.integrationAllowPrivateNetworks, "for INTEGRATION_ALLOW_PRIVATE_NETWORKS=\(value)")
        }

        let falsy = ["0", "no", "false", "off", "FALSE", "No", "OFF", " off "]
        for value in falsy {
            let config = try Config.load(environment: environment(["INTEGRATION_ALLOW_PRIVATE_NETWORKS": value]))
            #expect(!config.integrationAllowPrivateNetworks, "for INTEGRATION_ALLOW_PRIVATE_NETWORKS=\(value)")
        }
    }

    @Test func invalidIntegrationBooleanFailsLikeTheOtherBooleans() throws {
        do {
            _ = try Config.load(environment: environment(["INTEGRATION_ALLOW_PRIVATE_NETWORKS": "bogus"]))
            Issue.record("expected loading the configuration to fail")
        } catch let error as ConfigError {
            // The same shape the other booleans throw, read through the shared `parseBoolean`.
            #expect(error == ConfigError.invalidValue(
                variable: "INTEGRATION_ALLOW_PRIVATE_NETWORKS",
                value: "bogus",
                reason: "expected a boolean (1/0, true/false, yes/no, on/off)"
            ))
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }
}
