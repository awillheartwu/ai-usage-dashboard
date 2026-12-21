import CommonCrypto
import CryptoKit
import Foundation
import SQLite3
import Testing
@testable import UsageCore

private func encryptChromeV10(_ plaintext: String, hostKey: String, dbVersion: Int, key: Data) -> Data {
  var payload = Data()
  if dbVersion >= 24 {
    payload.append(Data(SHA256.hash(data: Data(hostKey.utf8))))
  }
  payload.append(Data(plaintext.utf8))
  let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)
  var out = Data(count: payload.count + kCCBlockSizeAES128)
  var outLen = 0
  let status = out.withUnsafeMutableBytes { outBuf in
    payload.withUnsafeBytes { inBuf in
      key.withUnsafeBytes { keyBuf in
        iv.withUnsafeBytes { ivBuf in
          CCCrypt(
            CCOperation(kCCEncrypt),
            CCAlgorithm(kCCAlgorithmAES128),
            CCOptions(kCCOptionPKCS7Padding),
            keyBuf.baseAddress, key.count,
            ivBuf.baseAddress,
            inBuf.baseAddress, payload.count,
            outBuf.baseAddress, outBuf.count,
            &outLen
          )
        }
      }
    }
  }
  precondition(status == kCCSuccess)
  var result = Data("v10".utf8)
  result.append(out.prefix(outLen))
  return result
}

@Test func chromeCookieDecryptionMatchesV20AndV24AndFiltersDomainsAndExpiry() throws {
  let key = try ChromeCookies.deriveKey(password: "test-chrome-secret")
  #expect(key.count == 16)

  let v20 = encryptChromeV10("tok-20", hostKey: ".google.com", dbVersion: 20, key: key)
  #expect(ChromeCookies.decryptValue(v20, hostKey: ".google.com", databaseVersion: 20, key: key) == "tok-20")

  let v24 = encryptChromeV10("tok-24", hostKey: "gemini.google.com", dbVersion: 24, key: key)
  #expect(ChromeCookies.decryptValue(v24, hostKey: "gemini.google.com", databaseVersion: 24, key: key) == "tok-24")
  // Wrong host_key prefix must fail integrity check on DB v24
  #expect(ChromeCookies.decryptValue(v24, hostKey: "evil.example.com", databaseVersion: 24, key: key) == nil)

  let now = Date(timeIntervalSince1970: 1_800_000_000)
  let nowChrome = (Int64(now.timeIntervalSince1970 * 1000) + 11_644_473_600_000) * 1000
  let rows = [
    ChromeCookieRow(hostKey: ".google.com", name: "__Secure-1PSID", path: "/", expiresUTC: nowChrome + 3_600_000_000, encryptedValue: encryptChromeV10("broad", hostKey: ".google.com", dbVersion: 24, key: key)),
    ChromeCookieRow(hostKey: "gemini.google.com", name: "__Secure-1PSID", path: "/", expiresUTC: nowChrome + 3_600_000_000, encryptedValue: encryptChromeV10("exact", hostKey: "gemini.google.com", dbVersion: 24, key: key)),
    ChromeCookieRow(hostKey: ".google.com", name: "EXPIRED", path: "/", expiresUTC: nowChrome - 10_000, encryptedValue: encryptChromeV10("old", hostKey: ".google.com", dbVersion: 24, key: key)),
    ChromeCookieRow(hostKey: ".other.com", name: "OTHER", path: "/", expiresUTC: nowChrome + 3_600_000_000, value: "nope"),
    ChromeCookieRow(hostKey: "gemini.google.com", name: "PATH_ONLY", path: "/u/1", expiresUTC: 0, value: "slot1"),
  ]

  let header = ChromeCookies.buildCookieHeader(
    rows: rows, host: "gemini.google.com", requestPath: "/u/0/usage",
    databaseVersion: 24, key: key, now: now)
  #expect(header == "__Secure-1PSID=exact")
}

@Test func chromeCookieReadsTemporarySQLiteDatabaseReadOnly() async throws {
  let key = try ChromeCookies.deriveKey(password: "unit-test-pass")
  let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: tempDir) }
  let dbURL = tempDir.appendingPathComponent("Cookies")

  var db: OpaquePointer?
  #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
  let schema = """
    CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
    INSERT INTO meta VALUES('version', '24');
    CREATE TABLE cookies(host_key TEXT, name TEXT, path TEXT, expires_utc INTEGER, value TEXT, encrypted_value BLOB);
    """
  #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)

  let enc = encryptChromeV10("cookie-val-123", hostKey: ".google.com", dbVersion: 24, key: key)
  var stmt: OpaquePointer?
  #expect(sqlite3_prepare_v2(db, "INSERT INTO cookies VALUES(?, ?, ?, ?, ?, ?)", -1, &stmt, nil) == SQLITE_OK)
  sqlite3_bind_text(stmt, 1, ".google.com", -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
  sqlite3_bind_text(stmt, 2, "SID", -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
  sqlite3_bind_text(stmt, 3, "/", -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
  sqlite3_bind_int64(stmt, 4, 0)
  sqlite3_bind_text(stmt, 5, "", -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
  _ = enc.withUnsafeBytes { buf in
    sqlite3_bind_blob(stmt, 6, buf.baseAddress, Int32(enc.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
  }
  #expect(sqlite3_step(stmt) == SQLITE_DONE)
  sqlite3_finalize(stmt)
  sqlite3_close(db)

  let url = try AdditionalQuota.geminiURL(slot: 0)
  let header = try await ChromeCookies.cookieHeader(
    for: url, explicitDatabase: dbURL, keyLoader: { key })
  #expect(header == "SID=cookie-val-123")
}

@Test func chromeCookieRejectsUnsafeProfileNames() throws {
  #expect(throws: ChromeCookieError.invalidProfile) {
    _ = try ChromeCookies.resolveDatabaseURL(profile: "../etc")
  }
  #expect(throws: ChromeCookieError.invalidProfile) {
    _ = try ChromeCookies.resolveDatabaseURL(profile: "Profile/../../bad")
  }
}
