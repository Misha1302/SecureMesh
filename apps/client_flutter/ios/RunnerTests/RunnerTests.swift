import AuthenticationServices
import Flutter
import Foundation
import LocalAuthentication
import UIKit
import XCTest
@testable import Runner

final class RunnerTests: XCTestCase {
  func testPasskeyDomainAndAssertionConstraints() throws {
    for invalid in [nil, "", "$(UNSET)", "https://rp.example", "rp.example:9443", "*.rp.example", "rp.example/path"] {
      XCTAssertNil(AccountPasskeys.relyingParty(invalid))
    }
    let rp = "rp.example"
    XCTAssertEqual(AccountPasskeys.relyingParty(rp), rp)
    guard #available(iOS 16.0, *) else { throw XCTSkip("Platform passkeys require iOS 16") }
    var options: [String: Any] = ["rpId": rp, "challenge": "AQI", "userVerification": "required",
      "allowCredentials": [["type": "public-key", "id": "Aw"]]]
    let assertion = try XCTUnwrap(try AccountPasskeys.request("get", options, rp: rp)
      as? ASAuthorizationPlatformPublicKeyCredentialAssertionRequest)
    XCTAssertEqual(assertion.challenge, Data([1, 2]))
    XCTAssertEqual(assertion.allowedCredentials.map(\.credentialID), [Data([3])])
    XCTAssertEqual(assertion.userVerificationPreference, .required)
    XCTAssertThrowsError(try AccountPasskeys.request("get", options, rp: "other.example"))
    options["userVerification"] = "preferred"
    XCTAssertThrowsError(try AccountPasskeys.request("get", options, rp: rp))
    options["userVerification"] = "required"
    options["challenge"] = "AQI="
    XCTAssertThrowsError(try AccountPasskeys.request("get", options, rp: rp))
  }

  func testPasskeyRegistrationPreservesExcludedCredentials() throws {
    guard #available(iOS 17.4, *) else { throw XCTSkip("Excluded credentials require iOS 17.4") }
    let options: [String: Any] = ["rp": ["id": "rp.example"], "challenge": "AQI",
      "user": ["id": "BA", "name": "fixture", "displayName": "Test account"],
      "pubKeyCredParams": [["type": "public-key", "alg": -7]], "attestation": "none",
      "authenticatorSelection": ["residentKey": "required", "userVerification": "required"],
      "excludeCredentials": [["id": "Aw", "type": "public-key"]]]
    let request = try XCTUnwrap(try AccountPasskeys.request("create", options, rp: "rp.example")
      as? ASAuthorizationPlatformPublicKeyCredentialRegistrationRequest)
    XCTAssertEqual(request.excludedCredentials?.map(\.credentialID), [Data([3])])
    XCTAssertEqual(request.userID, Data([4]))
    XCTAssertEqual(request.userVerificationPreference, .required)
  }

  private func withExistingProfile(_ verify: (URL, [URL]) throws -> Void) throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let files = ["profile.db", "profile.db-wal", "profile.db-shm", "profile.db-journal"].map {
      root.appendingPathComponent($0)
    }
    for file in files { try Data([1]).write(to: file) }
    for _ in 0..<2 {
      _ = try AppDelegate.protectProfileDirectory(root)
      try verify(root, files)
    }
  }

  func testExistingProfileAndSidecarsSurviveBackupExclusion() throws {
    try withExistingProfile { root, files in
      XCTAssertEqual(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
      for file in files { XCTAssertEqual(try Data(contentsOf: file), Data([1])) }
    }
  }

  func testCompleteProtectionOfProfileAndSidecars() throws {
    #if targetEnvironment(simulator)
    // Probe an independently protected file before using this runner as a class oracle.
    let probe = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: probe) }
    try Data([0]).write(to: probe, options: .completeFileProtection)
    let attributes = try FileManager.default.attributesOfItem(atPath: probe.path)
    try XCTSkipIf(attributes[.protectionKey] == nil, "Simulator does not report a file protection class")
    #endif
    try withExistingProfile { root, files in
      for file in [root] + files {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        let value = (attributes[.protectionKey] as? FileProtectionType)?.rawValue
          ?? (attributes[.protectionKey] as? String)
        XCTAssertEqual(value, FileProtectionType.complete.rawValue)
      }
    }
  }

  @MainActor func testBackgroundSnapshotHidesPrivateViewAndRestoresIt() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let delegate = SceneDelegate()
    let window = UIWindow(windowScene: scene)
    delegate.window = window
    let content = UIView(frame: window.bounds)
    window.addSubview(content)
    let center = NotificationCenter.default
    center.post(name: UIScene.willDeactivateNotification, object: scene)
    let cover = try XCTUnwrap(window.subviews.last)
    XCTAssertFalse(cover === content)
    XCTAssertTrue(cover.isOpaque)
    XCTAssertEqual(cover.frame, window.bounds)
    center.post(name: UIScene.didEnterBackgroundNotification, object: scene)
    XCTAssertTrue(window.subviews.last === cover)
    center.post(name: UIScene.didActivateNotification, object: scene)
    XCTAssertTrue(window.subviews.last === content)
    XCTAssertNil(cover.superview)
  }

  func testPrivatePathAndIndependentEnvelopes() throws {
    let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let a = root.appendingPathComponent("a.Db"), b = root.appendingPathComponent("b.db")
    try Data().write(to: a)
    try Data().write(to: b)
    let first = try BiometricProfileLocation(path: a.path)
    let second = try BiometricProfileLocation(path: b.path)
    XCTAssertNotEqual(first.account, second.account)
    XCTAssertThrowsError(try BiometricProfileLocation(path: "/etc/passwd"))
    XCTAssertThrowsError(try BiometricProfileLocation(path: root.appendingPathComponent("missing.db").path))
    try FileManager.default.createDirectory(at: first.envelope.deletingLastPathComponent(), withIntermediateDirectories: true)
    defer {
      try? FileManager.default.removeItem(at: first.envelope)
      try? FileManager.default.removeItem(at: second.envelope)
    }
    try Data(repeating: 1, count: 64).write(to: first.envelope)
    try Data(repeating: 2, count: 64).write(to: second.envelope)
    let context = LAContext()
    context.interactionNotAllowed = true
    defer { context.invalidate() }
    XCTAssertFalse(first.hasWrappingKey(context: context))
    XCTAssertThrowsError(try first.unlock(context: context))
    try first.forget(context: context)
    XCTAssertFalse(first.enrolled)
    XCTAssertTrue(second.enrolled)
    XCTAssertThrowsError(try second.unlock(context: context))
    XCTAssertTrue(FileManager.default.fileExists(atPath: a.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: b.path))
  }

  @MainActor func testFreshSimulatorLeavesManualUnlockAvailable() throws {
    // This CI device is freshly created, without a passcode or enrolled biometrics.
    XCTAssertFalse(LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil))
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".db")
    try Data().write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let bridge = ProfileBiometrics()
    let args: [String: Any] = ["path": file.path, "deviceId": UUID().uuidString.lowercased(),
                               "passphrase": "disposable fixture", "russian": false]
    var answered = false
    bridge.handle(FlutterMethodCall(methodName: "enable", arguments: args)) { reply in
      answered = true
      XCTAssertEqual((reply as? FlutterError)?.code, "unavailable")
    }
    XCTAssertTrue(answered)
    let location = try BiometricProfileLocation(path: file.path)
    XCTAssertFalse(location.enrolled)
    try FileManager.default.createDirectory(at: location.envelope.deletingLastPathComponent(),
                                           withIntermediateDirectories: true)
    try Data(repeating: 0, count: 64).write(to: location.envelope)
    defer { try? FileManager.default.removeItem(at: location.envelope) }
    var status: String?
    bridge.handle(FlutterMethodCall(methodName: "status", arguments: args)) { reply in
      status = reply as? String
    }
    XCTAssertEqual(status, "recovery")
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
  }
}
