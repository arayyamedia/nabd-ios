// The core against a real Nabd server (skipped unless NABD_E2E_ENDPOINT is set). The Nabd service's test suite runs
// it with a fresh app and then checks what the server stored.
import CryptoKit
import XCTest
@testable import Nabd

final class E2ETests: XCTestCase {
  func identity(_ app: String, _ ext: String, _ secret: String, ttl: Int = 600) -> String {
    let exp = Int(Date().timeIntervalSince1970) + ttl
    let mac = HMAC<SHA256>.authenticationCode(for: Data("\(app)|\(ext)|\(exp)".utf8), using: SymmetricKey(data: Data(secret.utf8)))
    let b64 = Data(mac).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
    return "\(exp).\(b64)"
  }

  func testAgainstARealNabd() async throws {
    let env = ProcessInfo.processInfo.environment
    guard let ep = env["NABD_E2E_ENDPOINT"], let app = env["NABD_E2E_APP_ID"], let secret = env["NABD_E2E_IDENTITY_SECRET"]
    else { throw XCTSkip("NABD_E2E_ENDPOINT not set") }
    let phone = FakePhone()
    phone.token = String(repeating: "e2", count: 32)
    var log: [String] = []
    func make() -> NabdCore { NabdCore(native: phone, api: NabdAPI(endpoint: URL(string: ep)!, appId: app), log: { log.append($0) }) }

    let c = make()
    await c.start()
    let id = try XCTUnwrap(c.deviceId, "registered: \(log)")
    try await c.setTags(["city": "kw"])  // before login: Nabd clears tags on login, the SDK sends them again
    var synced = await c.tagsSynced()
    XCTAssertTrue(synced)

    // a token signed with the wrong secret is refused and reported
    do {
      try await c.login("444", identity(app, "444", "not-the-secret"))
      XCTFail("a forged identity token was accepted")
    } catch let e as NabdError {
      XCTAssertEqual(e.status, 403)
      XCTAssertTrue(e.code.hasPrefix("identity_"), e.code)
    }
    try await c.login("333", identity(app, "333", secret))
    XCTAssertEqual(c.externalId, "333")
    var r = await c.reachable("333")
    XCTAssertTrue(r)
    try await c.setTags(["plan": "pro"])
    synced = await c.tagsSynced()
    XCTAssertTrue(synced)

    // Live Activities: a start token and a running activity, then stop and resume
    phone.la = [
      ["kind": "start", "activity_type": "OrderAttributes", "token": String(repeating: "ab", count: 32)],
      ["kind": "activity", "activity_id": "order-1", "activity_type": "OrderAttributes", "token": String(repeating: "cd", count: 32)],
    ]
    await c.sync(force: true)
    XCTAssertNil(phone.kv["la_pending"], "accepted: \(log)")
    let stopped = await c.stopLiveActivities()
    XCTAssertTrue(stopped)
    await c.resumeLiveActivities()
    phone.la = [["kind": "start", "activity_type": "OrderAttributes", "token": String(repeating: "ef", count: 32)]]
    await c.sync(force: true)
    XCTAssertNil(phone.kv["la_pending"])

    // the app restarts: the saved credential proves the same device, the login stays
    let again = make()
    await again.sync(force: true)
    XCTAssertEqual(again.deviceId, id)
    r = await again.reachable("333")
    XCTAssertTrue(r)
    try await again.setPushEnabled(true)

    if let out = env["NABD_E2E_OUT"] { try Data(id.utf8).write(to: URL(fileURLWithPath: out)) }
  }
}
