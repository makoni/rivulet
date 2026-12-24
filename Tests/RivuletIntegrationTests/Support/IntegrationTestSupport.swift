import Foundation
import Testing
import RivuletCore

/// Runs `body` with an integration client started for this test and shuts it on both paths, so the
/// provider tests read the same shutdown rule `IntegrationHTTPClientTests` reads.
enum IntegrationTestSupport {
    /// Join tracked sends before tearing down their client and database, including on failure.
    static func withSends(_ dispatcher: IntegrationDispatcher, _ body: () async throws -> Void) async throws {
        do {
            try await body()
        } catch {
            await dispatcher.shutdown()
            throw error
        }
        await dispatcher.shutdown()
    }

    static func withClient(
        allowPrivateNetworks: Bool = true,
        resolver: any AddressResolver = SystemAddressResolver(),
        _ body: (IntegrationHTTPClient) async throws -> Void
    ) async throws {
        let client = IntegrationHTTPClient(allowPrivateNetworks: allowPrivateNetworks, resolver: resolver)
        do {
            try await body(client)
        } catch {
            // A shutdown that itself fails would hide the failure the test is reporting, so the error
            // here is deliberately dropped and the test's own failure is what propagates.
            try? await client.shutdown()
            throw error
        }
        try await client.shutdown()
    }
}
