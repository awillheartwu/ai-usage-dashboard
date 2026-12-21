import CommonCrypto
import CryptoKit
import Foundation
import SQLite3

public enum ChromeCookieError: Error, LocalizedError, Equatable {
  case invalidProfile
  case databaseNotFound
  case databaseReadFailed
  case keychainTimeout
  case keychainNotFound
  case keychainDenied
  case noMatchingCookies

  public var errorDescription: String? {
    switch self {
    case .invalidProfile: return "Chrome profile 名称无效"
    case .databaseNotFound: return "未找到 Chrome Cookies 数据库"
    case .databaseReadFailed: return "Chrome Cookies 数据库读取失败"
    case .keychainTimeout: return "读取 Chrome Safe Storage 钥匙串超时，请允许访问后重试"
    case .keychainNotFound: return "未找到 Chrome Safe Storage 钥匙串项"
    case .keychainDenied: return "无法读取 Chrome Safe Storage 钥匙串，请允许访问或改用手动 Cookie"
    case .noMatchingCookies: return "Chrome 中没有找到 Gemini 登录 Cookie"
    }
  }
}

public struct ChromeCookieRow: Sendable, Equatable {
  public var hostKey: String
  public var name: String
  public var path: String
  public var expiresUTC: Int64
  public var value: String
  public var encryptedValue: Data

  public init(
    hostKey: String, name: String, path: String = "/", expiresUTC: Int64 = 0,
    value: String = "", encryptedValue: Data = Data()
  ) {
    self.hostKey = hostKey
    self.name = name
    self.path = path
    self.expiresUTC = expiresUTC
    self.value = value
    self.encryptedValue = encryptedValue
  }
}

public actor ChromeKeyCache {
  public static let shared = ChromeKeyCache()
  private var cachedKey: Data?
  private var expiresAt: Date?
  private var inFlight: (generation: UInt64, task: Task<Data, Error>)?
  private var expiryTask: Task<Void, Never>?
  private var generation: UInt64 = 0
  private let ttlSeconds: TimeInterval

  public init(ttlSeconds: TimeInterval = 60) {
    self.ttlSeconds = ttlSeconds
  }

  public func hasCachedKey() -> Bool {
    cachedKey != nil
  }

  private func expireIfMatching(generation expected: UInt64) {
    guard generation == expected else { return }
    cachedKey = nil
    expiresAt = nil
    expiryTask = nil
  }

  public func key(
    now: Date = Date(),
    loader: @escaping @Sendable () async throws -> Data
  ) async throws -> Data {
    if let cachedKey, let expiresAt, now < expiresAt {
      return cachedKey
    }
    let gen: UInt64
    let task: Task<Data, Error>
    if let current = inFlight, current.generation == generation {
      gen = current.generation
      task = current.task
    } else {
      gen = generation
      let newTask = Task<Data, Error> {
        try await loader()
      }
      inFlight = (gen, newTask)
      task = newTask
    }
    do {
      let derived = try await task.value
      guard generation == gen else {
        throw CancellationError()
      }
      if inFlight?.generation == gen {
        inFlight = nil
        cachedKey = derived
        expiresAt = Date().addingTimeInterval(ttlSeconds)
        expiryTask?.cancel()
        let delay = ttlSeconds
        expiryTask = Task {
          do {
            try await Task.sleep(for: .seconds(delay))
          } catch {
            return
          }
          guard !Task.isCancelled else { return }
          self.expireIfMatching(generation: gen)
        }
      }
      return derived
    } catch {
      if inFlight?.generation == gen { inFlight = nil }
      throw error
    }
  }

  public func clear() {
    generation &+= 1
    cachedKey = nil
    expiresAt = nil
    expiryTask?.cancel()
    expiryTask = nil
    inFlight?.task.cancel()
    inFlight = nil
  }
}

public enum ChromeCookies {
  private static let chromeEpochOffsetMs: Int64 = 11_644_473_600_000
  private static let salt = Data("saltysalt".utf8)
  private static let iterations: UInt32 = 1003
  private static let keyLength = 16

  public static func resolveDatabaseURL(
    profile: String = "Default", home: URL = FileManager.default.homeDirectoryForCurrentUser,
    explicitPath: URL? = nil
  ) throws -> URL {
    if let explicitPath { return explicitPath }
    let trimmed = profile.trimmingCharacters(in: .whitespacesAndNewlines)
    let safeProfile = trimmed.isEmpty ? "Default" : trimmed
    guard
      safeProfile.range(of: #"^[A-Za-z0-9][A-Za-z0-9 ._-]*$"#, options: .regularExpression) != nil,
      !safeProfile.contains("..")
    else {
      throw ChromeCookieError.invalidProfile
    }
    return
      home
      .appendingPathComponent("Library/Application Support/Google/Chrome", isDirectory: true)
      .appendingPathComponent(safeProfile, isDirectory: true)
      .appendingPathComponent("Cookies")
  }

  public static func deriveKey(password: String) throws -> Data {
    let passData = Data(password.utf8)
    var derived = Data(count: keyLength)
    let status = derived.withUnsafeMutableBytes { derivedBuf in
      passData.withUnsafeBytes { passBuf in
        salt.withUnsafeBytes { saltBuf in
          CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2),
            passBuf.bindMemory(to: Int8.self).baseAddress,
            passData.count,
            saltBuf.bindMemory(to: UInt8.self).baseAddress,
            salt.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
            iterations,
            derivedBuf.bindMemory(to: UInt8.self).baseAddress,
            keyLength
          )
        }
      }
    }
    guard status == kCCSuccess else { throw ChromeCookieError.keychainDenied }
    return derived
  }

  public static func domainMatches(host: String, cookieHost: String) -> Bool {
    let target = host.lowercased()
    let domain = cookieHost.lowercased()
    guard !target.isEmpty, !domain.isEmpty else { return false }
    if domain.hasPrefix(".") {
      let bare = String(domain.dropFirst())
      return target == bare || target.hasSuffix(domain)
    }
    return target == domain
  }

  public static func pathMatches(requestPath: String, cookiePath: String) -> Bool {
    let req = requestPath.isEmpty ? "/" : requestPath
    let path = cookiePath.isEmpty ? "/" : cookiePath
    if path == "/" || req == path { return true }
    guard req.hasPrefix(path) else { return false }
    if path.hasSuffix("/") { return true }
    let idx = req.index(req.startIndex, offsetBy: path.count)
    return req[idx] == "/"
  }

  public static func decryptValue(
    _ encrypted: Data, hostKey: String, databaseVersion: Int, key: Data
  ) -> String? {
    guard key.count == keyLength, encrypted.count > 3,
      encrypted.prefix(3) == Data("v10".utf8)
    else { return nil }
    let cipher = Data(encrypted.dropFirst(3))
    let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)
    var out = Data(count: cipher.count + kCCBlockSizeAES128)
    var outCount = 0
    let status = out.withUnsafeMutableBytes { outBuf in
      cipher.withUnsafeBytes { cipherBuf in
        key.withUnsafeBytes { keyBuf in
          iv.withUnsafeBytes { ivBuf in
            CCCrypt(
              CCOperation(kCCDecrypt),
              CCAlgorithm(kCCAlgorithmAES128),
              CCOptions(kCCOptionPKCS7Padding),
              keyBuf.baseAddress, key.count,
              ivBuf.baseAddress,
              cipherBuf.baseAddress, cipher.count,
              outBuf.baseAddress, outBuf.count,
              &outCount
            )
          }
        }
      }
    }
    guard status == kCCSuccess else { return nil }
    var plain = out.prefix(outCount)
    if databaseVersion >= 24 {
      let expected = Data(SHA256.hash(data: Data(hostKey.utf8)))
      guard plain.count >= expected.count, plain.prefix(expected.count) == expected else {
        return nil
      }
      plain = plain.dropFirst(expected.count)
    }
    return String(data: plain, encoding: .utf8)
  }

  public static func buildCookieHeader(
    rows: [ChromeCookieRow], host: String, requestPath: String = "/", databaseVersion: Int = 0,
    key: Data?, now: Date = Date()
  ) -> String {
    guard !host.isEmpty else { return "" }
    let nowMs = Int64(now.timeIntervalSince1970 * 1000.0)
    let nowChrome = (nowMs + chromeEpochOffsetMs) * 1000
    var selected = [String: (value: String, score: Int)]()
    for row in rows where !row.name.isEmpty {
      guard domainMatches(host: host, cookieHost: row.hostKey),
        pathMatches(requestPath: requestPath, cookiePath: row.path)
      else { continue }
      if row.expiresUTC > 0 && row.expiresUTC < nowChrome { continue }
      var val = row.value
      if val.isEmpty, !row.encryptedValue.isEmpty, let key {
        val =
          decryptValue(
            row.encryptedValue, hostKey: row.hostKey, databaseVersion: databaseVersion, key: key)
          ?? ""
      }
      guard !val.isEmpty else { continue }
      let score = (row.hostKey.hasPrefix(".") ? 0 : 1000) + row.hostKey.count * 10 + row.path.count
      if let prev = selected[row.name], prev.score >= score { continue }
      selected[row.name] = (val, score)
    }
    return selected.keys.sorted().compactMap { name in
      selected[name].map { "\(name)=\($0.value)" }
    }.joined(separator: "; ")
  }

  public static func readRows(from dbURL: URL) throws -> (version: Int, rows: [ChromeCookieRow]) {
    let fm = FileManager.default
    guard fm.fileExists(atPath: dbURL.path) else { throw ChromeCookieError.databaseNotFound }

    // Open Chrome's Cookies SQLite directly in strict read-only mode with zero temporary disk copies.
    var db: OpaquePointer?
    guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
      if let db { sqlite3_close(db) }
      throw ChromeCookieError.databaseReadFailed
    }
    defer { sqlite3_close(db) }
    sqlite3_busy_timeout(db, 2000)

    var version = 0
    var metaStmt: OpaquePointer?
    if sqlite3_prepare_v2(db, "SELECT value FROM meta WHERE key = 'version'", -1, &metaStmt, nil) == SQLITE_OK {
      defer { sqlite3_finalize(metaStmt) }
      if sqlite3_step(metaStmt) == SQLITE_ROW, let cstr = sqlite3_column_text(metaStmt, 0) {
        version = Int(String(cString: cstr)) ?? 0
      }
    }

    // Strictly read only exact Gemini / Google cookie domains.
    let sql = """
      SELECT host_key, name, path, expires_utc, value, encrypted_value
      FROM cookies
      WHERE lower(host_key) IN ('gemini.google.com', '.gemini.google.com', 'google.com', '.google.com')
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
      throw ChromeCookieError.databaseReadFailed
    }
    defer { sqlite3_finalize(stmt) }

    var rows = [ChromeCookieRow]()
    while sqlite3_step(stmt) == SQLITE_ROW {
      let hostKey = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
      let name = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
      let path = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? "/"
      let expires = sqlite3_column_int64(stmt, 3)
      let value = sqlite3_column_text(stmt, 4).map { String(cString: $0) } ?? ""
      var encrypted = Data()
      if let bytes = sqlite3_column_blob(stmt, 5) {
        let len = Int(sqlite3_column_bytes(stmt, 5))
        if len > 0 { encrypted = Data(bytes: bytes, count: len) }
      }
      rows.append(
        ChromeCookieRow(
          hostKey: hostKey, name: name, path: path, expiresUTC: expires,
          value: value, encryptedValue: encrypted))
    }
    return (version, rows)
  }

  public static func readSafeStoragePassword(timeoutSeconds: Double = 20) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    process.arguments = [
      "find-generic-password", "-w", "-s", "Chrome Safe Storage", "-a", "Chrome",
    ]
    let out = Pipe()
    let err = Pipe()
    process.standardOutput = out
    process.standardError = err
    process.standardInput = FileHandle.nullDevice

    let done = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in done.signal() }
    do {
      try process.run()
    } catch {
      throw ChromeCookieError.keychainDenied
    }

    if done.wait(timeout: .now() + timeoutSeconds) == .timedOut {
      process.terminate()
      _ = done.wait(timeout: .now() + 1)
      throw ChromeCookieError.keychainTimeout
    }

    let data = out.fileHandleForReading.readDataToEndOfFile()
    _ = err.fileHandleForReading.readDataToEndOfFile()
    if process.terminationStatus != 0 {
      if process.terminationStatus == 44 { throw ChromeCookieError.keychainNotFound }
      throw ChromeCookieError.keychainDenied
    }
    let password = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
    guard !password.isEmpty else { throw ChromeCookieError.keychainDenied }
    return password
  }

  public static func cookieHeader(
    for url: URL, profile: String = "Default",
    home: URL = FileManager.default.homeDirectoryForCurrentUser,
    explicitDatabase: URL? = nil,
    now: Date = Date(),
    keyLoader: (@Sendable () async throws -> Data)? = nil
  ) async throws -> String {
    guard let host = url.host, !host.isEmpty else { throw DataIssue.format }
    let dbURL = try resolveDatabaseURL(profile: profile, home: home, explicitPath: explicitDatabase)
    let (version, rows) = try readRows(from: dbURL)
    let key: Data
    if let keyLoader {
      key = try await keyLoader()
    } else {
      key = try await ChromeKeyCache.shared.key {
        let password = try await Task.detached { try readSafeStoragePassword() }.value
        return try deriveKey(password: password)
      }
    }
    let header = buildCookieHeader(
      rows: rows, host: host, requestPath: url.path.isEmpty ? "/" : url.path,
      databaseVersion: version, key: key, now: now)
    guard !header.isEmpty else { throw ChromeCookieError.noMatchingCookies }
    return header
  }

  public static func fetchGeminiQuota(
    slot: Int, profile: String = "Default",
    home: URL = FileManager.default.homeDirectoryForCurrentUser,
    explicitDatabase: URL? = nil
  ) async throws -> Quota {
    let url = try AdditionalQuota.geminiURL(slot: slot)
    let header = try await cookieHeader(
      for: url, profile: profile, home: home, explicitDatabase: explicitDatabase)
    var q = try await AdditionalQuota.manualGemini(slot: slot, header: header)
    q.sourceTag = "Chrome Cookie"
    return q
  }
}
