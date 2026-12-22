import Darwin
import Foundation

public enum LiveQuotaError: Error, LocalizedError, Equatable, Sendable {
  case cliNotFound(String)
  case launchFailed(String)
  case timedOut(String)
  case notLoggedIn(String)
  case validationRequired(String)
  case unauthorized(String)
  case insufficientBalance(String)
  case rateLimited(String)
  case serviceUnavailable(String, status: Int)
  case httpStatus(String, code: Int)
  case network(String)
  case processFailed(String, code: Int32)
  case invalidResponse(String)
  case noQuota(String)
  case missingCredential(String)
  case responseTooLarge(String)
  case unsupportedProtocol(String)
  case rpcError(String, code: Int)
  case queryFailed(String)

  public var errorDescription: String? {
    switch self {
    case .cliNotFound(let provider):
      return "\(Self.label(provider)) 命令不存在或不可执行"
    case .launchFailed(let provider):
      return "\(Self.label(provider)) 启动失败"
    case .timedOut(let provider):
      return "\(Self.label(provider)) 额度查询超时"
    case .notLoggedIn(let provider):
      return "\(Self.label(provider)) 未登录，请先在本机完成登录"
    case .validationRequired(let provider):
      return "\(Self.label(provider)) 需要账号验证，请完成验证后重试"
    case .unauthorized(let provider):
      return "\(Self.label(provider)) 授权失败，请检查凭据"
    case .insufficientBalance(let provider):
      return "\(Self.label(provider)) 余额不足"
    case .rateLimited(let provider):
      return "\(Self.label(provider)) 查询被限流，请稍后再试"
    case .serviceUnavailable(let provider, let status):
      return "\(Self.label(provider)) 服务暂时不可用（HTTP \(status)）"
    case .httpStatus(let provider, let code):
      return "\(Self.label(provider)) 返回 HTTP \(code)"
    case .network(let provider):
      return "无法连接 \(Self.label(provider)) 服务，请检查网络"
    case .processFailed(let provider, let code):
      return "\(Self.label(provider)) 额度查询失败（退出码 \(code)）"
    case .invalidResponse(let provider):
      return "\(Self.label(provider)) 返回了无法识别的数据"
    case .noQuota(let provider):
      return "\(Self.label(provider)) 没有返回可用额度"
    case .missingCredential(let provider):
      return "未配置 \(Self.label(provider)) API Key"
    case .responseTooLarge(let provider):
      return "\(Self.label(provider)) 返回的数据过大"
    case .unsupportedProtocol(let provider):
      return "\(Self.label(provider)) 协议不兼容，请更新本机 CLI"
    case .rpcError(let provider, let code):
      return "\(Self.label(provider)) 额度查询失败（错误码 \(code)）"
    case .queryFailed(let provider):
      return "\(Self.label(provider)) 额度查询失败"
    }
  }

  private static func label(_ provider: String) -> String {
    switch provider {
    case "codex": return "Codex"
    case "agy": return "agy"
    case "deepseek": return "DeepSeek"
    default: return provider
    }
  }
}

public enum LiveQuota {
  public static func codex() async throws -> Quota {
    guard let executable = LiveQuotaExecutableResolver.resolve("codex") else {
      throw LiveQuotaError.cliNotFound("codex")
    }
    return try await codex(executable: executable)
  }

  public static func agy() async throws -> Quota {
    guard let executable = LiveQuotaExecutableResolver.resolve("agy") else {
      throw LiveQuotaError.cliNotFound("agy")
    }
    return try await agy(executable: executable)
  }

  public static func deepSeek(key: String) async throws -> Quota {
    try await deepSeek(
      key: key,
      timeout: 15,
      transport: LiveQuotaDeepSeek.defaultTransport
    )
  }

  static func codex(executable: URL, timeout: TimeInterval = 30) async throws -> Quota {
    try Task.checkCancellation()
    let child = LiveQuotaSubprocess(
      provider: "codex",
      executable: executable,
      arguments: ["app-server"],
      maxOutputBytes: 2 * 1024 * 1024
    )
    try child.start()
    defer { child.shutdown() }
    let deadline = ContinuousClock.now + .seconds(max(0, timeout))
    do {
      return try await withTaskCancellationHandler {
        try await runCodexExchange(child: child, deadline: deadline)
      } onCancel: {
        child.abort()
      }
    } catch {
      if Task.isCancelled { throw CancellationError() }
      throw error
    }
  }

  static func agy(executable: URL, timeout: TimeInterval = 25, isolatedHome: URL? = nil) async throws -> Quota {
    try Task.checkCancellation()
    let child = LiveQuotaSubprocess(
      provider: "agy",
      executable: executable,
      arguments: (isolatedHome.map { ["--log-file", $0.appendingPathComponent("usage.log").path] } ?? []) + ["usage", "--json"],
      isolatedHome: isolatedHome,
      maxOutputBytes: 2 * 1024 * 1024
    )
    try child.start()
    defer { child.shutdown() }
    let deadline = ContinuousClock.now + .seconds(max(0, timeout))
    do {
      return try await withTaskCancellationHandler {
        var output = Data()
        while true {
          try Task.checkCancellation()
          guard let line = try await child.nextLine(until: deadline) else { break }
          if !output.isEmpty { output.append(0x0A) }
          output.append(line)
          if output.count > 2 * 1024 * 1024 {
            throw LiveQuotaError.responseTooLarge("agy")
          }
        }
        let status = try await child.waitUntilExit(until: deadline)
        let text = String(decoding: output, as: UTF8.self)
        if status != 0 {
          if LiveQuotaSupport.containsValidationRequired(text)
            || LiveQuotaSupport.containsValidationRequired(child.stderrText())
          {
            throw LiveQuotaError.validationRequired("agy")
          }
          throw LiveQuotaError.processFailed("agy", code: status)
        }
        do {
          return try LiveQuotaAgyParser.parse(text)
        } catch {
          if LiveQuotaSupport.containsValidationRequired(text)
            || LiveQuotaSupport.containsValidationRequired(child.stderrText())
          {
            throw LiveQuotaError.validationRequired("agy")
          }
          throw error
        }
      } onCancel: {
        child.abort()
      }
    } catch {
      if Task.isCancelled { throw CancellationError() }
      throw error
    }
  }

  static func deepSeek(
    key: String,
    timeout: TimeInterval = 15,
    transport: @escaping LiveQuotaHTTPTransport
  ) async throws -> Quota {
    try Task.checkCancellation()
    let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedKey.isEmpty else {
      throw LiveQuotaError.missingCredential("deepseek")
    }
    let request = LiveQuotaHTTPRequest(
      url: URL(string: "https://api.deepseek.com/user/balance")!,
      method: "GET",
      headers: [
        "Authorization": "Bearer \(trimmedKey)",
        "Accept": "application/json",
      ],
      timeout: max(0.1, timeout)
    )
    let response: LiveQuotaHTTPResponse
    do {
      response = try await transport(request)
    } catch let error as LiveQuotaError {
      throw error
    } catch let error as URLError {
      if error.code == .cancelled { throw CancellationError() }
      if error.code == .timedOut { throw LiveQuotaError.timedOut("deepseek") }
      throw LiveQuotaError.network("deepseek")
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      if Task.isCancelled { throw CancellationError() }
      throw LiveQuotaError.network("deepseek")
    }
    try Task.checkCancellation()
    if response.data.count > 1024 * 1024 {
      throw LiveQuotaError.responseTooLarge("deepseek")
    }
    switch response.statusCode {
    case 200:
      return try LiveQuotaDeepSeekParser.parse(response.data)
    case 401, 403:
      throw LiveQuotaError.unauthorized("deepseek")
    case 402:
      throw LiveQuotaError.insufficientBalance("deepseek")
    case 429:
      throw LiveQuotaError.rateLimited("deepseek")
    case 500...599:
      throw LiveQuotaError.serviceUnavailable("deepseek", status: response.statusCode)
    default:
      throw LiveQuotaError.httpStatus("deepseek", code: response.statusCode)
    }
  }

  private static func runCodexExchange(
    child: LiveQuotaSubprocess,
    deadline: ContinuousClock.Instant
  ) async throws -> Quota {
    let initializeParams: [String: Any] = [
      "clientInfo": [
        "name": "ai-usage",
        "title": "AI Usage",
        "version": "0.1.0",
      ]
    ]
    try child.sendJSON([
      "id": 1,
      "method": "initialize",
      "params": initializeParams,
    ])
    _ = try await child.waitForResponse(id: 1, deadline: deadline)

    try child.sendJSON([
      "method": "initialized",
      "params": [:],
    ])
    try child.sendJSON([
      "id": 2,
      "method": "account/read",
      "params": [:],
    ])
    let accountObject = try await child.waitForResponse(id: 2, deadline: deadline)
    let accountRead: LiveQuotaCodexParser.AccountRead
    do {
      accountRead = try LiveQuotaSupport.decode(
        LiveQuotaCodexParser.AccountRead.self,
        fromJSONObject: accountObject
      )
    } catch {
      throw LiveQuotaError.invalidResponse("codex")
    }
    if accountRead.account == nil, accountRead.requiresOpenaiAuth != false {
      throw LiveQuotaError.notLoggedIn("codex")
    }

    try child.sendJSON([
      "id": 3,
      "method": "account/rateLimits/read",
      "params": [:],
    ])
    let rateLimitsObject = try await child.waitForResponse(id: 3, deadline: deadline)
    let rateLimits: LiveQuotaCodexParser.RateLimits
    do {
      rateLimits = try LiveQuotaSupport.decode(
        LiveQuotaCodexParser.RateLimits.self,
        fromJSONObject: rateLimitsObject
      )
    } catch {
      throw LiveQuotaError.invalidResponse("codex")
    }
    return try LiveQuotaCodexParser.makeQuota(accountRead: accountRead, rateLimits: rateLimits)
  }
}

// MARK: - Shared helpers

enum LiveQuotaSupport {
  static func clampPercent(_ value: Double) -> Double {
    guard value.isFinite else { return value > 0 ? 100 : 0 }
    return max(0, min(100, value))
  }

  static func dateFromUnixFlexible(_ value: Double?) -> Date? {
    guard let value, value.isFinite, value > 0 else { return nil }
    let seconds = value >= 1_000_000_000_000 ? value / 1000 : value
    return Date(timeIntervalSince1970: seconds)
  }

  static func parseISO8601(_ raw: String) -> Date? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    if let date = formatter.date(from: trimmed) { return date }
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.date(from: trimmed)
  }

  static func formatDuration(minutes: Double?) -> String? {
    guard let minutes, minutes.isFinite, minutes > 0 else { return nil }
    if abs(minutes - 300) < 0.5 { return "5 小时" }
    if abs(minutes - 10080) < 0.5 { return "每周" }
    if abs(minutes - 1440) < 0.5 { return "每天" }
    if abs(minutes - 43200) < 0.5 { return "每月" }
    if minutes >= 60 {
      let hours = minutes / 60
      if abs(hours - hours.rounded()) < 0.001 {
        return "\(Int(hours.rounded())) 小时"
      }
    }
    return "\(Int(minutes.rounded())) 分钟"
  }

  static func formatPlan(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let words = trimmed.split { $0 == "_" || $0 == "-" || $0 == " " }
    let formatted = words.map { word -> String in
      let lower = word.lowercased()
      if lower == "api" { return "API" }
      if lower == "gpt" { return "GPT" }
      guard let first = lower.first else { return "" }
      return first.uppercased() + lower.dropFirst()
    }.filter { !$0.isEmpty }.joined(separator: " ")
    return formatted.isEmpty ? nil : formatted
  }

  static func containsValidationRequired(_ text: String) -> Bool {
    text.range(of: "VALIDATION_REQUIRED", options: .caseInsensitive) != nil
  }

  static func decode<T: Decodable>(_ type: T.Type, fromJSONObject object: [String: Any]) throws -> T
  {
    let data = try JSONSerialization.data(withJSONObject: object)
    return try JSONDecoder().decode(type, from: data)
  }

  static func matchesRPCID(_ raw: Any?, expected: Int) -> Bool {
    guard let raw, !(raw is NSNull) else { return false }
    if let string = raw as? String {
      return string == String(expected)
    }
    if let number = raw as? NSNumber {
      return number.doubleValue == Double(expected)
    }
    return false
  }

  static func intValue(_ raw: Any?) -> Int? {
    if let number = raw as? NSNumber {
      return number.intValue
    }
    if let string = raw as? String {
      return Int(string.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    return nil
  }

  static func mapRPCError(provider: String, code: Int, message: String) -> LiveQuotaError {
    let lower = message.lowercased()
    if lower.contains("method not found") || lower.contains("unknown method") || code == -32601 {
      return .unsupportedProtocol(provider)
    }
    if lower.contains("not logged")
      || lower.contains("login")
      || lower.contains("log in")
      || lower.contains("unauthor")
      || lower.contains("authentic")
      || lower.contains("token")
    {
      return .notLoggedIn(provider)
    }
    if lower.contains("rate limit") || lower.contains("too many requests") || code == 429 {
      return .rateLimited(provider)
    }
    if code == -32700 || code == -32600 {
      return .invalidResponse(provider)
    }
    return .rpcError(provider, code: code)
  }
}

enum LiveQuotaExecutableResolver {
  static func resolve(_ name: String) -> URL? {
    let environment = ProcessInfo.processInfo.environment
    var directories: [String] = []
    if let path = environment["PATH"] {
      directories.append(contentsOf: path.split(separator: ":").map(String.init))
    }
    let home = environment["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
    directories.append("\(home)/.local/bin")
    directories.append("\(home)/.cargo/bin")
    directories.append("/opt/homebrew/bin")
    directories.append("/usr/local/bin")
    directories.append("/usr/bin")
    directories.append("/bin")

    var seen = Set<String>()
    for directory in directories where !directory.isEmpty {
      guard seen.insert(directory).inserted else { continue }
      let candidate = URL(fileURLWithPath: directory).appendingPathComponent(name)
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
        !isDirectory.boolValue,
        FileManager.default.isExecutableFile(atPath: candidate.path)
      else {
        continue
      }
      return candidate
    }
    return nil
  }
}

// MARK: - Subprocess transport

final class LiveQuotaLineChannel: @unchecked Sendable {
  private let provider: String
  private let lock = NSLock()
  private var lines: [Data] = []
  private var waiter: CheckedContinuation<Data?, Error>?
  private var finished = false
  private var failure: Error?

  init(provider: String) {
    self.provider = provider
  }

  func push(_ line: Data) {
    lock.lock()
    if finished {
      lock.unlock()
      return
    }
    if let waiter {
      self.waiter = nil
      lock.unlock()
      waiter.resume(returning: line)
    } else {
      lines.append(line)
      lock.unlock()
    }
  }

  func finish(throwing error: Error? = nil) {
    lock.lock()
    if finished {
      lock.unlock()
      return
    }
    finished = true
    if failure == nil, let error {
      failure = error
    }
    let waiter = waiter
    self.waiter = nil
    let failure = failure
    lock.unlock()
    if let waiter {
      if let failure {
        waiter.resume(throwing: failure)
      } else {
        waiter.resume(returning: nil)
      }
    }
  }

  func next() async throws -> Data? {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Data?, Error>) in
        lock.lock()
        if let failure {
          lock.unlock()
          continuation.resume(throwing: failure)
          return
        }
        if !lines.isEmpty {
          let line = lines.removeFirst()
          lock.unlock()
          continuation.resume(returning: line)
          return
        }
        if finished {
          lock.unlock()
          continuation.resume(returning: nil)
          return
        }
        if waiter != nil {
          lock.unlock()
          continuation.resume(throwing: LiveQuotaError.invalidResponse(provider))
          return
        }
        waiter = continuation
        lock.unlock()
      }
    } onCancel: {
      self.finish(throwing: CancellationError())
    }
  }
}

final class LiveQuotaExitState: @unchecked Sendable {
  private let lock = NSLock()
  private var exited = false
  private var status: Int32 = 0

  func mark(_ status: Int32) {
    lock.lock()
    if !exited {
      exited = true
      self.status = status
    }
    lock.unlock()
  }

  func snapshot() -> (exited: Bool, status: Int32) {
    lock.lock()
    let value = (exited, status)
    lock.unlock()
    return value
  }
}

final class LiveQuotaSubprocess: @unchecked Sendable {
  let provider: String
  let executable: URL
  let arguments: [String]
  let maxOutputBytes: Int

  private let process = Process()
  private let stdinPipe = Pipe()
  private let stdoutPipe = Pipe()
  private let stderrPipe = Pipe()
  private let channel: LiveQuotaLineChannel
  private let exitState = LiveQuotaExitState()
  private let stateLock = NSLock()
  private let stdoutQueue = DispatchQueue(label: "ai-usage.live-quota.stdout")
  private let stderrQueue = DispatchQueue(label: "ai-usage.live-quota.stderr")
  private var stdoutSource: DispatchSourceRead?
  private var stderrSource: DispatchSourceRead?
  private var stdoutBuffer = Data()
  private var stderrBuffer = Data()
  private var totalStdoutBytes = 0
  private var started = false
  private var shutDown = false
  private var stdoutFinished = false
  private var overflowed = false
  private var stderrFinished = false

  init(
    provider: String,
    executable: URL,
    arguments: [String],
    isolatedHome: URL? = nil,
    maxOutputBytes: Int
  ) {
    self.provider = provider
    self.executable = executable
    self.arguments = arguments
    self.maxOutputBytes = maxOutputBytes
    self.channel = LiveQuotaLineChannel(provider: provider)
    if let home = isolatedHome {
      process.currentDirectoryURL = home
      process.environment = [
        "HOME": home.path, "USERPROFILE": home.path, "TMPDIR": home.path,
        "PATH": "/usr/bin:/bin", "BROWSER": "/usr/bin/false",
        "AGY_CLI_FORCE_FILE_TOKEN_STORAGE": "1", "AGY_ACP_FORCE_FILE_STORAGE": "1",
        "AGY_CLI_DISABLE_AUTO_UPDATE": "true", "SSH_CONNECTION": "127.0.0.1 0 127.0.0.1 0"
      ]
    }
  }

  deinit {
    shutdown()
  }

  func start() throws {
    guard FileManager.default.isExecutableFile(atPath: executable.path) else {
      throw LiveQuotaError.cliNotFound(provider)
    }
    process.executableURL = executable
    process.arguments = arguments
    process.standardInput = stdinPipe
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe
    _ = fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    let exitState = self.exitState
    process.terminationHandler = { process in
      exitState.mark(process.terminationStatus)
    }
    do {
      try process.run()
    } catch {
      closeHandles()
      throw LiveQuotaError.launchFailed(provider)
    }
    stateLock.lock()
    started = true
    stateLock.unlock()

    let stdoutFD = stdoutPipe.fileHandleForReading.fileDescriptor
    let stderrFD = stderrPipe.fileHandleForReading.fileDescriptor
    _ = fcntl(stdoutFD, F_SETFL, fcntl(stdoutFD, F_GETFL) | O_NONBLOCK)
    _ = fcntl(stderrFD, F_SETFL, fcntl(stderrFD, F_GETFL) | O_NONBLOCK)

    let outSource = DispatchSource.makeReadSource(fileDescriptor: stdoutFD, queue: stdoutQueue)
    outSource.setEventHandler { [weak self] in
      self?.drainStdout(fd: stdoutFD)
    }
    let errSource = DispatchSource.makeReadSource(fileDescriptor: stderrFD, queue: stderrQueue)
    errSource.setEventHandler { [weak self] in
      self?.drainStderr(fd: stderrFD)
    }
    stateLock.lock()
    stdoutSource = outSource
    stderrSource = errSource
    stateLock.unlock()
    outSource.resume()
    errSource.resume()
  }

  func sendJSON(_ object: [String: Any]) throws {
    let data: Data
    do {
      data = try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
    } catch {
      throw LiveQuotaError.invalidResponse(provider)
    }
    var line = data
    line.append(0x0A)
    do {
      try stdinPipe.fileHandleForWriting.write(contentsOf: line)
    } catch {
      throw eofError()
    }
  }

  func nextLine(until deadline: ContinuousClock.Instant) async throws -> Data? {
    let now = ContinuousClock.now
    guard deadline > now else {
      throw LiveQuotaError.timedOut(provider)
    }
    let remaining = now.duration(to: deadline)
    return try await withThrowingTaskGroup(of: Data?.self) { group in
      group.addTask { [channel] in
        try await channel.next()
      }
      group.addTask {
        try await Task.sleep(for: remaining)
        throw LiveQuotaError.timedOut(self.provider)
      }
      defer { group.cancelAll() }
      return try await group.next() ?? nil
    }
  }

  func waitForResponse(
    id: Int,
    deadline: ContinuousClock.Instant
  ) async throws -> [String: Any] {
    while true {
      try Task.checkCancellation()
      guard let line = try await nextLine(until: deadline) else {
        throw eofError()
      }
      if line.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D || $0 == 0x0A }) {
        continue
      }
      guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
        throw LiveQuotaError.invalidResponse(provider)
      }
      if let rawID = object["id"], LiveQuotaSupport.matchesRPCID(rawID, expected: id) {
        if object["method"] != nil, object["result"] == nil, object["error"] == nil {
          continue
        }
        if let errorObject = object["error"] as? [String: Any] {
          let code = LiveQuotaSupport.intValue(errorObject["code"]) ?? 0
          let message = (errorObject["message"] as? String) ?? ""
          throw LiveQuotaSupport.mapRPCError(provider: provider, code: code, message: message)
        }
        if let result = object["result"] as? [String: Any] {
          return result
        }
        throw LiveQuotaError.invalidResponse(provider)
      }
      if object["id"] == nil || object["id"] is NSNull,
        let errorObject = object["error"] as? [String: Any]
      {
        let code = LiveQuotaSupport.intValue(errorObject["code"]) ?? 0
        let message = (errorObject["message"] as? String) ?? ""
        throw LiveQuotaSupport.mapRPCError(provider: provider, code: code, message: message)
      }
      // Notifications and server-initiated requests are ignored.
    }
  }

  func waitUntilExit(until deadline: ContinuousClock.Instant) async throws -> Int32 {
    while !isProcessExited() {
      if ContinuousClock.now >= deadline {
        throw LiveQuotaError.timedOut(provider)
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    let stderrDeadline = ContinuousClock.now + .milliseconds(200)
    while !isStderrFinished() && ContinuousClock.now < stderrDeadline {
      try await Task.sleep(for: .milliseconds(2))
    }
    return exitState.snapshot().status
  }

  func stderrText() -> String {
    stateLock.lock()
    let data = stderrBuffer
    stateLock.unlock()
    return String(decoding: data, as: UTF8.self)
  }

  func abort() {
    channel.finish(throwing: CancellationError())
    try? stdinPipe.fileHandleForWriting.close()
    if !isProcessExited() {
      process.terminate()
    }
  }

  func shutdown() {
    stateLock.lock()
    if shutDown {
      stateLock.unlock()
      return
    }
    shutDown = true
    let wasStarted = started
    let outSource = stdoutSource
    let errSource = stderrSource
    stdoutSource = nil
    stderrSource = nil
    stateLock.unlock()

    channel.finish()
    try? stdinPipe.fileHandleForWriting.close()
    outSource?.cancel()
    errSource?.cancel()

    guard wasStarted else {
      closeHandles()
      return
    }
    if !isProcessExited() {
      process.terminate()
      let terminateDeadline = Date().addingTimeInterval(0.25)
      while !isProcessExited() && Date() < terminateDeadline {
        usleep(5_000)
      }
      if !isProcessExited() {
        kill(process.processIdentifier, SIGKILL)
        let killDeadline = Date().addingTimeInterval(1.0)
        while !isProcessExited() && Date() < killDeadline {
          usleep(5_000)
        }
      }
    }
    closeHandles()
  }

  private func drainStdout(fd: Int32) {
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
      if shouldStopStdoutRead() {
        cancelStdoutSource()
        return
      }
      let count = Darwin.read(fd, &buffer, buffer.count)
      if count > 0 {
        handleStdoutData(Data(buffer[0..<count]))
        continue
      }
      if count == 0 {
        finishStdout()
        cancelStdoutSource()
        return
      }
      if errno == EINTR { continue }
      if errno == EAGAIN || errno == EWOULDBLOCK { return }
      channel.finish(throwing: LiveQuotaError.invalidResponse(provider))
      cancelStdoutSource()
      return
    }
  }

  private func handleStdoutData(_ data: Data) {
    var lines: [Data] = []
    stateLock.lock()
    if overflowed || stdoutFinished || shutDown {
      stateLock.unlock()
      return
    }
    totalStdoutBytes += data.count
    if totalStdoutBytes > maxOutputBytes {
      overflowed = true
      stateLock.unlock()
      channel.finish(throwing: LiveQuotaError.responseTooLarge(provider))
      return
    }
    stdoutBuffer.append(data)
    while let newlineIndex = stdoutBuffer.firstIndex(of: 0x0A) {
      var line = stdoutBuffer.subdata(in: stdoutBuffer.startIndex..<newlineIndex)
      stdoutBuffer.removeSubrange(stdoutBuffer.startIndex...newlineIndex)
      if line.last == 0x0D { line.removeLast() }
      lines.append(line)
    }
    stateLock.unlock()
    for line in lines {
      channel.push(line)
    }
  }

  private func finishStdout() {
    stateLock.lock()
    if stdoutFinished || shutDown {
      stateLock.unlock()
      return
    }
    stdoutFinished = true
    stateLock.unlock()
    flushRemainingStdout()
    channel.finish()
  }

  private func flushRemainingStdout() {
    stateLock.lock()
    let remaining = stdoutBuffer
    stdoutBuffer.removeAll(keepingCapacity: false)
    stateLock.unlock()
    if !remaining.isEmpty {
      var line = remaining
      if line.last == 0x0D { line.removeLast() }
      channel.push(line)
    }
  }

  private func drainStderr(fd: Int32) {
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
      if shouldStopStderrRead() {
        cancelStderrSource()
        return
      }
      let count = Darwin.read(fd, &buffer, buffer.count)
      if count > 0 {
        appendStderr(Data(buffer[0..<count]))
        continue
      }
      if count == 0 {
        finishStderr()
        cancelStderrSource()
        return
      }
      if errno == EINTR { continue }
      if errno == EAGAIN || errno == EWOULDBLOCK { return }
      finishStderr()
      cancelStderrSource()
      return
    }
  }

  private func appendStderr(_ data: Data) {
    stateLock.lock()
    guard !shutDown, !stderrFinished else {
      stateLock.unlock()
      return
    }
    let limit = 16 * 1024
    if stderrBuffer.count < limit {
      let remaining = limit - stderrBuffer.count
      stderrBuffer.append(data.prefix(remaining))
    }
    stateLock.unlock()
  }

  private func finishStderr() {
    stateLock.lock()
    if stderrFinished || shutDown {
      stateLock.unlock()
      return
    }
    stderrFinished = true
    stateLock.unlock()
  }

  private func shouldStopStdoutRead() -> Bool {
    stateLock.lock()
    let stop = shutDown || stdoutFinished || overflowed
    stateLock.unlock()
    return stop
  }

  private func shouldStopStderrRead() -> Bool {
    stateLock.lock()
    let stop = shutDown || stderrFinished
    stateLock.unlock()
    return stop
  }

  private func cancelStdoutSource() {
    stateLock.lock()
    let source = stdoutSource
    stateLock.unlock()
    source?.cancel()
  }

  private func cancelStderrSource() {
    stateLock.lock()
    let source = stderrSource
    stateLock.unlock()
    source?.cancel()
  }

  private func isStderrFinished() -> Bool {
    stateLock.lock()
    let finished = stderrFinished
    stateLock.unlock()
    return finished
  }

  private func isProcessExited() -> Bool {
    exitState.snapshot().exited
  }

  private func eofError() -> LiveQuotaError {
    let snapshot = exitState.snapshot()
    if snapshot.exited, snapshot.status != 0 {
      return .processFailed(provider, code: snapshot.status)
    }
    return .invalidResponse(provider)
  }

  private func closeHandles() {
    try? stdinPipe.fileHandleForWriting.close()
    try? stdoutPipe.fileHandleForReading.close()
    try? stderrPipe.fileHandleForReading.close()
  }
}

// MARK: - Codex

enum LiveQuotaCodexParser {
  struct AccountRead: Decodable {
    let account: Account?
    let requiresOpenaiAuth: Bool?
  }

  struct Account: Decodable {
    let type: String
    let planType: String?
    let email: String?
  }

  struct RateLimits: Decodable {
    let rateLimits: Snapshot?
    let rateLimitsByLimitId: [String: Snapshot]?
  }

  struct Snapshot: Decodable {
    let limitId: String?
    let limitName: String?
    let primary: Window?
    let secondary: Window?
    let planType: String?
  }

  struct Window: Decodable {
    let usedPercent: Double
    let windowDurationMins: Double?
    let resetsAt: Double?
  }

  private struct Pool {
    let key: String?
    let snapshot: Snapshot
  }

  static func makeQuota(accountRead: AccountRead, rateLimits: RateLimits) throws -> Quota {
    if accountRead.account == nil, accountRead.requiresOpenaiAuth != false {
      throw LiveQuotaError.notLoggedIn("codex")
    }
    let pools = selectPools(from: rateLimits)
    guard !pools.isEmpty else {
      throw LiveQuotaError.invalidResponse("codex")
    }

    var accountPlan: String?
    var bucketGroups:
      [(label: String?, windows: [(mins: Double?, role: Int, used: Double, reset: Date?)])] = []
    for pool in pools {
      if accountPlan == nil { accountPlan = pool.snapshot.planType }
      var windows: [(mins: Double?, role: Int, used: Double, reset: Date?)] = []
      if let primary = pool.snapshot.primary {
        windows.append(
          (
            primary.windowDurationMins,
            0,
            primary.usedPercent,
            LiveQuotaSupport.dateFromUnixFlexible(primary.resetsAt)
          ))
      }
      if let secondary = pool.snapshot.secondary {
        windows.append(
          (
            secondary.windowDurationMins,
            1,
            secondary.usedPercent,
            LiveQuotaSupport.dateFromUnixFlexible(secondary.resetsAt)
          ))
      }
      guard !windows.isEmpty else { continue }
      windows.sort { lhs, rhs in
        let lhsMins = lhs.mins ?? Double.greatestFiniteMagnitude
        let rhsMins = rhs.mins ?? Double.greatestFiniteMagnitude
        if lhsMins != rhsMins { return lhsMins < rhsMins }
        return lhs.role < rhs.role
      }
      let label = poolLabel(key: pool.key, snapshot: pool.snapshot)
      bucketGroups.append((label, windows))
    }

    guard !bucketGroups.isEmpty else {
      throw LiveQuotaError.noQuota("codex")
    }

    let multiplePools = bucketGroups.count > 1
    var buckets: [Bucket] = []
    for (index, group) in bucketGroups.enumerated() {
      let prefix = multiplePools ? (group.label ?? "额度 \(index + 1)") : nil
      for window in group.windows {
        let windowLabel =
          LiveQuotaSupport.formatDuration(minutes: window.mins)
          ?? (window.role == 0 ? "主窗口" : "次窗口")
        let name = prefix.map { "\($0) · \(windowLabel)" } ?? windowLabel
        buckets.append(
          Bucket(
            name,
            LiveQuotaSupport.clampPercent(100 - window.used),
            window.reset
          ))
      }
    }

    let hashedAccount: String? = {
      guard let raw = accountRead.account?.email?.trimmingCharacters(in: .whitespacesAndNewlines),
        !raw.isEmpty
      else { return nil }
      return "codex:" + String(LocalConfig.digest(raw.lowercased()).prefix(16))
    }()

    return Quota(
      "codex",
      "Codex",
      codexDetail(account: accountRead.account, fallbackPlan: accountPlan),
      buckets,
      accountId: hashedAccount
    )
  }

  private static func selectPools(from rateLimits: RateLimits) -> [Pool] {
    if let byLimit = rateLimits.rateLimitsByLimitId, !byLimit.isEmpty {
      return byLimit.map { Pool(key: $0.key, snapshot: $0.value) }.sorted { lhs, rhs in
        let lhsCodex = lhs.key == "codex" || lhs.snapshot.limitId == "codex"
        let rhsCodex = rhs.key == "codex" || rhs.snapshot.limitId == "codex"
        if lhsCodex != rhsCodex { return lhsCodex }
        let lhsName = (lhs.snapshot.limitName ?? lhs.snapshot.limitId ?? lhs.key ?? "").lowercased()
        let rhsName = (rhs.snapshot.limitName ?? rhs.snapshot.limitId ?? rhs.key ?? "").lowercased()
        if lhsName != rhsName { return lhsName < rhsName }
        return (lhs.key ?? "") < (rhs.key ?? "")
      }
    }
    if let single = rateLimits.rateLimits {
      return [Pool(key: nil, snapshot: single)]
    }
    return []
  }

  private static func poolLabel(key: String?, snapshot: Snapshot) -> String? {
    for candidate in [snapshot.limitName, snapshot.limitId, key] {
      if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
      {
        return trimmed
      }
    }
    return nil
  }

  private static func codexDetail(account: Account?, fallbackPlan: String?) -> String {
    guard let account else {
      return LiveQuotaSupport.formatPlan(fallbackPlan) ?? ""
    }
    let plan = LiveQuotaSupport.formatPlan(account.planType ?? fallbackPlan)
    switch account.type {
    case "chatgpt":
      return plan.map { "ChatGPT · \($0)" } ?? "ChatGPT"
    case "apiKey":
      return "API Key"
    case "amazonBedrock":
      return "Amazon Bedrock"
    case "gcp":
      return "Google Cloud"
    default:
      return plan ?? ""
    }
  }
}

// MARK: - Antigravity (agy)

struct LiveQuotaFlexibleDouble: Decodable {
  let value: Double?

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      value = nil
      return
    }
    if let number = try? container.decode(Double.self), number.isFinite {
      value = number
      return
    }
    if let string = try? container.decode(String.self) {
      let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty, let number = Double(trimmed), number.isFinite {
        value = number
        return
      }
    }
    value = nil
  }
}

struct LiveQuotaResetTime: Decodable {
  let date: Date?

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      date = nil
      return
    }
    if let number = try? container.decode(Double.self) {
      date = LiveQuotaSupport.dateFromUnixFlexible(number)
      return
    }
    if let string = try? container.decode(String.self) {
      let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.isEmpty {
        date = nil
      } else if let number = Double(trimmed), number.isFinite {
        date = LiveQuotaSupport.dateFromUnixFlexible(number)
      } else {
        date = LiveQuotaSupport.parseISO8601(trimmed)
      }
      return
    }
    date = nil
  }
}

enum LiveQuotaAgyParser {
  struct Envelope: Decodable {
    let status: String?
    let command: Command?
  }

  struct Command: Decodable {
    let data: Payload?
  }

  struct Payload: Decodable {
    let groups: [Group]?
  }

  struct Group: Decodable {
    let name: String?
    let displayName: String?
    let buckets: [AgBucket]?

    enum CodingKeys: String, CodingKey {
      case name
      case displayName = "display_name"
      case buckets
    }
  }

  struct AgBucket: Decodable {
    let id: String?
    let bucketId: String?
    let name: String?
    let displayName: String?
    let window: String?
    let remainingFraction: LiveQuotaFlexibleDouble?
    let resetTime: LiveQuotaResetTime?

    enum CodingKeys: String, CodingKey {
      case id, name, window
      case bucketId = "bucket_id"
      case displayName = "display_name"
      case remainingFraction = "remaining_fraction"
      case resetTime = "reset_time"
    }
  }

  static func parse(_ raw: String) throws -> Quota {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
      throw LiveQuotaError.invalidResponse("agy")
    }
    let envelope: Envelope
    do {
      envelope = try JSONDecoder().decode(Envelope.self, from: data)
    } catch {
      throw LiveQuotaError.invalidResponse("agy")
    }
    if let status = envelope.status?.trimmingCharacters(in: .whitespacesAndNewlines),
      !status.isEmpty
    {
      let upper = status.uppercased()
      if upper != "SUCCESS" {
        if upper.contains("VALIDATION_REQUIRED") {
          throw LiveQuotaError.validationRequired("agy")
        }
        if upper.contains("UNAUTHORIZED") || upper.contains("AUTH") || upper.contains("LOGIN") {
          throw LiveQuotaError.unauthorized("agy")
        }
        if upper.contains("RATE_LIMIT") || upper.contains("RESOURCE_EXHAUSTED") {
          throw LiveQuotaError.rateLimited("agy")
        }
        throw LiveQuotaError.queryFailed("agy")
      }
    }
    guard let groups = envelope.command?.data?.groups else {
      throw LiveQuotaError.invalidResponse("agy")
    }

    var buckets: [Bucket] = []
    for group in groups {
      let rawGroupName = (group.name ?? group.displayName ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let groupName = normalizedGroupName(rawGroupName)
      var ordered: [(order: Int, index: Int, bucket: Bucket)] = []
      for (index, bucket) in (group.buckets ?? []).enumerated() {
        guard let fraction = bucket.remainingFraction?.value else { continue }
        let remaining = LiveQuotaSupport.clampPercent(fraction * 100)
        let id = bucket.id ?? bucket.bucketId ?? ""
        let rawName = bucket.name ?? bucket.displayName ?? ""
        let window = bucket.window ?? ""
        let label = bucketLabel(window: window, id: id, rawName: rawName)
        let order = bucketOrder(window: window, id: id)
        ordered.append(
          (
            order,
            index,
            Bucket(
              "\(groupName) · \(label)",
              remaining,
              bucket.resetTime?.date
            )
          ))
      }
      ordered.sort { lhs, rhs in
        if lhs.order != rhs.order { return lhs.order < rhs.order }
        return lhs.index < rhs.index
      }
      buckets.append(contentsOf: ordered.map(\.bucket))
    }
    guard !buckets.isEmpty else {
      throw LiveQuotaError.noQuota("agy")
    }
    return Quota("agy", "Antigravity", "", buckets)
  }

  private static func normalizedGroupName(_ raw: String) -> String {
    if raw.caseInsensitiveCompare("Gemini Models") == .orderedSame { return "Gemini" }
    if raw.caseInsensitiveCompare("Claude and GPT models") == .orderedSame { return "Claude / GPT" }
    return raw.isEmpty ? "反重力" : raw
  }

  private static func bucketLabel(window: String, id: String, rawName: String) -> String {
    let windowLower = window.lowercased()
    let idLower = id.lowercased()
    let nameLower = rawName.lowercased()
    if windowLower == "weekly" || idLower.contains("weekly") { return "每周" }
    if windowLower == "5h" || idLower.contains("5h") || nameLower.contains("five") { return "5 小时" }
    if windowLower == "daily" || idLower.contains("daily") { return "每天" }
    if windowLower == "monthly" || idLower.contains("monthly") { return "每月" }
    let trimmedName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedName.isEmpty { return trimmedName }
    let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmedID.isEmpty ? "额度" : trimmedID
  }

  private static func bucketOrder(window: String, id: String) -> Int {
    let windowLower = window.lowercased()
    let idLower = id.lowercased()
    if windowLower == "5h" || idLower.contains("5h") || idLower.contains("five") { return 0 }
    if windowLower == "daily" || idLower.contains("daily") { return 1 }
    if windowLower == "weekly" || idLower.contains("weekly") { return 2 }
    if windowLower == "monthly" || idLower.contains("monthly") { return 3 }
    return 9
  }
}

// MARK: - DeepSeek

struct LiveQuotaHTTPRequest: Sendable {
  let url: URL
  let method: String
  let headers: [String: String]
  let timeout: TimeInterval
}

struct LiveQuotaHTTPResponse: Sendable {
  let data: Data
  let statusCode: Int
}

typealias LiveQuotaHTTPTransport =
  @Sendable (LiveQuotaHTTPRequest) async throws -> LiveQuotaHTTPResponse

enum LiveQuotaDeepSeek {
  static let defaultTransport: LiveQuotaHTTPTransport = { request in
    try await perform(request)
  }

  static func perform(_ request: LiveQuotaHTTPRequest) async throws -> LiveQuotaHTTPResponse {
    var urlRequest = URLRequest(
      url: request.url,
      cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
      timeoutInterval: request.timeout
    )
    urlRequest.httpMethod = request.method
    for (name, value) in request.headers {
      urlRequest.setValue(value, forHTTPHeaderField: name)
    }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = request.timeout
    configuration.timeoutIntervalForResource = request.timeout
    configuration.waitsForConnectivity = false
    configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    configuration.urlCache = nil
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    let session = URLSession(
      configuration: configuration, delegate: BalanceRedirectPolicy(), delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    let (data, response) = try await session.data(for: urlRequest)
    guard let http = response as? HTTPURLResponse else {
      throw LiveQuotaError.invalidResponse("deepseek")
    }
    return LiveQuotaHTTPResponse(data: data, statusCode: http.statusCode)
  }
}

struct LiveQuotaAmountString: Decodable {
  let raw: String

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let string = try? container.decode(String.self) {
      let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty, let number = Double(trimmed), number.isFinite else {
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "invalid amount")
      }
      raw = trimmed
      return
    }
    if let number = try? container.decode(Double.self), number.isFinite {
      raw = String(number)
      return
    }
    throw DecodingError.typeMismatch(
      String.self, .init(codingPath: container.codingPath, debugDescription: "expected amount"))
  }
}

enum LiveQuotaDeepSeekParser {
  struct BalanceResponse: Decodable {
    let isAvailable: Bool
    let balanceInfos: [BalanceInfo]

    enum CodingKeys: String, CodingKey {
      case isAvailable = "is_available"
      case balanceInfos = "balance_infos"
    }
  }

  struct BalanceInfo: Decodable {
    let currency: String
    let totalBalance: LiveQuotaAmountString
    let grantedBalance: LiveQuotaAmountString?
    let toppedUpBalance: LiveQuotaAmountString?

    enum CodingKeys: String, CodingKey {
      case currency
      case totalBalance = "total_balance"
      case grantedBalance = "granted_balance"
      case toppedUpBalance = "topped_up_balance"
    }
  }

  static func parse(_ data: Data) throws -> Quota {
    let response: BalanceResponse
    do {
      response = try JSONDecoder().decode(BalanceResponse.self, from: data)
    } catch {
      throw LiveQuotaError.invalidResponse("deepseek")
    }
    guard !response.balanceInfos.isEmpty else {
      throw LiveQuotaError.noQuota("deepseek")
    }
    let entries = try response.balanceInfos.map { info -> String in
      let currency = info.currency.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !currency.isEmpty else {
        throw LiveQuotaError.invalidResponse("deepseek")
      }
      var text = "\(currency) \(info.totalBalance.raw)"
      if info.grantedBalance != nil || info.toppedUpBalance != nil {
        var parts: [String] = []
        if let granted = info.grantedBalance?.raw { parts.append("赠送 \(granted)") }
        if let toppedUp = info.toppedUpBalance?.raw { parts.append("充值 \(toppedUp)") }
        if !parts.isEmpty {
          text += "（\(parts.joined(separator: "，"))）"
        }
      }
      return text
    }
    let status = response.isAvailable ? "可用" : "余额不足"
    let detail = ([status] + entries).joined(separator: " · ")
    return Quota("deepseek", "DeepSeek", detail, [])
  }
}

final class BalanceRedirectPolicy: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

// Only configured identities can opt into a probe. A profile name is not proof of login.
public enum T3AgyQuota {
  public static let tag = "T3 实时"
  public struct Result: Sendable {
    public var quotas = [Quota]()
    public var failed = [String]()
    public init() {}
  }

  public static func query(home: URL, config: LocalConfig, executable: URL? = nil) async throws -> Result {
    var result = Result()
    let fm = FileManager.default
    let root = home.appendingPathComponent(".t3/userdata/providers/antigravity")
    guard config.accounts.contains(where: { $0.hash?.count == 64 }),
      let profiles = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    else { return result }
    var sources = [String: [URL]]()
    for profile in profiles where profile.lastPathComponent.range(
      of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
    {
      let file = profile.appendingPathComponent("antigravity-acp/antigravity-oauth-token")
      guard file.resolvingSymlinksInPath() == file.standardizedFileURL,
        let hash = LocalConfig.identity(file) else { continue }
      sources[hash, default: []].append(file)
    }
    for account in config.accounts {
      try Task.checkCancellation()
      guard let hash = account.hash, let files = sources[hash] else { continue }
      guard files.count == 1, config.accounts.filter({ $0.hash == hash }).count == 1,
        let cli = executable ?? LiveQuotaExecutableResolver.resolve("agy") else {
        result.failed.append(account.label)
        continue
      }
      do {
        var q = try await probe(files[0], hash: hash, cli: cli)
        q.id = "agy-" + account.id
        q.accountId = account.id
        q.accountLabel = account.label
        q.sourceTag = tag
        result.quotas.append(q)
      } catch {
        try Task.checkCancellation()
        result.failed.append(account.label)
      }
    }
    return result
  }

  private static func probe(_ source: URL, hash: String, cli: URL) async throws -> Quota {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("aiusage-agy-" + UUID().uuidString)
    try fm.createDirectory(at: tmp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let observer = NotificationCenter.default.addObserver(
      forName: Notification.Name("NSApplicationWillTerminateNotification"), object: nil, queue: nil
    ) { _ in try? FileManager.default.removeItem(at: tmp) }
    defer {
      NotificationCenter.default.removeObserver(observer)
      try? fm.removeItem(at: tmp)
    }
    let dir = tmp.appendingPathComponent(".gemini/antigravity-cli")
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let copy = dir.appendingPathComponent(source.lastPathComponent)
    let data = try Data(contentsOf: source)
    guard fm.createFile(atPath: copy.path, contents: data, attributes: [.posixPermissions: 0o600]),
      LocalConfig.identity(copy) == hash else { throw LiveQuotaError.unauthorized("agy") }
    let quota = try await LiveQuota.agy(executable: cli, isolatedHome: tmp)
    let log = try String(contentsOf: tmp.appendingPathComponent("usage.log"), encoding: .utf8)
    let identities = Set(log.matches(of: /applyAuthResult:\s*email=([^,\s]+)/).map {
      LocalConfig.digest($0.1.lowercased())
    })
    guard identities == [hash], try Data(contentsOf: source) == data else {
      throw LiveQuotaError.unauthorized("agy")
    }
    try fm.removeItem(at: tmp)
    return quota
  }
}
