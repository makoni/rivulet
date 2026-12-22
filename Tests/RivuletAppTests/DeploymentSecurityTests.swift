import Foundation
import Testing

@Suite struct DeploymentSecurityTests {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private func read(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func containerRunsAsAnUnprivilegedUserBehindLoopback() throws {
        let image = try read("Dockerfile")
        #expect(image.contains("COPY --chmod=0755 rivulet /rivulet"))
        #expect(image.contains("USER 10001:10001"))
        let compose = try read("deploy/compose.yml")
        #expect(compose.contains("\"127.0.0.1:8080:8080\""))
        #expect(compose.contains("no-new-privileges:true"))
        #expect(compose.contains("cap_drop: [ALL]"))
    }

    @Test func serviceAndProxyKeepPrivateDataLocal() throws {
        let unit = try read("deploy/rivulet.service")
        for setting in ["User=rivulet", "Group=rivulet", "UMask=0077", "NoNewPrivileges=yes",
            "StateDirectoryMode=0700", "ProtectSystem=strict", "PrivateTmp=yes",
            "CapabilityBoundingSet=", "InaccessiblePaths=-/var/backups/rivulet"] {
            #expect(unit.split(separator: "\n").contains(Substring(setting)))
        }
        let proxy = try read("deploy/nginx-rivulet.conf")
        for directive in ["proxy_pass http://127.0.0.1:8080/;", "proxy_cache off;",
            "access_log off;", "proxy_set_header Cookie \"\";", "proxy_hide_header Set-Cookie;",
            "proxy_set_header X-Forwarded-For $remote_addr;", "proxy_set_header Forwarded \"\";"] {
            #expect(proxy.contains(directive))
        }
    }

    @Test func privilegedScriptsStartWithAKnownSearchPath() throws {
        for path in ["deploy/install.sh", "deploy/rivulet-ctl"] {
            let lines = try read(path).split(separator: "\n").filter { !$0.hasPrefix("#") }
            #expect(lines.prefix(3).contains("export PATH=/usr/sbin:/usr/bin:/sbin:/bin"))
        }
    }

    @Test func workflowsPinActionsAndLimitTheWriteTokenToPublication() throws {
        for name in ["ci", "release"] {
            let workflow = try read(".github/workflows/\(name).yml")
            #expect(workflow.contains("contents: read"))
            #expect(workflow.contains("persist-credentials: false"))
            let steps = workflow.split(separator: "\n").filter { $0.contains("uses: actions/") }
            #expect(!steps.isEmpty)
            for line in steps {
                let ref = try #require(line.split(separator: "@").last?.split(separator: " ").first)
                #expect(ref.count == 40 && ref.allSatisfy(\.isHexDigit))
            }
            let parts = workflow.components(separatedBy: "  publish:\n")
            #expect(!parts[0].contains("contents: write"))
            if name == "release" {
                #expect(parts.count == 2)
                #expect(parts.last?.contains("contents: write") == true)
                #expect(workflow.contains("--verify-tag"))
                #expect(workflow.contains("sha256sum"))
                #expect(workflow.contains("swift:6.4.4-noble@sha256:"))
            } else {
                #expect(workflow.contains("swift build --force-resolved-versions"))
                #expect(workflow.contains("swift test --force-resolved-versions"))
            }
        }
    }
}
