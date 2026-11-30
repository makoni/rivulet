import Testing
@testable import RivuletCore

/// The media proxy values read from the environment: the defaults and the validators are the
/// reference's, from `internal/config/options.go` at commit `c4d54f87`.
@Suite struct MediaProxyConfigTests {
    // MARK: - Helpers

    private func environment(_ overrides: [String: String] = [:]) -> [String: String] {
        var env = overrides
        env["DATABASE_URL"] = "/tmp/rivulet-test.db"
        return env
    }

    // MARK: - Defaults

    @Test func theDefaultsAreTheReferenceValues() throws {
        let options = try Config.load(environment: environment())

        #expect(options.mediaProxy.mode == .httpOnly)
        #expect(options.mediaProxy.customURL == nil)
        #expect(options.mediaProxy.resourceTypes == ["image"])
        #expect(options.mediaProxy.httpClientTimeout == .seconds(120))
        #expect(options.mediaProxy.privateKey.count == 16)
    }

    @Test func anUnsetKeyIsDrawnAtRandom() throws {
        // Two loads draw their own 16 bytes, so two runs give two different keys.
        let first = try Config.load(environment: environment())
        let second = try Config.load(environment: environment())

        #expect(first.mediaProxy.privateKey != second.mediaProxy.privateKey)
    }

    // MARK: - Values from the environment

    @Test func theValuesComeFromTheEnvironment() throws {
        let options = try Config.load(environment: environment([
            "MEDIA_PROXY_MODE": "all",
            "MEDIA_PROXY_CUSTOM_URL": "https://proxy-example/proxy",
            "MEDIA_PROXY_RESOURCE_TYPES": "image, audio,image,video",
            "MEDIA_PROXY_PRIVATE_KEY": "test",
            "MEDIA_PROXY_HTTP_CLIENT_TIMEOUT": "30",
        ]))

        #expect(options.mediaProxy.mode == .all)
        #expect(options.mediaProxy.customURL == "https://proxy-example/proxy")
        #expect(options.mediaProxy.resourceTypes == ["image", "audio", "video"])
        #expect(options.mediaProxy.privateKey == Array("test".utf8))
        #expect(options.mediaProxy.httpClientTimeout == .seconds(30))
    }

    // MARK: - Validators

    @Test func theModeIsAChoice() throws {
        #expect(try Config.load(environment: environment(["MEDIA_PROXY_MODE": "none"]))
            .mediaProxy.mode == .none)
        #expect(try Config.load(environment: environment(["MEDIA_PROXY_MODE": "http-only"]))
            .mediaProxy.mode == .httpOnly)

        #expect(throws: ConfigError.self) {
            try Config.load(environment: environment(["MEDIA_PROXY_MODE": "proxy"]))
        }
    }

    @Test func aResourceTypeOutsideTheThreeKindsIsRejected() {
        // Ported from Miniflux: the validator in internal/config/options.go
        // ("expected one of: image, video, audio").
        #expect(throws: ConfigError.self) {
            try Config.load(environment: environment(["MEDIA_PROXY_RESOURCE_TYPES": "image,pdf"]))
        }
    }

    @Test func aResourceListWithNoItemIsRejected() {
        // Ported from Miniflux: the validator in internal/config/options.go
        // ("at least one resource type is required").
        #expect(throws: ConfigError.self) {
            try Config.load(environment: environment(["MEDIA_PROXY_RESOURCE_TYPES": " , "]))
        }
    }

    @Test func anIncorrectCustomURLIsRejected() {
        // Ported from Miniflux TestMediaProxyWithIncorrectCustomMediaProxy.
        #expect(throws: ConfigError.self) {
            try Config.load(environment: environment(
                ["MEDIA_PROXY_CUSTOM_URL": "http://:8080example.com"]))
        }
    }

    @Test func theTimeoutIsAtLeastOneSecond() throws {
        #expect(throws: ConfigError.self) {
            try Config.load(environment: environment(["MEDIA_PROXY_HTTP_CLIENT_TIMEOUT": "0"]))
        }

        let options = try Config.load(environment: environment(["MEDIA_PROXY_HTTP_CLIENT_TIMEOUT": "1"]))
        #expect(options.mediaProxy.httpClientTimeout == .seconds(1))
    }
}
