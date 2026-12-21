// From macos/: swiftc -swift-version 6 -O -whole-module-optimization Sources/UsageCore/*.swift Benchmarks/Refresh.swift -o /tmp/usage-bench
// Run with 0 for pagination or an account count for snapshots. Add -D OLD for pre-batch sources.
import Foundation


private func usage() -> rusage_info_v6 {
  var r = rusage_info_v6()
  let rc = withUnsafeMutablePointer(to: &r) { p in
    p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
      proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
    }
  }
  precondition(rc == 0)
  return r
}

@main struct RefreshBenchmark {
  static func main() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try Store(directory: root)
    let now = Date()
    let n = Int(CommandLine.arguments.dropFirst().first ?? "") ?? 12
    let quotas = (0..<max(n, 0)).map {
      Quota(String($0), "q", "", [Bucket("5h", 50, nil), Bucket("7d", 75, nil)], time: now)
    }
    if n == 0 {
      // Keep fixture creation out of the measured process peak.
      let sql = """
        WITH RECURSIVE x(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM x WHERE i<150000)
        INSERT INTO events(id,time,provider,session,account)
        SELECT printf('%064d',i),i,'p','s','a' FROM x
        """
      let seed = Process()
      seed.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
      seed.arguments = [root.appendingPathComponent("usage.sqlite").path, sql]
      try seed.run()
      seed.waitUntilExit()
      guard seed.terminationStatus == 0 else { throw StoreError.database }
    }
    for run in 0..<(n == 0 ? 2 : 1) {
      let a = usage()
      let start = ContinuousClock.now
      let cpu = clock()
      if n > 0 {
        #if OLD
          for q in quotas { _ = try await store.observe(q, now: now) }
        #else
          _ = try await store.observeBatch(quotas, now: now)
        #endif
      } else {
        for i in (run == 0 ? 0..<1 : 1..<11) {
          let page = try await store.requestsPage(
            from: Date(timeIntervalSince1970: 0), to: now, account: "a", page: i)
          precondition(page.totalCount == 150000 && page.items.count == 50)
          precondition(page.items.first?.time.timeIntervalSince1970 == Double(150000 - i * 50))
        }
      }
      let seconds = Double(clock() - cpu) / Double(CLOCKS_PER_SEC)
      let elapsed = start.duration(to: .now)
      let b = usage()
      print(n, run, elapsed, "CPU seconds", seconds, "write bytes",
        b.ri_diskio_byteswritten - a.ri_diskio_byteswritten,
        "logical writes", b.ri_logical_writes - a.ri_logical_writes,
        "energy nJ", b.ri_energy_nj - a.ri_energy_nj,
        "process peak bytes", b.ri_lifetime_max_phys_footprint)
    }
  }
}
