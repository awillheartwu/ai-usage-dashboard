import CryptoKit
import Foundation

public enum RemoteAuthMode: String, Codable, Sendable, CaseIterable, Identifiable {
  case key = "key"
  case password = "password"

  public var id: Self { self }

  public var label: String {
    switch self {
    case .key: "SSH 密钥 / 免密（推荐）"
    case .password: "SSH 密码（钥匙串保存）"
    }
  }
}

public struct RemoteHostConfig: Codable, Sendable, Identifiable, Equatable {
  public var id: String
  public var name: String
  public var sshTarget: String
  public var enabled: Bool
  public var intervalMinutes: Int
  public var defaultAgyAccount: String?
  public var authMode: RemoteAuthMode

  enum CodingKeys: String, CodingKey {
    case id, name, sshTarget, enabled, intervalMinutes, defaultAgyAccount, authMode
  }

  public init(
    id: String = UUID().uuidString,
    name: String,
    sshTarget: String,
    enabled: Bool = true,
    intervalMinutes: Int = 5,
    defaultAgyAccount: String? = nil,
    authMode: RemoteAuthMode = .key
  ) {
    self.id = id
    self.name = name
    self.sshTarget = sshTarget
    self.enabled = enabled
    self.intervalMinutes = min(60, max(2, intervalMinutes))
    self.defaultAgyAccount = defaultAgyAccount
    self.authMode = authMode
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    name = try c.decode(String.self, forKey: .name)
    sshTarget = try c.decode(String.self, forKey: .sshTarget)
    enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    intervalMinutes = min(60, max(2, try c.decodeIfPresent(Int.self, forKey: .intervalMinutes) ?? 5))
    defaultAgyAccount = try c.decodeIfPresent(String.self, forKey: .defaultAgyAccount)
    authMode = try c.decodeIfPresent(RemoteAuthMode.self, forKey: .authMode) ?? .key
  }

  public static func validTarget(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 128, !trimmed.hasPrefix("-") else { return nil }
    guard trimmed.range(of: #"^[A-Za-z0-9._-]+(@[A-Za-z0-9._-]+)?$"#, options: .regularExpression) != nil
    else { return nil }
    return trimmed
  }

  public static func validName(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 48 else { return nil }
    guard trimmed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
      return nil
    }
    return trimmed
  }

  public static func safeDirectoryName(for id: String) -> String {
    let digest = SHA256.hash(data: Data(id.utf8))
    return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
  }
}

public struct RemoteScanSource: Sendable, Equatable {
  public var host: String
  public var home: URL
  public var defaultAgyAccount: String?

  public init(host: String, home: URL, defaultAgyAccount: String? = nil) {
    self.host = host
    self.home = home
    self.defaultAgyAccount = defaultAgyAccount
  }
}

public struct RemoteSyncStatus: Sendable, Equatable {
  public var hostId: String
  public var syncedAt: Date
  public var ok: Bool
  public var offline: Bool
  public var fileCount: Int
  public var message: String

  public init(
    hostId: String,
    syncedAt: Date = Date(),
    ok: Bool,
    offline: Bool = false,
    fileCount: Int = 0,
    message: String
  ) {
    self.hostId = hostId
    self.syncedAt = syncedAt
    self.ok = ok
    self.offline = offline
    self.fileCount = fileCount
    self.message = message
  }
}

public enum RemoteSync {
  /// Strict read-only whitelist: Codex and Claude Code session JSONLs, Antigravity SQLite DBs (+WAL/SHM),
  /// and T3 ACP auth logs for attribution. Explicitly excludes all credentials, tokens, and symlinks.
  public static let includeArguments: [String] = [
    "--include=/.claude/",
    "--include=/.claude/projects/",
    "--include=/.claude/projects/*.jsonl",
    "--include=/.claude/projects/**/",
    "--include=/.claude/projects/**/*.jsonl",
    "--include=/.codex/",
    "--include=/.codex/sessions/",
    "--include=/.codex/sessions/*.jsonl",
    "--include=/.codex/sessions/**/",
    "--include=/.codex/sessions/**/*.jsonl",
    "--include=/.codex/archived_sessions/",
    "--include=/.codex/archived_sessions/*.jsonl",
    "--include=/.codex/archived_sessions/**/",
    "--include=/.codex/archived_sessions/**/*.jsonl",
    "--include=/.gemini/",
    "--include=/.gemini/antigravity/",
    "--include=/.gemini/antigravity/conversations/",
    "--include=/.gemini/antigravity/conversations/*.db",
    "--include=/.gemini/antigravity/conversations/*.db-wal",
    "--include=/.gemini/antigravity/conversations/*.db-shm",
    "--include=/.gemini/antigravity-cli/",
    "--include=/.gemini/antigravity-cli/conversations/",
    "--include=/.gemini/antigravity-cli/conversations/*.db",
    "--include=/.gemini/antigravity-cli/conversations/*.db-wal",
    "--include=/.gemini/antigravity-cli/conversations/*.db-shm",
    "--include=/.t3/",
    "--include=/.t3/userdata/",
    "--include=/.t3/userdata/providers/",
    "--include=/.t3/userdata/providers/antigravity/",
    "--include=/.t3/userdata/providers/antigravity/*/",
    "--include=/.t3/userdata/providers/antigravity/*/antigravity-acp/",
    "--include=/.t3/userdata/providers/antigravity/*/antigravity-acp/conversations/",
    "--include=/.t3/userdata/providers/antigravity/*/antigravity-acp/conversations/*.db",
    "--include=/.t3/userdata/providers/antigravity/*/antigravity-acp/conversations/*.db-wal",
    "--include=/.t3/userdata/providers/antigravity/*/antigravity-acp/conversations/*.db-shm",
    "--include=/.t3/userdata/providers/antigravity/*/antigravity-acp/log/",
    "--include=/.t3/userdata/providers/antigravity/*/antigravity-acp/log/*.log",
    "--exclude=*",
  ]

  public static func mirrorHome(baseDirectory: URL, hostId: String) -> URL {
    baseDirectory
      .appendingPathComponent("remotes", isDirectory: true)
      .appendingPathComponent(RemoteHostConfig.safeDirectoryName(for: hostId), isDirectory: true)
      .appendingPathComponent("home", isDirectory: true)
  }

  public static func removeMirror(baseDirectory: URL, hostId: String) {
    let dir = baseDirectory
      .appendingPathComponent("remotes", isDirectory: true)
      .appendingPathComponent(RemoteHostConfig.safeDirectoryName(for: hostId), isDirectory: true)
    try? FileManager.default.removeItem(at: dir)
  }

  public static func countSessionFiles(in mirrorHome: URL) -> Int {
    let fm = FileManager.default
    let roots = [
      ".codex/sessions", ".codex/archived_sessions", ".claude/projects",
      ".gemini/antigravity/conversations", ".gemini/antigravity-cli/conversations",
    ].map { mirrorHome.appendingPathComponent($0) }
    let profiles = mirrorHome.appendingPathComponent(".t3/userdata/providers/antigravity")
    let acp = ((try? fm.contentsOfDirectory(at: profiles, includingPropertiesForKeys: nil)) ?? [])
      .map { $0.appendingPathComponent("antigravity-acp/conversations") }
    var count = 0
    for root in roots + acp where fm.fileExists(atPath: root.path) {
      guard let it = fm.enumerator(
        at: root, includingPropertiesForKeys: [.isRegularFileKey],
        options: [.skipsHiddenFiles, .skipsPackageDescendants])
      else { continue }
      for case let url as URL in it {
        let ext = url.pathExtension
        if (ext == "jsonl" || (ext == "db" && !root.path.hasSuffix("/.claude/projects"))),
          (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        {
          count += 1
        }
      }
    }
    return count
  }

  /// Creates an ephemeral 0700 directory containing a 0600 secret file and a 0700 askpass script
  /// so OpenSSH reads the password via SSH_ASKPASS without exposing it in CLI args or shell text.
  private final class EphemeralAskPass {
    let dir: URL
    let script: URL
    private let observer: NSObjectProtocol

    init(password: String) throws {
      let fm = FileManager.default
      let tmp = fm.temporaryDirectory.appendingPathComponent("aiusage-askpass-" + UUID().uuidString)
      try fm.createDirectory(
        at: tmp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      dir = tmp
      observer = NotificationCenter.default.addObserver(
        forName: Notification.Name("NSApplicationWillTerminateNotification"), object: nil, queue: nil
      ) { _ in try? FileManager.default.removeItem(at: tmp) }
      let secretFile = tmp.appendingPathComponent("secret")
      let scriptFile = tmp.appendingPathComponent("askpass.sh")
      guard fm.createFile(
        atPath: secretFile.path, contents: Data(password.utf8), attributes: [.posixPermissions: 0o600])
      else {
        try? fm.removeItem(at: tmp)
        throw CocoaError(.fileWriteNoPermission)
      }
      let body = "#!/bin/sh\n/bin/cat '\(secretFile.path)'\n"
      guard fm.createFile(
        atPath: scriptFile.path, contents: Data(body.utf8), attributes: [.posixPermissions: 0o700])
      else {
        try? fm.removeItem(at: tmp)
        throw CocoaError(.fileWriteNoPermission)
      }
      script = scriptFile
    }

    var environment: [String: String] {
      var env = ProcessInfo.processInfo.environment
      env["SSH_ASKPASS"] = script.path
      env["SSH_ASKPASS_REQUIRE"] = "force"
      env["DISPLAY"] = "none"
      return env
    }

    func cleanup() {
      NotificationCenter.default.removeObserver(observer)
      try? FileManager.default.removeItem(at: dir)
    }

    deinit {
      cleanup()
    }
  }

  private static func sshOptions(authMode: RemoteAuthMode) -> [String] {
    switch authMode {
    case .key:
      return ["-o", "BatchMode=yes", "-o", "ConnectTimeout=8"]
    case .password:
      return [
        "-o", "BatchMode=no",
        "-o", "PubkeyAuthentication=no",
        "-o", "PreferredAuthentications=password,keyboard-interactive",
        "-o", "NumberOfPasswordPrompts=1",
        "-o", "ConnectTimeout=8",
      ]
    }
  }

  private static func classifySSHFailure(
    host: RemoteHostConfig,
    exitCode: Int32,
    stderr: String,
    fileCount: Int
  ) -> RemoteSyncStatus {
    let lower = stderr.lowercased()
    if lower.contains("host key verification failed") {
      return RemoteSyncStatus(
        hostId: host.id, ok: false, offline: false, fileCount: fileCount,
        message: "SSH 主机指纹未确认，请先在终端 ssh \(host.sshTarget) 确认一次")
    }
    if lower.contains("permission denied") || lower.contains("publickey")
      || lower.contains("authentication failed")
    {
      let msg = host.authMode == .password
        ? "SSH 密码认证失败，请检查密码或远端是否允许密码登录"
        : "SSH 免密认证失败：可点击「编辑」切换为密码认证，或在终端配置免密登录"
      return RemoteSyncStatus(
        hostId: host.id, ok: false, offline: false, fileCount: fileCount, message: msg)
    }
    if lower.contains("rsync: command not found") || lower.contains("rsync: not found") {
      return RemoteSyncStatus(
        hostId: host.id, ok: false, offline: false, fileCount: fileCount,
        message: "远端未安装 rsync")
    }
    if [12, 30, 35, 255].contains(exitCode)
      || lower.contains("timed out") || lower.contains("connection refused")
      || lower.contains("no route to host") || lower.contains("could not resolve")
      || lower.contains("network is unreachable") || lower.contains("connection closed")
    {
      return RemoteSyncStatus(
        hostId: host.id, ok: false, offline: true, fileCount: fileCount,
        message: "远端离线或网络不可达，已保留本地历史")
    }
    return RemoteSyncStatus(
      hostId: host.id, ok: false, offline: false, fileCount: fileCount,
      message: "同步失败（退出码 \(exitCode)）")
  }

  public static func testConnection(
    host: RemoteHostConfig,
    password: String? = nil,
    sshExecutable: URL = URL(fileURLWithPath: "/usr/bin/ssh"),
    timeout: TimeInterval = 15
  ) async -> RemoteSyncStatus {
    guard let target = RemoteHostConfig.validTarget(host.sshTarget) else {
      return RemoteSyncStatus(
        hostId: host.id, ok: false, offline: false, fileCount: 0,
        message: "SSH 目标格式无效（请使用 ~/.ssh/config 别名或 user@host）")
    }
    var askPass: EphemeralAskPass? = nil
    if host.authMode == .password {
      guard let pw = password, !pw.isEmpty else {
        return RemoteSyncStatus(
          hostId: host.id, ok: false, offline: false, fileCount: 0,
          message: "请输入或先保存 SSH 密码")
      }
      do {
        askPass = try EphemeralAskPass(password: pw)
      } catch {
        return RemoteSyncStatus(
          hostId: host.id, ok: false, offline: false, fileCount: 0,
          message: "无法创建临时认证辅助文件")
      }
    }
    defer { askPass?.cleanup() }

    let args = sshOptions(authMode: host.authMode) + [
      "--", target,
      "command -v rsync >/dev/null 2>&1 && echo AIUSAGE_RSYNC_OK || echo AIUSAGE_NO_RSYNC",
    ]
    let outcome = await runProcess(
      executable: sshExecutable,
      arguments: args,
      environment: askPass?.environment,
      captureStdout: true,
      timeout: timeout)
    if outcome.timedOut {
      return RemoteSyncStatus(
        hostId: host.id, ok: false, offline: true, fileCount: 0,
        message: "连接超时（远端可能离线或地址不可达）")
    }
    if outcome.exitCode == 0 {
      if outcome.stdout.contains("AIUSAGE_RSYNC_OK") {
        return RemoteSyncStatus(
          hostId: host.id, ok: true, offline: false, fileCount: 0,
          message: "SSH 连接成功，远端 rsync 已就绪")
      }
      if outcome.stdout.contains("AIUSAGE_NO_RSYNC") {
        return RemoteSyncStatus(
          hostId: host.id, ok: false, offline: false, fileCount: 0,
          message: "SSH 已连通，但远端未安装 rsync（请先在远端安装 rsync）")
      }
      return RemoteSyncStatus(
        hostId: host.id, ok: true, offline: false, fileCount: 0,
        message: "SSH 连接成功")
    }
    return classifySSHFailure(
      host: host, exitCode: outcome.exitCode, stderr: outcome.stderr, fileCount: 0)
  }

  public static func sync(
    host: RemoteHostConfig,
    baseDirectory: URL,
    password: String? = nil,
    rsyncExecutable: URL = URL(fileURLWithPath: "/usr/bin/rsync"),
    sshExecutable: URL = URL(fileURLWithPath: "/usr/bin/ssh"),
    sourceOverride: String? = nil,
    timeout: TimeInterval = 45
  ) async -> RemoteSyncStatus {
    let mirror = mirrorHome(baseDirectory: baseDirectory, hostId: host.id)
    let existingCount = countSessionFiles(in: mirror)
    let source: String
    var askPass: EphemeralAskPass? = nil
    if let sourceOverride {
      source = sourceOverride
    } else {
      guard let target = RemoteHostConfig.validTarget(host.sshTarget) else {
        return RemoteSyncStatus(
          hostId: host.id, ok: false, offline: false, fileCount: existingCount,
          message: "SSH 目标格式无效（请使用 ~/.ssh/config 别名或 user@host）")
      }
      if host.authMode == .password {
        guard let pw = password, !pw.isEmpty else {
          return RemoteSyncStatus(
            hostId: host.id, ok: false, offline: false, fileCount: existingCount,
            message: "尚未保存 SSH 密码，请在「编辑」中输入密码")
        }
        do {
          askPass = try EphemeralAskPass(password: pw)
        } catch {
          return RemoteSyncStatus(
            hostId: host.id, ok: false, offline: false, fileCount: existingCount,
            message: "无法创建临时认证辅助文件")
        }
      }
      source = "\(target):./"
    }
    defer { askPass?.cleanup() }

    do {
      try FileManager.default.createDirectory(
        at: mirror, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    } catch {
      return RemoteSyncStatus(
        hostId: host.id, ok: false, offline: false, fileCount: existingCount,
        message: "无法创建本地同步目录")
    }

    var args = ["-rtz", "--prune-empty-dirs", "--max-size=64m", "--timeout=20"]
    if sourceOverride == nil {
      let sshCmd = ([sshExecutable.path] + sshOptions(authMode: host.authMode)).joined(separator: " ")
      args += ["-e", sshCmd]
    }
    args += includeArguments
    args += [source, mirror.path + "/"]

    let outcome = await runProcess(
      executable: rsyncExecutable,
      arguments: args,
      environment: askPass?.environment,
      captureStdout: false,
      timeout: timeout)
    let count = countSessionFiles(in: mirror)
    if outcome.timedOut {
      return RemoteSyncStatus(
        hostId: host.id, ok: false, offline: true, fileCount: count,
        message: "连接超时（远端可能离线）")
    }
    if outcome.cancelled {
      return RemoteSyncStatus(
        hostId: host.id, ok: false, offline: false, fileCount: count,
        message: "同步已取消")
    }
    let stderr = outcome.stderr.lowercased()
    if outcome.exitCode == 0 || outcome.exitCode == 24 {
      return RemoteSyncStatus(
        hostId: host.id, ok: true, offline: false, fileCount: count,
        message: count > 0 ? "已同步 \(count) 个会话文件" : "连接正常，远端暂无会话文件")
    }
    if outcome.exitCode == 23, !stderr.contains("permission denied"),
      !stderr.contains("connection"), !stderr.contains("could not resolve"),
      !stderr.contains("host key verification")
    {
      return RemoteSyncStatus(
        hostId: host.id, ok: true, offline: false, fileCount: count,
        message: count > 0 ? "已同步 \(count) 个会话文件（部分变化文件将在下次重试）" : "连接正常，远端暂无可读会话")
    }
    return classifySSHFailure(
      host: host, exitCode: outcome.exitCode, stderr: outcome.stderr, fileCount: count)
  }

  private struct ProcessOutcome: Sendable {
    var exitCode: Int32
    var stdout: String
    var stderr: String
    var timedOut: Bool
    var cancelled: Bool
  }

  private static func runProcess(
    executable: URL,
    arguments: [String],
    environment: [String: String]? = nil,
    captureStdout: Bool = false,
    timeout: TimeInterval
  ) async -> ProcessOutcome {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .utility).async {
        let proc = Process()
        proc.executableURL = executable
        proc.arguments = arguments
        if let environment { proc.environment = environment }
        proc.standardInput = FileHandle.nullDevice
        let outPipe = captureStdout ? Pipe() : nil
        proc.standardOutput = outPipe ?? FileHandle.nullDevice
        let errPipe = Pipe()
        proc.standardError = errPipe

        final class ProcessCaptureState: @unchecked Sendable {
          private let lock = NSLock()
          private var finished = false
          private var timedOut = false
          private var stdoutData = Data()
          private var stderrData = Data()

          func appendStdout(_ chunk: Data, limit: Int = 8_192) {
            lock.lock()
            if stdoutData.count < limit {
              stdoutData.append(chunk.prefix(limit - stdoutData.count))
            }
            lock.unlock()
          }

          func appendStderr(_ chunk: Data, limit: Int = 16_384) {
            lock.lock()
            if stderrData.count < limit {
              stderrData.append(chunk.prefix(limit - stderrData.count))
            }
            lock.unlock()
          }

          func markTimedOutIfNotFinished() -> Bool {
            lock.lock()
            let shouldKill = !finished
            if shouldKill { timedOut = true }
            lock.unlock()
            return shouldKill
          }

          func markFinishedAndReadTimedOut() -> Bool {
            lock.lock()
            finished = true
            let result = timedOut
            lock.unlock()
            return result
          }

          func readOutputs() -> (stdout: String, stderr: String) {
            lock.lock()
            let out = String(decoding: stdoutData, as: UTF8.self)
            let err = String(decoding: stderrData, as: UTF8.self)
            lock.unlock()
            return (out, err)
          }
        }

        let state = ProcessCaptureState()

        let readGroup = DispatchGroup()
        if let outPipe {
          readGroup.enter()
          DispatchQueue.global(qos: .utility).async {
            let fh = outPipe.fileHandleForReading
            while true {
              let chunk = fh.availableData
              if chunk.isEmpty { break }
              state.appendStdout(chunk)
            }
            readGroup.leave()
          }
        }
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
          let fh = errPipe.fileHandleForReading
          while true {
            let chunk = fh.availableData
            if chunk.isEmpty { break }
            state.appendStderr(chunk)
          }
          readGroup.leave()
        }

        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler {
          if state.markTimedOutIfNotFinished(), proc.isRunning {
            proc.terminate()
          }
        }

        do {
          try proc.run()
        } catch {
          timer.cancel()
          try? outPipe?.fileHandleForWriting.close()
          try? outPipe?.fileHandleForReading.close()
          try? errPipe.fileHandleForWriting.close()
          try? errPipe.fileHandleForReading.close()
          continuation.resume(
            returning: ProcessOutcome(
              exitCode: -1, stdout: "", stderr: error.localizedDescription,
              timedOut: false, cancelled: false))
          return
        }
        timer.resume()
        proc.waitUntilExit()
        let wasTimedOut = state.markFinishedAndReadTimedOut()
        timer.cancel()
        try? outPipe?.fileHandleForWriting.close()
        try? errPipe.fileHandleForWriting.close()
        _ = readGroup.wait(timeout: .now() + 2)
        try? outPipe?.fileHandleForReading.close()
        try? errPipe.fileHandleForReading.close()
        let outputs = state.readOutputs()
        continuation.resume(
          returning: ProcessOutcome(
            exitCode: proc.terminationStatus,
            stdout: outputs.stdout,
            stderr: outputs.stderr,
            timedOut: wasTimedOut,
            cancelled: Task.isCancelled))
      }
    }
  }
}
