import Foundation
import Testing

@testable import UsageCore

@Test func snapshotRoundTrip() throws {
  let value = Quota(
    "agy", "Antigravity", "", [Bucket("Gemini 5h", 0, Date(timeIntervalSince1970: 100))])
  let decoded = try JSONDecoder().decode(Quota.self, from: JSONEncoder().encode(value))
  #expect(decoded == value)
}
