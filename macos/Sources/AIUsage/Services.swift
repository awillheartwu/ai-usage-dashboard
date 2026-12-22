import Foundation
import Security
import SwiftUI
import UserNotifications
import WebKit

#if !MONOLITHIC
  import UsageCore
#endif

enum Vault {
  private static func query(_ web: Bool) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: web ? "local.aiusage.gemini" : "local.aiusage.deepseek",
      kSecAttrAccount as String: web ? "manual" : "balance",
    ]
  }
  static func save(_ key: String, web: Bool = false) throws {
    let query = query(web)
    if key.isEmpty {
      let rc = SecItemDelete(query as CFDictionary)
      guard rc == errSecSuccess || rc == errSecItemNotFound else { throw DataIssue.denied }
      return
    }
    let attrs = [kSecValueData as String: Data(key.utf8)]
    let rc = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
    if rc == errSecItemNotFound {
      guard SecItemAdd(query.merging(attrs) { _, n in n } as CFDictionary, nil) == errSecSuccess
      else { throw DataIssue.denied }
    } else if rc != errSecSuccess {
      throw DataIssue.denied
    }
  }
  static func hasManualCookie() -> Bool {
    SecItemCopyMatching(query(true) as CFDictionary, nil) == errSecSuccess
  }
  static func read(web: Bool = false) throws -> String {
    var out: CFTypeRef?
    var q = query(web)
    q[kSecReturnData as String] = true
    let status = SecItemCopyMatching(q as CFDictionary, &out)
    if status == errSecItemNotFound { throw DataIssue.login }
    guard status == errSecSuccess else { throw DataIssue.denied }
    guard let data = out as? Data,
      let key = String(data: data, encoding: .utf8)
    else { throw DataIssue.login }
    return key
  }

  private static func remoteQuery(_ hostId: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "local.aiusage.remote-ssh",
      kSecAttrAccount as String: hostId,
    ]
  }

  static func saveRemotePassword(_ password: String, hostId: String) throws {
    let q = remoteQuery(hostId)
    if password.isEmpty {
      let rc = SecItemDelete(q as CFDictionary)
      guard rc == errSecSuccess || rc == errSecItemNotFound else { throw DataIssue.denied }
      return
    }
    let attrs = [kSecValueData as String: Data(password.utf8)]
    let rc = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
    if rc == errSecItemNotFound {
      guard SecItemAdd(q.merging(attrs) { _, n in n } as CFDictionary, nil) == errSecSuccess
      else { throw DataIssue.denied }
    } else if rc != errSecSuccess {
      throw DataIssue.denied
    }
  }

  static func hasRemotePassword(hostId: String) -> Bool {
    SecItemCopyMatching(remoteQuery(hostId) as CFDictionary, nil) == errSecSuccess
  }

  static func readRemotePassword(hostId: String) -> String? {
    var out: CFTypeRef?
    var q = remoteQuery(hostId)
    q[kSecReturnData as String] = true
    guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
      let data = out as? Data,
      let text = String(data: data, encoding: .utf8),
      !text.isEmpty
    else { return nil }
    return text
  }

  static func deleteRemotePassword(hostId: String) {
    _ = SecItemDelete(remoteQuery(hostId) as CFDictionary)
  }
}

// Only use the account session created explicitly inside this app.
// WebKit handles cookies. No Chrome database, private browser keys or copied cookie headers.
@MainActor final class WebLogin: NSObject, WKNavigationDelegate, NSWindowDelegate {
  static let shared = WebLogin()
  private var window: NSWindow?
  private var slots: [Int: WKWebView] = [:]
  private var loginSlot: Int?
  private var enabled = false
  func configure(mode: GeminiWebMode, slots allowed: Set<Int>) {
    enabled = mode == .webKitFallback
    if let loginSlot, !enabled || !allowed.contains(loginSlot) { window?.close() }
    for slot in Array(slots.keys) where !enabled || !allowed.contains(slot) {
      slots.removeValue(forKey: slot)?.stopLoading()
    }
  }
  func windowWillClose(_ notification: Notification) {
    (window?.contentView as? WKWebView)?.stopLoading()
    window?.contentView = nil
    window = nil
    loginSlot = nil
  }
  func login(_ slot: Int) {
    guard enabled else { return }
    window?.close()
    loginSlot = slot
    let view = WKWebView()
    view.navigationDelegate = self
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 880, height: 700),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.delegate = self
    window.isReleasedWhenClosed = false
    window.title = "Gemini 网页 · 确认账号 \(slot)"
    window.contentView = view
    window.center()
    window.makeKeyAndOrderFront(nil)
    self.window = window
    view.load(URLRequest(url: URL(string: "https://gemini.google.com/u/\(slot)/usage")!))
  }
  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    guard navigationAction.targetFrame?.isMainFrame == true else {
      decisionHandler(.allow)
      return
    }
    let url = navigationAction.request.url
    decisionHandler(
      url?.scheme == "https"
        && ["accounts.google.com", "gemini.google.com", "myaccount.google.com"].contains(
          url?.host ?? "")
        ? .allow : .cancel)
  }
  func fetch(slot: Int) async throws -> Quota {
    guard enabled else { throw DataIssue.denied }
    // Create WKWebView strictly on demand and release immediately after fetch so WebKit
    // XPC child processes (WebContent/Networking/GPU) never linger in idle memory.
    let view = WKWebView()
    slots[slot]?.stopLoading()
    slots[slot] = view
    defer {
      view.stopLoading()
      view.navigationDelegate = nil
      if slots[slot] === view { slots.removeValue(forKey: slot) }
    }
    view.navigationDelegate = self
    let url = try AdditionalQuota.geminiURL(slot: slot)
    if view.url?.host != "gemini.google.com" {
      view.load(URLRequest(url: URL(string: "https://gemini.google.com/u/\(slot)/usage")!))
      for _ in 0..<60 {
        try await Task.sleep(for: .milliseconds(200))
        if !view.isLoading { break }
      }
    }
    guard view.url?.host == "gemini.google.com", view.url?.scheme == "https" else {
      throw DataIssue.login
    }
    let response = try await view.callAsyncJavaScript(
      """
      if(location.origin !== 'https://gemini.google.com') return '';
      const r = await fetch(endpoint,{credentials:'same-origin', redirect:'error', signal:AbortSignal.timeout(15000)});
      return [r.status, r.ok ? await r.text() : ''];
      """, arguments: ["endpoint": url.absoluteString], in: nil, contentWorld: .defaultClient)
    guard let parts = response as? [Any], parts.count == 2, let status = parts[0] as? Int,
      let text = parts[1] as? String
    else { throw DataIssue.login }
    try AdditionalQuota.checkStatus(status)
    return try AdditionalQuota.gemini(text, slot: slot)
  }
  func clear() async {
    window?.close()
    window = nil
    slots.removeAll()
    await WKWebsiteDataStore.default().removeData(
      ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
  }
}

enum Alerts {
  static func send(_ quota: Quota, previous: Quota?, threshold: Double) async {
    guard let previous, Date().timeIntervalSince(quota.time) < 120 else { return }
    if quota.id == "deepseek" {
      let low = quota.detail.hasPrefix("余额不足")
      if low != previous.detail.hasPrefix("余额不足") {
        let message = UNMutableNotificationContent()
        message.title = "DeepSeek"
        message.body = low ? "余额不足" : "余额恢复可用"
        try? await UNUserNotificationCenter.current().add(
          .init(identifier: "balance", content: message, trigger: nil))
      }
      return
    }
    guard previous.detail == quota.detail else { return }
    for b in quota.buckets {
      guard let old = previous.buckets.first(where: { $0.name == b.name }),
        (old.remaining <= threshold) != (b.remaining <= threshold)
      else { continue }
      let message = UNMutableNotificationContent()
      message.title = quota.title + " · " + b.name
      message.body = (b.remaining <= threshold ? "额度较低，剩余 " : "额度恢复，剩余 ") + "\(Int(b.remaining))%"
      try? await UNUserNotificationCenter.current().add(
        .init(identifier: quota.id + b.name, content: message, trigger: nil))
    }
  }
}

final class FileWatcher {
  private var streams: [DispatchSourceFileSystemObject] = []
  func refresh(_ roots: [URL], action: @escaping @Sendable () -> Void) {
    streams.forEach { $0.cancel() }
    streams.removeAll()
    for url in Set(roots) {
      let fd = open(url.path, O_EVTONLY)
      guard fd >= 0 else { continue }
      let s = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend],
        queue: .global(qos: .utility))
      s.setEventHandler(handler: action)
      s.setCancelHandler { close(fd) }
      streams.append(s)
      s.resume()
    }
  }
  deinit { streams.forEach { $0.cancel() } }
}
