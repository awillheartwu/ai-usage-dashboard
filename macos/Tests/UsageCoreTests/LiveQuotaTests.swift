import Darwin
import Foundation
import Testing

@testable import UsageCore

// MARK: - Test helpers

private func liveQuotaTestDirectory() throws -> URL {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("live-quota-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  return directory
}

private func liveQuotaShellQuote(_ value: String) -> String {
  "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

private func liveQuotaWriteScript(
  _ body: String,
  in directory: URL,
  name: String
) throws -> URL {
  let url = directory.appendingPathComponent(name)
  try ("#!/bin/sh\n" + body).write(to: url, atomically: true, encoding: .utf8)
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
  return url
}

private func liveQuotaReadPID(_ path: String) -> Int32? {
  guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
  return Int32(text.trimmingCharacters(in: .whitespacesAndNewlines))
}

private func liveQuotaProcessIsGone(_ pid: Int32) -> Bool {
  if kill(pid, 0) == 0 { return false }
  return errno == ESRCH
}

private func liveQuotaCaughtError(_ body: () async throws -> Void) async -> LiveQuotaError? {
  do {
    try await body()
    return nil
  } catch let error as LiveQuotaError {
    return error
  } catch {
    return nil
  }
}

private actor LiveQuotaTestRequestRecorder {
  private(set) var requests: [LiveQuotaHTTPRequest] = []

  func record(_ request: LiveQuotaHTTPRequest) {
    requests.append(request)
  }
}

// MARK: - Codex app-server

@Test func liveQuotaCodexReadsRateLimitPoolsAndCleansUp() async throws {
  let directory = try liveQuotaTestDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }

  let inputLog = directory.appendingPathComponent("codex-input.log").path
  let pidPath = directory.appendingPathComponent("codex.pid").path
  let script = try liveQuotaWriteScript(
    """
    echo $$ > \(liveQuotaShellQuote(pidPath))
    while IFS= read -r line; do
      printf '%s\\n' "$line" >> \(liveQuotaShellQuote(inputLog))
      case "$line" in
        *'"initialize"'*)
          echo '{"id":1,"result":{"userAgent":"fake-codex"}}'
          ;;
        *'"initialized"'*)
          ;;
        *'"account/read"'*)
          echo '{"method":"account/updated","params":{}}'
          echo '{"id":2,"result":{"account":{"type":"chatgpt","planType":"plus","email":"private@example.com"},"requiresOpenaiAuth":true}}'
          ;;
        *'"account/rateLimits/read"'*)
          echo '{"method":"account/rateLimits/updated","params":{}}'
          echo '{"id":3,"result":{"rateLimits":{"primary":{"usedPercent":12,"windowDurationMins":300,"resetsAt":1766200000},"secondary":{"usedPercent":50,"windowDurationMins":10080,"resetsAt":1766800000}},"rateLimitsByLimitId":{"gpt-5":{"limitId":"gpt-5","limitName":"GPT-5","primary":{"usedPercent":105,"windowDurationMins":300,"resetsAt":1766200100},"secondary":{"usedPercent":-5,"windowDurationMins":10080}},"codex":{"limitId":"codex","limitName":"Codex","primary":{"usedPercent":12,"windowDurationMins":300,"resetsAt":1766200000},"secondary":{"usedPercent":50,"windowDurationMins":10080,"resetsAt":1766800000}}}}}'
          ;;
      esac
    done
    """, in: directory, name: "fake-codex")

  let quota = try await LiveQuota.codex(executable: script, timeout: 5)

  #expect(quota.id == "codex")
  #expect(quota.title == "Codex")
  #expect(quota.detail == "ChatGPT · Plus")
  #expect(quota.buckets.count == 4)
  #expect(
    quota.buckets.map(\.name) == [
      "Codex · 5 小时",
      "Codex · 每周",
      "GPT-5 · 5 小时",
      "GPT-5 · 每周",
    ])
  #expect(abs(quota.buckets[0].remaining - 88) < 0.0001)
  #expect(abs(quota.buckets[1].remaining - 50) < 0.0001)
  #expect(abs(quota.buckets[2].remaining - 0) < 0.0001)
  #expect(abs(quota.buckets[3].remaining - 100) < 0.0001)
  #expect(quota.buckets.allSatisfy { $0.remaining >= 0 && $0.remaining <= 100 })
  #expect(abs((quota.buckets[0].reset?.timeIntervalSince1970 ?? 0) - 1_766_200_000) < 1)
  #expect(abs((quota.buckets[1].reset?.timeIntervalSince1970 ?? 0) - 1_766_800_000) < 1)
  #expect(quota.buckets[3].reset == nil)

  let encoded = try JSONEncoder().encode(quota)
  let encodedText = String(decoding: encoded, as: UTF8.self)
  #expect(!encodedText.contains("private@example.com"))

  let logText = try String(contentsOfFile: inputLog, encoding: .utf8)
  let lines = logText.split(separator: "\n").map(String.init)
  let methods = lines.compactMap { line -> String? in
    guard let data = line.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else {
      return nil
    }
    return object["method"] as? String
  }
  #expect(methods == ["initialize", "initialized", "account/read", "account/rateLimits/read"])

  let pid = try #require(liveQuotaReadPID(pidPath))
  #expect(liveQuotaProcessIsGone(pid))
}

@Test func liveQuotaCodexFallsBackToSinglePoolAndHandlesNotLoggedIn() async throws {
  let directory = try liveQuotaTestDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }

  let singleScript = try liveQuotaWriteScript(
    """
    while IFS= read -r line; do
      case "$line" in
        *'"initialize"'*)
          echo '{"id":1,"result":{"userAgent":"fake-codex"}}'
          ;;
        *'"account/read"'*)
          echo '{"id":2,"result":{"account":{"type":"apiKey"},"requiresOpenaiAuth":false}}'
          ;;
        *'"account/rateLimits/read"'*)
          echo '{"id":3,"result":{"rateLimits":{"primary":{"usedPercent":0,"windowDurationMins":300,"resetsAt":1766200000},"secondary":{"usedPercent":100,"windowDurationMins":10080}},"rateLimitsByLimitId":null}}'
          ;;
      esac
    done
    """, in: directory, name: "fake-codex-single")

  let single = try await LiveQuota.codex(executable: singleScript, timeout: 5)
  #expect(single.detail == "API Key")
  #expect(single.buckets.map(\.name) == ["5 小时", "每周"])
  #expect(abs(single.buckets[0].remaining - 100) < 0.0001)
  #expect(abs(single.buckets[1].remaining - 0) < 0.0001)
  #expect(single.buckets[1].reset == nil)

  let notLoggedLog = directory.appendingPathComponent("not-logged-input.log").path
  let notLoggedScript = try liveQuotaWriteScript(
    """
    while IFS= read -r line; do
      printf '%s\\n' "$line" >> \(liveQuotaShellQuote(notLoggedLog))
      case "$line" in
        *'"initialize"'*)
          echo '{"id":1,"result":{"userAgent":"fake-codex"}}'
          ;;
        *'"account/read"'*)
          echo '{"id":2,"result":{"account":null,"requiresOpenaiAuth":true}}'
          ;;
      esac
    done
    """, in: directory, name: "fake-codex-not-logged")

  let error = await liveQuotaCaughtError {
    _ = try await LiveQuota.codex(executable: notLoggedScript, timeout: 5)
  }
  #expect(error == .notLoggedIn("codex"))
  let notLoggedText = try String(contentsOfFile: notLoggedLog, encoding: .utf8)
  #expect(!notLoggedText.contains("account/rateLimits/read"))
}

@Test func liveQuotaCodexReportsProtocolErrorsWithoutLeakingDetails() async throws {
  let directory = try liveQuotaTestDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }

  let rpcScript = try liveQuotaWriteScript(
    """
    while IFS= read -r line; do
      case "$line" in
        *'"initialize"'*)
          echo '{"id":1,"result":{"userAgent":"fake-codex"}}'
          ;;
        *'"account/read"'*)
          echo '{"id":2,"error":{"code":-32000,"message":"internal failure secret-value"}}'
          ;;
      esac
    done
    """, in: directory, name: "fake-codex-rpc-error")

  let rpcError = await liveQuotaCaughtError {
    _ = try await LiveQuota.codex(executable: rpcScript, timeout: 5)
  }
  #expect(rpcError == .rpcError("codex", code: -32000))
  #expect(rpcError?.localizedDescription.contains("secret-value") == false)

  let protocolScript = try liveQuotaWriteScript(
    """
    while IFS= read -r line; do
      echo '{"id":1,"error":{"code":-32601,"message":"Method not found: initialize"}}'
    done
    """, in: directory, name: "fake-codex-protocol")

  let protocolError = await liveQuotaCaughtError {
    _ = try await LiveQuota.codex(executable: protocolScript, timeout: 5)
  }
  #expect(protocolError == .unsupportedProtocol("codex"))

  let invalidScript = try liveQuotaWriteScript(
    """
    echo 'not-json'
    """, in: directory, name: "fake-codex-invalid")

  let invalidError = await liveQuotaCaughtError {
    _ = try await LiveQuota.codex(executable: invalidScript, timeout: 5)
  }
  #expect(invalidError == .invalidResponse("codex"))

  let missingError = await liveQuotaCaughtError {
    _ = try await LiveQuota.codex(
      executable: directory.appendingPathComponent("missing-codex"),
      timeout: 1
    )
  }
  #expect(missingError == .cliNotFound("codex"))
}

@Test func liveQuotaCodexTimeoutTerminatesChild() async throws {
  let directory = try liveQuotaTestDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }

  let pidPath = directory.appendingPathComponent("codex-timeout.pid").path
  let script = try liveQuotaWriteScript(
    """
    echo $$ > \(liveQuotaShellQuote(pidPath))
    exec /bin/sleep 10
    """, in: directory, name: "fake-codex-timeout")

  let error = await liveQuotaCaughtError {
    _ = try await LiveQuota.codex(executable: script, timeout: 2.5)
  }
  #expect(error == .timedOut("codex"))
  let pid = try #require(liveQuotaReadPID(pidPath))
  #expect(liveQuotaProcessIsGone(pid))
}

// MARK: - Antigravity (agy)

@Test func liveQuotaAgyNormalizesGroupsAndSortsWindows() async throws {
  let directory = try liveQuotaTestDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }

  let argumentLog = directory.appendingPathComponent("agy-args.log").path
  let script = try liveQuotaWriteScript(
    """
    printf '%s\\n' "$*" > \(liveQuotaShellQuote(argumentLog))
    cat <<'JSON'
    {
      "status": "SUCCESS",
      "command": {
        "name": "usage",
        "data": {
          "groups": [
            {
              "name": "Gemini Models",
              "buckets": [
                {"id": "gemini-weekly", "name": "Weekly Limit Remaining", "window": "weekly", "remaining_fraction": 0.0086, "reset_time": "2026-12-20T02:22:36Z"},
                {"id": "gemini-5h", "name": "Five Hour Limit Remaining", "window": "5h", "remaining_fraction": 0.9388, "reset_time": "2026-12-17T14:59:31Z"}
              ]
            },
            {
              "name": "Claude and GPT models",
              "buckets": [
                {"id": "3p-weekly", "name": "Weekly Limit Remaining", "window": "weekly", "remaining_fraction": 0.5, "reset_time": 1797733356},
                {"id": "3p-5h", "name": "Five Hour Limit Remaining", "window": "5h", "remaining_fraction": 1}
              ]
            }
          ]
        }
      }
    }
    JSON
    """, in: directory, name: "fake-agy")

  let quota = try await LiveQuota.agy(executable: script, timeout: 5)

  #expect(quota.id == "agy")
  #expect(quota.title == "Antigravity")
  #expect(
    quota.buckets.map(\.name) == [
      "Gemini · 5 小时",
      "Gemini · 每周",
      "Claude / GPT · 5 小时",
      "Claude / GPT · 每周",
    ])
  #expect(abs(quota.buckets[0].remaining - 93.88) < 0.0001)
  #expect(abs(quota.buckets[1].remaining - 0.86) < 0.0001)
  #expect(abs(quota.buckets[2].remaining - 100) < 0.0001)
  #expect(abs(quota.buckets[3].remaining - 50) < 0.0001)
  #expect(quota.buckets.allSatisfy { $0.remaining >= 0 && $0.remaining <= 100 })
  #expect(abs((quota.buckets[0].reset?.timeIntervalSince1970 ?? 0) - 1_797_519_571) < 1)
  #expect(quota.buckets[2].reset == nil)
  #expect(abs((quota.buckets[3].reset?.timeIntervalSince1970 ?? 0) - 1_797_733_356) < 1)

  let args = try String(contentsOfFile: argumentLog, encoding: .utf8)
    .trimmingCharacters(in: .whitespacesAndNewlines)
  #expect(args == "usage --json")
}

@Test func liveQuotaAgyClampsFractionsAndMapsErrors() async throws {
  let directory = try liveQuotaTestDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }

  let clampScript = try liveQuotaWriteScript(
    """
    echo '{"status":"SUCCESS","command":{"data":{"groups":[{"display_name":"Gemini Models","buckets":[{"bucket_id":"five-low","window":"5h","remaining_fraction":-0.2},{"bucket_id":"five-high","window":"5h","remaining_fraction":1.5},{"bucket_id":"daily-text","window":"daily","remaining_fraction":"0.25"},{"bucket_id":"missing-fraction","window":"weekly"}]}]}}}'
    """, in: directory, name: "fake-agy-clamp")

  let clamped = try await LiveQuota.agy(executable: clampScript, timeout: 5)
  #expect(clamped.buckets.count == 3)
  #expect(clamped.buckets.map(\.name) == ["Gemini · 5 小时", "Gemini · 5 小时", "Gemini · 每天"])
  #expect(abs(clamped.buckets[0].remaining - 0) < 0.0001)
  #expect(abs(clamped.buckets[1].remaining - 100) < 0.0001)
  #expect(abs(clamped.buckets[2].remaining - 25) < 0.0001)

  let validationScript = try liveQuotaWriteScript(
    """
    echo '{"status":"VALIDATION_REQUIRED"}'
    """, in: directory, name: "fake-agy-validation")
  let validationError = await liveQuotaCaughtError {
    _ = try await LiveQuota.agy(executable: validationScript, timeout: 5)
  }
  #expect(validationError == .validationRequired("agy"))

  let stderrValidationScript = try liveQuotaWriteScript(
    """
    echo 'VALIDATION_REQUIRED' >&2
    exit 1
    """, in: directory, name: "fake-agy-stderr-validation")
  let stderrValidationError = await liveQuotaCaughtError {
    _ = try await LiveQuota.agy(executable: stderrValidationScript, timeout: 5)
  }
  #expect(stderrValidationError == .validationRequired("agy"))

  let invalidScript = try liveQuotaWriteScript(
    """
    echo 'not-json'
    """, in: directory, name: "fake-agy-invalid")
  let invalidError = await liveQuotaCaughtError {
    _ = try await LiveQuota.agy(executable: invalidScript, timeout: 5)
  }
  #expect(invalidError == .invalidResponse("agy"))

  let emptyScript = try liveQuotaWriteScript(
    """
    echo '{"status":"SUCCESS","command":{"data":{"groups":[]}}}'
    """, in: directory, name: "fake-agy-empty")
  let emptyError = await liveQuotaCaughtError {
    _ = try await LiveQuota.agy(executable: emptyScript, timeout: 5)
  }
  #expect(emptyError == .noQuota("agy"))

  let failedScript = try liveQuotaWriteScript(
    """
    exit 2
    """, in: directory, name: "fake-agy-failed")
  let failedError = await liveQuotaCaughtError {
    _ = try await LiveQuota.agy(executable: failedScript, timeout: 5)
  }
  #expect(failedError == .processFailed("agy", code: 2))

  let missingError = await liveQuotaCaughtError {
    _ = try await LiveQuota.agy(
      executable: directory.appendingPathComponent("missing-agy"),
      timeout: 1
    )
  }
  #expect(missingError == .cliNotFound("agy"))
}

@Test func liveQuotaAgyTimeoutTerminatesChild() async throws {
  let directory = try liveQuotaTestDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }

  let pidPath = directory.appendingPathComponent("agy-timeout.pid").path
  let script = try liveQuotaWriteScript(
    """
    echo $$ > \(liveQuotaShellQuote(pidPath))
    exec /bin/sleep 10
    """, in: directory, name: "fake-agy-timeout")

  let error = await liveQuotaCaughtError {
    _ = try await LiveQuota.agy(executable: script, timeout: 2.5)
  }
  #expect(error == .timedOut("agy"))
  let pid = try #require(liveQuotaReadPID(pidPath))
  #expect(liveQuotaProcessIsGone(pid))
}

// MARK: - DeepSeek official balance

@Test func liveQuotaDeepSeekPlacesBalanceInDetail() async throws {
  let recorder = LiveQuotaTestRequestRecorder()
  let body =
    #"{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"110.00","granted_balance":"10.00","topped_up_balance":"100.00"},{"currency":"USD","total_balance":"15.50","granted_balance":"0.00","topped_up_balance":"15.50"}]}"#
  let transport: LiveQuotaHTTPTransport = { request in
    await recorder.record(request)
    return LiveQuotaHTTPResponse(data: Data(body.utf8), statusCode: 200)
  }

  let quota = try await LiveQuota.deepSeek(key: "  test-key\n", timeout: 9, transport: transport)
  let requests = await recorder.requests
  #expect(requests.count == 1)
  let request = try #require(requests.first)
  #expect(request.url.absoluteString == "https://api.deepseek.com/user/balance")
  #expect(request.method == "GET")
  #expect(request.headers["Authorization"] == "Bearer test-key")
  #expect(request.headers["Accept"] == "application/json")
  #expect(abs(request.timeout - 9) < 0.0001)

  #expect(quota.id == "deepseek")
  #expect(quota.title == "DeepSeek")
  #expect(quota.buckets.isEmpty)
  #expect(quota.detail == "可用 · CNY 110.00（赠送 10.00，充值 100.00） · USD 15.50（赠送 0.00，充值 15.50）")

  let unavailableBody =
    #"{"is_available":false,"balance_infos":[{"currency":"CNY","total_balance":"0.00"}]}"#
  let unavailableTransport: LiveQuotaHTTPTransport = { _ in
    LiveQuotaHTTPResponse(data: Data(unavailableBody.utf8), statusCode: 200)
  }
  let unavailable = try await LiveQuota.deepSeek(key: "test-key", transport: unavailableTransport)
  #expect(unavailable.id == "deepseek")
  #expect(unavailable.detail == "余额不足 · CNY 0.00")
  #expect(unavailable.buckets.isEmpty)
}

@Test func liveQuotaDeepSeekSeparatesErrorsAndProtectsKey() async throws {
  let recorder = LiveQuotaTestRequestRecorder()
  let unusedTransport: LiveQuotaHTTPTransport = { request in
    await recorder.record(request)
    return LiveQuotaHTTPResponse(data: Data(), statusCode: 200)
  }
  let missing = await liveQuotaCaughtError {
    _ = try await LiveQuota.deepSeek(key: "   ", timeout: 5, transport: unusedTransport)
  }
  #expect(missing == .missingCredential("deepseek"))
  let missingPublic = await liveQuotaCaughtError {
    _ = try await LiveQuota.deepSeek(key: "  ")
  }
  #expect(missingPublic == .missingCredential("deepseek"))
  let missingRequests = await recorder.requests
  #expect(missingRequests.isEmpty)

  let statusCases: [(Int, String, LiveQuotaError)] = [
    (401, #"{"error":"invalid key"}"#, .unauthorized("deepseek")),
    (403, #"{"error":"forbidden"}"#, .unauthorized("deepseek")),
    (402, #"{"error":"insufficient balance"}"#, .insufficientBalance("deepseek")),
    (429, #"{"error":"rate limited"}"#, .rateLimited("deepseek")),
    (503, #"{"error":"unavailable"}"#, .serviceUnavailable("deepseek", status: 503)),
    (418, #"{"error":"teapot"}"#, .httpStatus("deepseek", code: 418)),
  ]
  for (status, body, expected) in statusCases {
    let transport: LiveQuotaHTTPTransport = { _ in
      LiveQuotaHTTPResponse(data: Data(body.utf8), statusCode: status)
    }
    let error = await liveQuotaCaughtError {
      _ = try await LiveQuota.deepSeek(key: "super-secret-key", timeout: 5, transport: transport)
    }
    #expect(error == expected)
    #expect(error?.localizedDescription.contains("super-secret-key") == false)
  }

  let malformedTransport: LiveQuotaHTTPTransport = { _ in
    LiveQuotaHTTPResponse(data: Data("not-json".utf8), statusCode: 200)
  }
  let malformed = await liveQuotaCaughtError {
    _ = try await LiveQuota.deepSeek(key: "test-key", timeout: 5, transport: malformedTransport)
  }
  #expect(malformed == .invalidResponse("deepseek"))

  let emptyBalanceTransport: LiveQuotaHTTPTransport = { _ in
    let body = #"{"is_available":true,"balance_infos":[]}"#
    return LiveQuotaHTTPResponse(data: Data(body.utf8), statusCode: 200)
  }
  let emptyBalance = await liveQuotaCaughtError {
    _ = try await LiveQuota.deepSeek(key: "test-key", timeout: 5, transport: emptyBalanceTransport)
  }
  #expect(emptyBalance == .noQuota("deepseek"))

  let timeoutTransport: LiveQuotaHTTPTransport = { _ in
    throw URLError(.timedOut)
  }
  let timeoutError = await liveQuotaCaughtError {
    _ = try await LiveQuota.deepSeek(key: "test-key", timeout: 5, transport: timeoutTransport)
  }
  #expect(timeoutError == .timedOut("deepseek"))

  let offlineTransport: LiveQuotaHTTPTransport = { _ in
    throw URLError(.notConnectedToInternet)
  }
  let offlineError = await liveQuotaCaughtError {
    _ = try await LiveQuota.deepSeek(key: "test-key", timeout: 5, transport: offlineTransport)
  }
  #expect(offlineError == .network("deepseek"))

  let secretTransport: LiveQuotaHTTPTransport = { _ in
    throw NSError(
      domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "secret-key-detail"])
  }
  let secretError = await liveQuotaCaughtError {
    _ = try await LiveQuota.deepSeek(key: "test-key", timeout: 5, transport: secretTransport)
  }
  #expect(secretError == .network("deepseek"))
  #expect(secretError?.localizedDescription.contains("secret-key-detail") == false)
}

@Test func t3QuotaIsolatesProfilesRejectsWrongLoginAndCleansUp() async throws {
  let base = try liveQuotaTestDirectory().resolvingSymlinksInPath()
  defer { try? FileManager.default.removeItem(at: base) }
  let trace = base.appendingPathComponent("runs")
  var config = LocalConfig(url: nil)
  var files = [URL]()
  for name in ["first", "second"] {
    let email = name + "@example.org"
    config.accounts.append(.init(id: name, label: name, managerHash: nil, ccHash: nil,
      provider: nil, hash: LocalConfig.digest(email)))
    let dir = base.appendingPathComponent(".t3/userdata/providers/antigravity/" + LocalConfig.digest(name) + "/antigravity-acp")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("antigravity-oauth-token")
    try JSONSerialization.data(withJSONObject: ["id_token_email": email]).write(to: file)
    files.append(file)
  }
  let script = try liveQuotaWriteScript("""
    set -eu
    test "$1" = --log-file && test "$3" = usage && test "$4" = --json
    echo "$HOME" >> \(liveQuotaShellQuote(trace.path))
    token="$HOME/.gemini/antigravity-cli/antigravity-oauth-token"
    test "$(stat -f '%Lp' "$token")" = 600
    if grep -q first "$token"; then login=first; pct=0.75; else login=second; pct=0.25; fi
    if [ -f \(liveQuotaShellQuote(trace.path + ".switch")) ]; then login=first; fi
    echo refreshed > "$token"
    echo "applyAuthResult: email=$login@example.org, authMethod=test" > "$2"
    echo '{"command":{"data":{"groups":[{"name":"Gemini","buckets":[{"window":"5h","remaining_fraction":'"${pct}"'}]}]}}}'
    """, in: base, name: "agy")
  let both = try await T3AgyQuota.query(home: base, config: config, executable: script)
  #expect(both.quotas.map(\.id) == ["agy-first", "agy-second"])
  #expect(both.quotas.map { $0.buckets.first?.remaining } == [75, 25])
  try Data().write(to: URL(fileURLWithPath: trace.path + ".switch"))
  let partial = try await T3AgyQuota.query(home: base, config: config, executable: script)
  #expect(partial.failed == ["second"])
  #expect(partial.quotas.map(\.id) == ["agy-first"])
  let paths = try String(contentsOf: trace, encoding: .utf8).split(separator: "\n")
  #expect(Set(paths).count == 4)
  for path in paths { #expect(!FileManager.default.fileExists(atPath: String(path))) }
  for (file, account) in zip(files, config.accounts) { #expect(LocalConfig.identity(file) == account.hash) }
}
