import Foundation
import Testing
@testable import UsageCore

@Test func remoteHostConfigValidatesTargetAndNameStrictly() {
  #expect(RemoteHostConfig.validTarget("wsl") == "wsl")
  #expect(RemoteHostConfig.validTarget("dev@192.0.2.10") == "dev@192.0.2.10")
  #expect(RemoteHostConfig.validTarget("dev_1@box-01.ts.net") == "dev_1@box-01.ts.net")
  #expect(RemoteHostConfig.validTarget("-oProxyCommand=id") == nil)
  #expect(RemoteHostConfig.validTarget("wsl;rm -rf /") == nil)
  #expect(RemoteHostConfig.validTarget("wsl extra") == nil)
  #expect(RemoteHostConfig.validTarget("wsl:/etc/passwd") == nil)
  #expect(RemoteHostConfig.validTarget("") == nil)

  #expect(RemoteHostConfig.validName("  Remote WSL  ") == "Remote WSL")
  #expect(RemoteHostConfig.validName("") == nil)
  #expect(RemoteHostConfig.validName("bad\nname") == nil)
}

@Test func remoteSyncCopiesOnlyWhitelistedLogsAndNeverCopiesSecretsOrSymlinks() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent("aiusage-remote-sync-" + UUID().uuidString)
  defer { try? fm.removeItem(at: root) }

  let src = root.appendingPathComponent("remote-home")
  let base = root.appendingPathComponent("app-data")
  let codexNested = src.appendingPathComponent(".codex/sessions/2026/12/22")
  let codexArchived = src.appendingPathComponent(".codex/archived_sessions")
  let agyConv = src.appendingPathComponent(".gemini/antigravity/conversations")
  let t3Acp = src.appendingPathComponent(".t3/userdata/providers/antigravity/abc123/antigravity-acp")
  let sshDir = src.appendingPathComponent(".ssh")
  for dir in [
    codexNested, codexArchived, agyConv,
    t3Acp.appendingPathComponent("conversations"),
    t3Acp.appendingPathComponent("log"),
    sshDir,
  ] {
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
  }

  let sampleJsonl = """
    {"timestamp":"2026-12-22T10:00:00Z","type":"session_meta","payload":{"id":"remote-sess-1"}}
    {"timestamp":"2026-12-22T10:00:01Z","type":"turn_context","payload":{"model":"gpt-5.4"}}
    {"timestamp":"2026-12-22T10:00:02Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":1200,"cached_input_tokens":400,"output_tokens":300}}}}
    """
  try Data(sampleJsonl.utf8).write(to: codexNested.appendingPathComponent("r1.jsonl"))
  try Data(sampleJsonl.utf8).write(to: codexArchived.appendingPathComponent("r2.jsonl"))
  try Data("SECRET_AUTH".utf8).write(to: src.appendingPathComponent(".codex/auth.json"))
  try Data("SECRET_KEY".utf8).write(to: sshDir.appendingPathComponent("id_rsa"))
  try Data("SECRET_SYS".utf8).write(
    to: src.appendingPathComponent(".gemini/jetski-standalone-oauth-token"))
  try Data("SECRET_T3".utf8).write(to: t3Acp.appendingPathComponent("antigravity-oauth-token"))
  try Data("db-stub".utf8).write(to: agyConv.appendingPathComponent("a1.db"))
  try Data("wal-stub".utf8).write(to: agyConv.appendingPathComponent("a1.db-wal"))
  try Data("t3-db".utf8).write(
    to: t3Acp.appendingPathComponent("conversations/11111111-1111-4111-8111-111111111111.db"))
  try Data("applyAuthResult: email=remote@example.org\n11111111-1111-4111-8111-111111111111\n".utf8)
    .write(to: t3Acp.appendingPathComponent("log/acp.log"))
  try fm.createSymbolicLink(
    at: codexNested.appendingPathComponent("symlink.jsonl"),
    withDestinationURL: sshDir.appendingPathComponent("id_rsa"))

  let host = RemoteHostConfig(id: "wsl-test", name: "Remote WSL", sshTarget: "wsl")
  let status = await RemoteSync.sync(
    host: host, baseDirectory: base, sourceOverride: src.path + "/")

  #expect(status.ok == true)
  #expect(status.offline == false)
  #expect(status.fileCount == 4)

  let mirror = RemoteSync.mirrorHome(baseDirectory: base, hostId: host.id)
  #expect(fm.fileExists(atPath: mirror.appendingPathComponent(".codex/sessions/2026/12/22/r1.jsonl").path))
  #expect(fm.fileExists(atPath: mirror.appendingPathComponent(".codex/archived_sessions/r2.jsonl").path))
  #expect(fm.fileExists(atPath: mirror.appendingPathComponent(".gemini/antigravity/conversations/a1.db").path))
  #expect(fm.fileExists(atPath: mirror.appendingPathComponent(".gemini/antigravity/conversations/a1.db-wal").path))
  #expect(
    fm.fileExists(
      atPath: mirror.appendingPathComponent(
        ".t3/userdata/providers/antigravity/abc123/antigravity-acp/log/acp.log").path))

  // Zero credentials or symlinks copied.
  #expect(!fm.fileExists(atPath: mirror.appendingPathComponent(".codex/auth.json").path))
  #expect(!fm.fileExists(atPath: mirror.appendingPathComponent(".ssh/id_rsa").path))
  #expect(!fm.fileExists(atPath: mirror.appendingPathComponent(".gemini/jetski-standalone-oauth-token").path))
  #expect(
    !fm.fileExists(
      atPath: mirror.appendingPathComponent(
        ".t3/userdata/providers/antigravity/abc123/antigravity-acp/antigravity-oauth-token").path))
  #expect(!fm.fileExists(atPath: mirror.appendingPathComponent(".codex/sessions/2026/12/22/symlink.jsonl").path))
}

@Test func storeScansRemoteHostTagsEventsAndFiltersRequestsByHost() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent("aiusage-remote-store-" + UUID().uuidString)
  defer { try? fm.removeItem(at: root) }

  let localHome = root.appendingPathComponent("local-home")
  let remoteHome = root.appendingPathComponent("remote-home")
  let dbDir = root.appendingPathComponent("db")
  try fm.createDirectory(
    at: localHome.appendingPathComponent(".codex/sessions"), withIntermediateDirectories: true)
  try fm.createDirectory(
    at: remoteHome.appendingPathComponent(".codex/sessions"), withIntermediateDirectories: true)

  let localJsonl = """
    {"timestamp":"2026-12-22T09:00:00Z","type":"session_meta","payload":{"id":"local-sess"}}
    {"timestamp":"2026-12-22T09:00:01Z","type":"turn_context","payload":{"model":"gpt-5.4"}}
    {"timestamp":"2026-12-22T09:00:02Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":500,"cached_input_tokens":100,"output_tokens":100},"last_token_usage":{"input_tokens":500,"cached_input_tokens":100,"output_tokens":100}}}}
    """ + "\n"
  let remoteJsonl = """
    {"timestamp":"2026-12-22T10:00:00Z","type":"session_meta","payload":{"id":"wsl-sess"}}
    {"timestamp":"2026-12-22T10:00:01Z","type":"turn_context","payload":{"model":"gpt-5.4"}}
    {"timestamp":"2026-12-22T10:00:02Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":900,"cached_input_tokens":300,"output_tokens":200},"last_token_usage":{"input_tokens":900,"cached_input_tokens":300,"output_tokens":200}}}}
    """ + "\n"
  try Data(localJsonl.utf8).write(
    to: localHome.appendingPathComponent(".codex/sessions/local.jsonl"))
  try Data(remoteJsonl.utf8).write(
    to: remoteHome.appendingPathComponent(".codex/sessions/wsl.jsonl"))

  let store = try Store(directory: dbDir)
  let scan = try await store.scan(
    home: localHome,
    remotes: [RemoteScanSource(host: "Remote WSL", home: remoteHome)])
  #expect(scan.changes == 2)

  let hosts = try await store.hosts(from: .distantPast, to: .distantFuture)
  #expect(hosts == ["Remote WSL"])

  let allPage = try await store.requestsPage(from: .distantPast, to: .distantFuture)
  #expect(allPage.totalCount == 2)

  let localPage = try await store.requestsPage(
    from: .distantPast, to: .distantFuture, host: Event.localHostFilter)
  #expect(localPage.totalCount == 1)
  #expect(localPage.items.first?.session == "local-sess")
  #expect(localPage.items.first?.host == nil)

  let remotePage = try await store.requestsPage(
    from: .distantPast, to: .distantFuture, host: "Remote WSL")
  #expect(remotePage.totalCount == 1)
  #expect(remotePage.items.first?.session == "wsl-sess")
  #expect(remotePage.items.first?.host == "Remote WSL")

  let localAnalytics = try await store.analytics(
    from: .distantPast, to: .distantFuture, range: .all, host: Event.localHostFilter)
  #expect(localAnalytics.summary.count == 1)
  #expect(localAnalytics.summary.input == 500)

  let remoteAnalytics = try await store.analytics(
    from: .distantPast, to: .distantFuture, range: .all, host: "Remote WSL")
  #expect(remoteAnalytics.summary.count == 1)
  #expect(remoteAnalytics.summary.input == 900)

  // Renaming the remote host automatically re-tags events on next scan.
  _ = try await store.scan(
    home: localHome,
    remotes: [RemoteScanSource(host: "Dev WSL", home: remoteHome)])
  let renamedHosts = try await store.hosts(from: .distantPast, to: .distantFuture)
  #expect(renamedHosts == ["Dev WSL"])
}

@Test func remotePasswordTestConnectionUsesAskPassNeverArgsAndCleansUpTempDir() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent("aiusage-askpass-test-" + UUID().uuidString)
  defer { try? fm.removeItem(at: root) }
  try fm.createDirectory(at: root, withIntermediateDirectories: true)

  let captureArgs = root.appendingPathComponent("args.txt")
  let captureSecret = root.appendingPathComponent("secret.txt")
  let captureAskpassPath = root.appendingPathComponent("askpass-path.txt")
  let mockSSH = root.appendingPathComponent("mock-ssh.sh")
  let script = """
    #!/bin/sh
    printf '%s\n' "$@" > '\(captureArgs.path)'
    printf '%s' "$SSH_ASKPASS" > '\(captureAskpassPath.path)'
    if [ "$SSH_ASKPASS_REQUIRE" = "force" ] && [ -x "$SSH_ASKPASS" ]; then
      "$SSH_ASKPASS" > '\(captureSecret.path)'
      echo "AIUSAGE_RSYNC_OK"
      exit 0
    fi
    echo "Permission denied (publickey,password)." >&2
    exit 255
    """
  try Data(script.utf8).write(to: mockSSH)
  try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: mockSSH.path)

  let host = RemoteHostConfig(
    id: "pw-host", name: "Password Box", sshTarget: "user@example-box", authMode: .password)
  let secret = "p@ss'with$quote\"&special!"
  let result = await RemoteSync.testConnection(
    host: host, password: secret, sshExecutable: mockSSH)

  #expect(result.ok == true)
  #expect(result.message.contains("rsync"))
  let passedArgs = try String(contentsOf: captureArgs, encoding: .utf8)
  #expect(!passedArgs.contains(secret))
  let readSecret = try String(contentsOf: captureSecret, encoding: .utf8)
  #expect(readSecret == secret)

  // Verify the temporary askpass script and directory were cleaned up immediately.
  let askpassPath = try String(contentsOf: captureAskpassPath, encoding: .utf8)
  #expect(!askpassPath.isEmpty)
  #expect(!fm.fileExists(atPath: askpassPath))
  #expect(!fm.fileExists(atPath: URL(fileURLWithPath: askpassPath).deletingLastPathComponent().path))
}

@Test func remoteAttributionUsesRemoteLogsWithoutLeakingLocalSystemToken() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent("aiusage-remote-attr-" + UUID().uuidString)
  defer { try? fm.removeItem(at: root) }

  let localHome = root.appendingPathComponent("local-home")
  let remoteHome = root.appendingPathComponent("remote-home")
  let localGemini = localHome.appendingPathComponent(".gemini")
  let remoteAcp = remoteHome.appendingPathComponent(
    ".t3/userdata/providers/antigravity/remoteprof/antigravity-acp")
  try fm.createDirectory(at: localGemini, withIntermediateDirectories: true)
  try fm.createDirectory(
    at: remoteAcp.appendingPathComponent("conversations"), withIntermediateDirectories: true)
  try fm.createDirectory(
    at: remoteAcp.appendingPathComponent("log"), withIntermediateDirectories: true)

  // Local Mac is logged into account A.
  try Data(#"{"id_token_email":"a@example.org"}"#.utf8).write(
    to: localGemini.appendingPathComponent("jetski-standalone-oauth-token"))

  let sLogged = "11111111-1111-4111-8111-111111111111"
  let sNoLog = "22222222-2222-4222-8222-222222222222"
  try Data().write(to: remoteAcp.appendingPathComponent("conversations/\(sLogged).db"))
  try Data().write(to: remoteAcp.appendingPathComponent("conversations/\(sNoLog).db"))
  try Data("applyAuthResult: email=b@example.org\n\(sLogged)\n".utf8).write(
    to: remoteAcp.appendingPathComponent("log/acp-1.log"))

  let configFile = root.appendingPathComponent("monitor.config.json")
  let configJSON = """
    {
      "antigravityAccounts": [
        {"id": "main", "label": "主号", "emailHash": "\(LocalConfig.digest("a@example.org"))"},
        {"id": "alt", "label": "小号", "emailHash": "\(LocalConfig.digest("b@example.org"))"}
      ]
    }
    """
  try Data(configJSON.utf8).write(to: configFile)

  let hints = try Attribution.hints(home: localHome, config: configFile, extraHomes: [remoteHome])
  #expect(hints[sLogged] == "小号")
  // Remote session without log evidence must NOT borrow local Mac's system token ("主号").
  #expect(hints[sNoLog] == nil)
}
