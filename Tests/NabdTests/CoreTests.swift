// The core, tested on a Mac without a phone: a fake phone and a tiny fake Nabd behind URLProtocol.
// The same cases as the Flutter SDK's test/core_test.dart.
import XCTest
@testable import Nabd

/// The phone, without a phone.
final class FakePhone: NabdNative {
  var token: String? = String(repeating: "a", count: 64)
  var permission = "granted"
  var kv: [String: String] = [:]
  var secret: String?
  var la: [[String: Any]] = []  // what iOS gave (NabdLiveActivities), taken once
  var laOn = true

  func deviceInfo() async -> [String: Any] {
    var i: [String: Any] = [
      "platform": "ios", "apns_env": "sandbox", "permission": permission, "locale": "ar-KW",
      "timezone": "Asia/Kuwait", "app_version": "1.0.0", "os_version": "18.2", "model": "iPhone17,1",
    ]
    if let t = token { i["token"] = t }
    return i
  }
  func kvGet(_ key: String) -> String? { kv[key] }
  func kvSet(_ key: String, _ value: String?) { kv[key] = value }
  func secretGet() -> String? { secret }
  func secretSet(_ value: String?) { secret = value }
  func laTake() -> [[String: Any]] {
    if !laOn { la = []; return [] }  // like iOS: nothing is queued while stopped
    let l = la
    la = []
    return l
  }
  func laSetEnabled(_ on: Bool) {
    laOn = on
    if !on { la = [] }  // like iOS: what was not sent is dropped
  }
}

struct Call: CustomStringConvertible {
  let method: String, path: String, auth: String?, body: [String: Any]
  var description: String { "\(method) \(path)" }
}

/// A tiny Nabd: remembers calls; answers like the real SDK API.
final class FakeNabd {
  static var current: FakeNabd!
  var calls: [Call] = []
  var validSecrets: [String: String] = [:]  // device id -> secret
  var tags: [String: [String: String]] = [:]
  var linked: [String: String?] = [:]
  var patches: [[String: Any]] = []
  var liveItems: [[String: Any]] = []
  var liveClears = 0
  var failStatus: Int?
  var n = 0
  var down = false
  var logoutDown = false
  var refuseLoginCode: String?

  func answer(_ req: URLRequest, _ bodyData: Data?) -> (Int, Any?) {
    let body = bodyData.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
    let auth = req.value(forHTTPHeaderField: "Authorization")
    let path = req.url!.path
    let method = req.httpMethod ?? "GET"
    calls.append(Call(method: method, path: path, auth: auth, body: body))
    if down { return (503, ["error": ["code": "down", "message": "down"]]) }
    var proven: String?
    if let a = auth, a.hasPrefix("Device ") {
      let rest = a.dropFirst(7)
      if let dot = rest.firstIndex(of: ".") {
        let id = String(rest[..<dot]), s = String(rest[rest.index(after: dot)...])
        if validSecrets[id] == s { proven = id }
      }
    }
    if path == "/v1/sdk/devices" {
      if let p = proven { return (200, ["device_id": p, "device_secret": NSNull(), "linked": true]) }
      n += 1
      let id = "00000000-0000-4000-8000-" + String(format: "%012d", n)
      let s = String(repeating: "S", count: 42) + "\(n)"
      validSecrets[id] = s
      tags[id] = [:]
      return (201, ["device_id": id, "device_secret": s, "linked": false])
    }
    guard let p = proven else { return (401, ["error": ["code": "device_unknown", "message": "no"]]) }
    if let f = failStatus { return (f, ["error": ["code": "temporary", "message": "try later"]]) }
    if method == "PATCH" {
      patches.append(body)
      if let t = body["tags"] as? [String: Any] {
        if t.count > 100 { return (422, ["error": ["code": "too_many_tags", "message": "At most 100 tags per call."]]) }
        for (k, v) in t { if v is NSNull { tags[p]![k] = nil } else { tags[p]![k] = "\(v)" } }
      }
      return (200, ["ok": true])
    }
    if method == "DELETE" && path.hasSuffix("/live-activities") {
      liveClears += 1
      return (200, ["ok": true, "removed": 2])
    }
    if method == "PUT" && path.hasSuffix("/live-activities") {
      liveItems.append(contentsOf: body["items"] as? [[String: Any]] ?? [])
      return (200, ["ok": true])
    }
    if path.hasSuffix("/login") {
      if let code = refuseLoginCode { return (403, ["error": ["code": code, "message": "refused"]]) }
      let ext = body["external_id"] as? String
      if (linked[p] ?? nil) != ext { tags[p] = [:] }  // like the server: a different person starts with no tags
      linked[p] = ext
      return (200, ["ok": true])
    }
    if path.hasSuffix("/logout") {
      if logoutDown { return (503, nil) }
      linked[p] = .some(nil)
      tags[p] = [:]
      return (200, ["ok": true])
    }
    return (404, ["error": ["code": "not_found", "message": "?"]])
  }
}

final class FakeNabdProtocol: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    var data = request.httpBody
    if data == nil, let s = request.httpBodyStream {
      s.open()
      var d = Data()
      var buf = [UInt8](repeating: 0, count: 4096)
      while s.hasBytesAvailable {
        let n = s.read(&buf, maxLength: buf.count)
        if n <= 0 { break }
        d.append(buf, count: n)
      }
      s.close()
      data = d
    }
    let (status, obj) = FakeNabd.current.answer(request, data)
    let res = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
    client?.urlProtocol(self, didReceive: res, cacheStoragePolicy: .notAllowed)
    if let o = obj, let d = try? JSONSerialization.data(withJSONObject: o) { client?.urlProtocol(self, didLoad: d) }
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

final class CoreTests: XCTestCase {
  var nabd: FakeNabd!
  var phone: FakePhone!
  var now = Date(timeIntervalSince1970: 1_796_983_200)  // 2026-12-11 10:00 Kuwait
  var loginNeeded = 0
  lazy var session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.protocolClasses = [FakeNabdProtocol.self]
    return URLSession(configuration: c)
  }()

  func make() -> NabdCore {
    NabdCore(native: phone, api: NabdAPI(endpoint: URL(string: "https://nabd.test")!, appId: "app-1", session: session),
             now: { [unowned self] in self.now }, onLoginNeeded: { [unowned self] in self.loginNeeded += 1 })
  }

  override func setUp() {
    nabd = FakeNabd()
    FakeNabd.current = nabd
    phone = FakePhone()
    loginNeeded = 0
  }

  func paths() -> [String] { nabd.calls.map(\.description) }

  func assertThrowsCode(_ code: String, _ f: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
    do {
      try await f()
      XCTFail("expected \(code)", file: file, line: line)
    } catch let e as NabdError {
      XCTAssertEqual(e.code, code, file: file, line: line)
    } catch {
      XCTFail("unexpected \(error)", file: file, line: line)
    }
  }

  func testNoTokenYetTagsWaitForTheFirstRegistration() async throws {
    phone.token = nil
    let c = make()
    await c.start()
    try await c.setTags(["premium": "1"])
    XCTAssertTrue(nabd.calls.isEmpty)
    phone.token = String(repeating: "b", count: 64)
    await c.sync()
    XCTAssertEqual(paths(), ["POST /v1/sdk/devices", "PATCH /v1/sdk/apps/app-1/devices/\(c.deviceId!)"])
    XCTAssertEqual(nabd.tags[c.deviceId!], ["premium": "1"])
    let reg = nabd.calls[0].body
    XCTAssertEqual(reg["app_id"] as? String, "app-1")
    XCTAssertEqual(reg["lang"] as? String, "ar")  // from the phone's locale
    XCTAssertEqual(reg["apns_env"] as? String, "sandbox")
    XCTAssertEqual(reg["sdk_version"] as? Int, nabdSdkVersion)
  }

  func testCredentialKeptAndProvesTheDeviceNothingChangedNoCall() async throws {
    let c = make()
    await c.start()
    XCTAssertEqual(phone.kv["device_id"], c.deviceId)
    let secret = try XCTUnwrap(phone.secret)
    XCTAssertFalse(phone.kv.values.contains { $0.contains(secret) }, "the secret is never in the plain store")
    nabd.calls = []
    let again = make()
    await again.start()
    XCTAssertTrue(nabd.calls.isEmpty, "same fields within 24 h")
    try await again.setLanguage("en")
    XCTAssertEqual(paths(), ["POST /v1/sdk/devices"])
    XCTAssertEqual(nabd.calls[0].auth, "Device \(c.deviceId!).\(secret)")
    XCTAssertEqual(nabd.calls[0].body["lang"] as? String, "en")
    now += 25 * 3600
    nabd.calls = []
    await again.sync()
    XCTAssertEqual(paths(), ["POST /v1/sdk/devices"], "once a day even when nothing changed")
  }

  func testLoginOncePerDayRefusedTokenReportedAndDropped() async throws {
    let c = make()
    await c.start()
    nabd.calls = []
    try await c.login("333", "tok")
    try await c.login("333", "tok2")
    XCTAssertEqual(paths(), ["POST /v1/sdk/apps/app-1/devices/\(c.deviceId!)/login"])
    XCTAssertEqual(nabd.calls[0].body as NSDictionary, ["external_id": "333", "identity_token": "tok"])
    nabd.refuseLoginCode = "identity_expired"
    await assertThrowsCode("identity_expired") { try await c.login("444", "old") }
    nabd.calls = []
    await c.sync(force: true)
    XCTAssertTrue(nabd.calls.filter { $0.path.hasSuffix("/login") }.isEmpty, "not retried")
    XCTAssertEqual(c.externalId, "333")
  }

  func testSyncBeforeStartProvesTheDeviceAndKeepsTheLogin() async throws {
    let c = make()
    await c.start()
    try await c.login("333", "tok")
    nabd.calls = []
    loginNeeded = 0
    now += 25 * 3600
    let again = make()
    async let early: Void = again.sync(force: true)
    await again.start()
    await early
    let secret = phone.secret!
    XCTAssertTrue(nabd.calls.filter { $0.path == "/v1/sdk/devices" }.allSatisfy { $0.auth == "Device \(c.deviceId!).\(secret)" })
    XCTAssertEqual(again.deviceId, c.deviceId)
    XCTAssertEqual(nabd.linked[c.deviceId!], "333", "Nabd keeps the login")
    XCTAssertEqual(again.externalId, "333")
    XCTAssertEqual(loginNeeded, 0)
  }

  func testLinkedExternalIdReadsTheSavedLinkNilAfterLogout() async throws {
    let c = make()
    await c.start()
    try await c.login("333", "tok")
    let again = make()
    let before = await again.linkedExternalId()
    XCTAssertEqual(before, "333", "loaded from the phone without start()")
    await again.logout()
    let after = await again.linkedExternalId()
    XCTAssertNil(after)
  }

  func testReachable() async throws {
    let c = make()
    await c.start()
    var r = await c.reachable("333")
    XCTAssertFalse(r, "not linked")
    try await c.login("333", "tok")
    r = await c.reachable("333"); XCTAssertTrue(r)
    r = await c.reachable("444"); XCTAssertFalse(r, "another user")
    phone.permission = "denied"
    r = await c.reachable("333"); XCTAssertFalse(r, "notifications off")
    phone.permission = "granted"
    phone.token = String(repeating: "b", count: 64)  // a new token Nabd has not accepted yet
    r = await c.reachable("333"); XCTAssertFalse(r)
    await c.sync(force: true)
    r = await c.reachable("333"); XCTAssertTrue(r)
    await c.logout()
    r = await c.reachable("333"); XCTAssertFalse(r)
    r = await c.reachable(nil); XCTAssertTrue(r, "a guest phone is reached by «everyone» messages")
  }

  func testNabdForgotTheDevice401RegistersAgainRestoresTagsAsksForLogin() async throws {
    let c = make()
    await c.start()
    try await c.setTags(["premium": "1", "city": "kw"])
    try await c.login("333", "tok")
    let old = c.deviceId!
    nabd.validSecrets = [:]  // e.g. the user was deleted on the server
    try await c.setTags(["city": nil])
    XCTAssertNotEqual(c.deviceId, old)
    XCTAssertEqual(nabd.tags[c.deviceId!], ["premium": "1"])
    XCTAssertNil(c.externalId, "the identity token is short-lived: the app logs in again")
  }

  func testStaleCredentialAtRegistrationGetsANewOne() async throws {
    let c = make()
    await c.start()
    try await c.setTags(["premium": "1"])
    try await c.login("333", "tok")
    nabd.validSecrets = [:]
    try await c.setLanguage("en")  // registers with a proof Nabd no longer accepts → 201 new secret
    XCTAssertEqual(nabd.tags[c.deviceId!], ["premium": "1"])
    XCTAssertNil(c.externalId)
  }

  func testNabdUnreachableChangesWaitForTheNextSync() async throws {
    let c = make()
    await c.start()
    nabd.down = true
    var synced = await c.tagsSynced()
    XCTAssertTrue(synced)
    try await c.setTags(["premium": "1"])  // no throw: it is kept
    synced = await c.tagsSynced()
    XCTAssertFalse(synced, "Nabd has not accepted the tag yet")
    try await c.setPushEnabled(false)
    XCTAssertNotNil(phone.kv["pending"])
    nabd.down = false
    nabd.calls = []
    let later = make()  // even after the app restarts
    await later.start()
    let patch = nabd.calls.filter { $0.method == "PATCH" }
    XCTAssertEqual(patch.count, 1)
    XCTAssertEqual(patch[0].body as NSDictionary, ["tags": ["premium": "1"], "push_enabled": false])
    XCTAssertNil(phone.kv["pending"])
    synced = await later.tagsSynced()
    XCTAssertTrue(synced)
  }

  func testLiveActivityTokensNewestWinsKeptWhileDown() async throws {
    let c = make()
    await c.start()
    nabd.down = true
    phone.la += [
      ["kind": "start", "activity_type": "DefaultLiveActivityAttributes", "token": String(repeating: "ab", count: 32)],
      ["kind": "activity", "activity_id": "order-1", "activity_type": "DefaultLiveActivityAttributes", "token": String(repeating: "cd", count: 32)],
    ]
    await c.sync(force: true)
    XCTAssertTrue(nabd.liveItems.isEmpty)
    XCTAssertNotNil(phone.kv["la_pending"], "kept for the next sync, also after a restart")
    phone.la.append(["kind": "activity", "activity_id": "order-1", "activity_type": "DefaultLiveActivityAttributes", "token": NSNull()])
    nabd.down = false
    let later = make()
    await later.start()
    await later.sync(force: true)
    XCTAssertEqual(nabd.liveItems.count, 2)
    XCTAssertTrue(nabd.liveItems.first { $0["kind"] as? String == "activity" }?["token"] is NSNull)
    XCTAssertEqual(nabd.liveItems.first { $0["kind"] as? String == "start" }?["token"] as? String, String(repeating: "ab", count: 32))
    XCTAssertNil(phone.kv["la_pending"])
  }

  func testStopLiveActivities() async throws {
    let c = make()
    await c.start()
    phone.la.append(["kind": "start", "activity_type": "T", "token": String(repeating: "ab", count: 32)])
    nabd.down = true
    await c.sync(force: true)  // taken from iOS, waiting in the queue
    XCTAssertNotNil(phone.kv["la_pending"])
    var ok = await c.stopLiveActivities()
    XCTAssertFalse(ok, "Nabd is down: the clear waits")
    XCTAssertNil(phone.kv["la_pending"], "the unsent token is dropped")
    XCTAssertEqual(phone.kv["la_clear"], "1")
    phone.la.append(["kind": "activity", "activity_id": "x", "token": String(repeating: "cd", count: 32)])  // stopped: never taken
    nabd.down = false
    let later = make()  // after a restart too
    await later.start()
    XCTAssertEqual(nabd.liveClears, 1)
    XCTAssertTrue(nabd.liveItems.isEmpty)
    XCTAssertNil(phone.kv["la_clear"])
    await later.resumeLiveActivities()
    phone.la.append(["kind": "start", "activity_type": "T", "token": String(repeating: "ef", count: 32)])
    await later.sync(force: true)
    XCTAssertEqual(nabd.liveItems.count, 1)
    XCTAssertEqual(nabd.liveItems.first?["token"] as? String, String(repeating: "ef", count: 32))
    ok = await later.clearLiveActivities()
    XCTAssertTrue(ok)
    XCTAssertEqual(nabd.liveClears, 2)
  }

  func testLogoutUnlinksAndClearsTagsHereAndOnNabd() async throws {
    let c = make()
    await c.start()
    try await c.setTags(["premium": "1"])
    try await c.login("333", "tok")
    await c.logout()
    XCTAssertEqual(nabd.calls.last?.path, "/v1/sdk/apps/app-1/devices/\(c.deviceId!)/logout")
    XCTAssertEqual(nabd.tags[c.deviceId!], [:])
    XCTAssertNil(c.externalId)
    XCTAssertNil(phone.kv["tags"])
  }

  func testJobsRunOneAtATimeInOrder() async throws {
    let c = make()
    async let a: Void = c.start()
    async let b: Void = c.setTags(["a": "1"])
    async let d: Void = c.setTags(["b": "2"])
    async let e: Void = c.login("1", "t")
    _ = await a
    _ = try await (b, d, e)
    XCTAssertEqual(nabd.tags[c.deviceId!], ["a": "1", "b": "2"])
    XCTAssertEqual(nabd.calls.first?.description, "POST /v1/sdk/devices")
    XCTAssertEqual(nabd.calls.filter { $0.path.hasSuffix("/login") }.count, 1)
  }

  func testTagsSetBeforeTheFirstLoginSurviveIt() async throws {
    let c = make()
    await c.start()
    try await c.setTags(["city": "kw"])
    try await c.login("333", "tok")
    XCTAssertEqual(nabd.tags[c.deviceId!], ["city": "kw"])
  }

  func testAnotherPersonDoesNotInheritThePreviousTags() async throws {
    let c = make()
    await c.start()
    try await c.login("A", "tok")
    try await c.setTags(["vip": "1"])
    now += 60
    try await c.login("B", "tok")
    XCTAssertEqual(nabd.tags[c.deviceId!], [:])
    nabd.validSecrets = [:]  // a later re-key must not send A's tags for B either
    await c.sync(force: true)
    XCTAssertEqual(nabd.tags[c.deviceId!], [:])
  }

  func testLogoutThatCouldNotReachNabdIsKeptAndSentLater() async throws {
    let c = make()
    await c.start()
    try await c.login("333", "tok")
    nabd.logoutDown = true
    await c.logout()
    XCTAssertEqual(phone.kv["pending_logout"], "1")
    XCTAssertEqual(nabd.linked[c.deviceId!], "333", "not reached yet")
    nabd.logoutDown = false
    let later = make()
    await later.start()
    XCTAssertEqual(nabd.linked[c.deviceId!], .some(nil))
    XCTAssertNil(phone.kv["pending_logout"])
  }

  func testTemporaryRefusalsKeepChangesTags100PerCall() async throws {
    let c = make()
    await c.start()
    nabd.failStatus = 409
    try await c.setPushEnabled(false)  // app paused on Nabd: kept, not thrown away
    XCTAssertTrue(phone.kv["pending"]?.contains("push_enabled") ?? false)
    nabd.failStatus = nil
    var many: [String: String?] = [:]
    for i in 0..<150 { many["k\(i)"] = "v" }
    try await c.setTags(many)
    XCTAssertEqual(nabd.tags[c.deviceId!]?.count, 150)
    XCTAssertTrue(nabd.patches.allSatisfy { ($0["tags"] as? [String: Any] ?? [:]).count <= 100 })
    XCTAssertTrue(nabd.patches.contains { $0["push_enabled"] as? Bool == false })
    XCTAssertNil(phone.kv["pending"])
  }

  func testATagNabdWouldRefuseIsRefusedAtOnce() async throws {
    let c = make()
    await c.start()
    await assertThrowsCode("invalid_argument") { try await c.setTags(["bad key!": "1"]) }
    await assertThrowsCode("invalid_argument") { try await c.setTags(["k": String(repeating: "x", count: 257)]) }
    try await c.setTags(["ok": "1"])
    XCTAssertEqual(nabd.tags[c.deviceId!], ["ok": "1"])
  }

  func testLoginBeforeAPushTokenSaysSo() async throws {
    phone.token = nil
    let c = make()
    await c.start()
    await assertThrowsCode("not_registered") { try await c.login("333", "tok") }
  }

  func testAReKeyTellsTheAppToLogInAgain() async throws {
    let c = make()
    await c.start()
    try await c.login("333", "tok")
    loginNeeded = 0
    nabd.validSecrets = [:]
    await c.sync(force: true)
    XCTAssertEqual(loginNeeded, 1)
    XCTAssertNil(c.externalId)
  }

  func testNetworkErrorIsKeptNotThrown() async throws {
    let c = make()
    await c.start()
    nabd.down = true
    try await c.setPushEnabled(true)
    XCTAssertNotNil(phone.kv["pending"])
  }
}
