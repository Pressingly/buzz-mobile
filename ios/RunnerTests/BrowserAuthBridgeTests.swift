import Flutter
import UIKit
import XCTest
@testable import Buzz

final class BrowserAuthBridgeTests: XCTestCase {
  @MainActor
  func testInviteHandoffWaitsForActivationAndCancelledAttemptCannotReopen() {
    let messenger = BrowserAuthTestMessenger()
    var active = false
    var starts = 0
    let bridge = BuzzBrowserAuthBridge(messenger: messenger, dartDefines: "", isActive: { active },
      startSession: { _ in starts += 1; return true })
    defer { withExtendedLifetime(bridge) {} }
    let arguments = [
      "url": "https://app.builderlabstaging.xyz/auth/native",
      "callbackScheme": "com.example.app",
    ]
    var results: [String] = []
    messenger.invoke("start", arguments: arguments) {
      results.append(($0 as? FlutterError)?.code ?? "success")
    }
    XCTAssertEqual(starts, 0, "An incoming invite must not present auth while inactive")
    XCTAssertTrue(results.isEmpty)
    messenger.invoke("cancel", arguments: [:]) { _ in }
    XCTAssertEqual(results, ["cancelled"])
    active = true
    NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
    XCTAssertEqual(starts, 0, "Cancelled handoffs must not reopen sign-in")

    active = false
    messenger.invoke("start", arguments: arguments) {
      results.append(($0 as? FlutterError)?.code ?? "success")
    }
    XCTAssertEqual(starts, 0)
    active = true
    NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
    XCTAssertEqual(starts, 1, "Activation must present the original request without a retry")
    NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
    XCTAssertEqual(starts, 1)
    XCTAssertEqual(results, ["cancelled"])
    messenger.invoke("cancel", arguments: [:]) { _ in }
    XCTAssertEqual(results, ["cancelled", "cancelled"])
    messenger.invoke("start", arguments: arguments) { _ in }
    XCTAssertEqual(starts, 2, "Ordinary active-app login should start immediately")
    messenger.invoke("cancel", arguments: [:]) { _ in }
  }

  @MainActor
  func testStartWithoutCallbackSchemeIsUnavailable() {
    let messenger = BrowserAuthTestMessenger()
    var starts = 0
    let bridge = BuzzBrowserAuthBridge(messenger: messenger, dartDefines: "", isActive: { true },
      startSession: { _ in starts += 1; return true })
    defer { withExtendedLifetime(bridge) {} }
    var results: [String] = []
    for arguments in [
      ["url": "https://app.builderlabstaging.xyz/auth/native"],
      ["url": "https://app.builderlabstaging.xyz/auth/native", "callbackScheme": ""],
    ] {
      messenger.invoke("start", arguments: arguments) {
        results.append(($0 as? FlutterError)?.code ?? "success")
      }
    }
    XCTAssertEqual(results, ["unavailable", "unavailable"])
    XCTAssertEqual(starts, 0, "Sign-in must not open without a callback scheme")
  }

  func testAllowsOnlyBuilderlabLoginPages() {
    for allowed in [
      "https://app.builderlab.xyz/auth/native?state=s",
      "https://app.builderlabstaging.xyz/auth/native",
      "https://example-org.builderlab.xyz/api/goose/v1/auth/login?type=cli",
      "https://example-org.builderlabstaging.xyz/api/goose/v1/auth/login",
    ] {
      XCTAssertTrue(BuzzBrowserAuthBridge.allowsLogin(URL(string: allowed)!), allowed)
    }
    for refused in [
      "http://example-org.builderlab.xyz/api/goose/v1/auth/login",
      "https://builderlab.xyz/auth/native",
      "https://evilbuilderlab.xyz/api/goose/v1/auth/login",
      "https://example-org.builderlab.xyz.example.com/api/goose/v1/auth/login",
      "https://example-org.builderlab.xyz/api/goose/v1/auth/me",
      "https://app.builderlab.xyz/api/goose/v1/auth/login",
      "https://example-org.builderlab.xyz/auth/native",
      "https://a.example-org.builderlab.xyz/api/goose/v1/auth/login",
      "https://app.builderlab.xyz:8443/auth/native",
      "https://user@app.builderlab.xyz/auth/native",
      "https://app.builderlab.xyz/auth/native#fragment",
    ] {
      XCTAssertFalse(BuzzBrowserAuthBridge.allowsLogin(URL(string: refused)!), refused)
    }
  }

  /// Drives `start` through the channel, so the build's configuration, and
  /// nothing the caller sends, decides which login page opens.
  @MainActor
  func testSignInHostFollowsBuildConfiguration() {
    let ownHost = "https://id.example.org/api/goose/v1/auth/login"
    let publicLogin = "https://app.builderlab.xyz/auth/native"
    let tenantLogin = "https://example-org.builderlab.xyz/api/goose/v1/auth/login"
    let internalBuild = [
      "FLUTTER_VERSION=1.2.3", "BUZZ_DISTRIBUTION=internal",
      "BUZZ_BUILDERLAB_URL=https://id.example.org",
    ]
    let builds: [(defines: [String], allowed: [String], refused: [String])] = [
      (internalBuild,
        ["\(ownHost)?type=cli&state=s", "https://ID.example.org/api/goose/v1/auth/login"],
        [
          "https://evilid.example.org/api/goose/v1/auth/login",
          "https://id.example.org.example.com/api/goose/v1/auth/login",
          "https://a.id.example.org/api/goose/v1/auth/login",
          "https://example.org/api/goose/v1/auth/login",
          "http://id.example.org/api/goose/v1/auth/login",
          "https://id.example.org:8443/api/goose/v1/auth/login",
          "https://user@id.example.org/api/goose/v1/auth/login",
          "\(ownHost)#fragment",
          "https://id.example.org/auth/native",
          "https://id.example.org/api/goose/v1/auth/me",
          "https://id.example.org/",
          publicLogin, tenantLogin,
        ]),
      (["BUZZ_DISTRIBUTION=internal", "BUZZ_BUILDERLAB_URL=https://example-org.builderlab.xyz"],
        [tenantLogin],
        [ownHost, "https://other-org.builderlab.xyz/api/goose/v1/auth/login"]),
      // A repeated define's last value wins, as in Dart.
      (internalBuild + ["BUZZ_BUILDERLAB_URL=https://login.example.com"],
        ["https://login.example.com/api/goose/v1/auth/login"], [ownHost]),
      (["BUZZ_DISTRIBUTION=internal", "BUZZ_BUILDERLAB_URL="], [], [ownHost, publicLogin]),
      (["BUZZ_DISTRIBUTION=public", "BUZZ_BUILDERLAB_URL=https://id.example.org"],
        [publicLogin, tenantLogin], [ownHost]),
      ([], [publicLogin, tenantLogin], [ownHost]),
    ]
    for build in builds {
      let messenger = BrowserAuthTestMessenger()
      var starts = 0
      let bridge = BuzzBrowserAuthBridge(messenger: messenger,
        dartDefines: build.defines.map { Data($0.utf8).base64EncodedString() }
          .joined(separator: ","),
        isActive: { true }, startSession: { _ in starts += 1; return true })
      defer { withExtendedLifetime(bridge) {} }
      for (urls, opens) in [(build.allowed, 1), (build.refused, 0)] {
        for url in urls {
          starts = 0
          messenger.invoke("start", arguments: [
            "url": url, "callbackScheme": "com.example.app",
            "dartDefines": "BUZZ_BUILDERLAB_URL=\(url)",
          ]) { _ in }
          XCTAssertEqual(starts, opens, "\(url) with \(build.defines)")
          messenger.invoke("cancel", arguments: [:]) { _ in }
        }
      }
    }
  }

  /// Dart sends `ephemeral` for BUZZ_PRIVATE_SIGN_IN builds, release included.
  @MainActor
  func testPrivateSignInSharesNoBrowserSession() {
    let messenger = BrowserAuthTestMessenger()
    var isPrivate: [Bool] = []
    let bridge = BuzzBrowserAuthBridge(messenger: messenger, dartDefines: "",
      isActive: { true },
      startSession: { isPrivate.append($0.prefersEphemeralWebBrowserSession); return true })
    defer { withExtendedLifetime(bridge) {} }
    for extra in [[:], ["ephemeral": "true"]] {
      messenger.invoke("start", arguments: [
        "url": "https://app.builderlab.xyz/auth/native", "callbackScheme": "com.example.app",
      ].merging(extra) { $1 }) { _ in }
      messenger.invoke("cancel", arguments: [:]) { _ in }
    }
    XCTAssertEqual(isPrivate, [false, true])
  }

  /// Flutter always passes its own version defines, so an empty value means
  /// Info.plist no longer carries the build's configuration.
  func testAppCarriesItsDartDefines() {
    XCTAssertFalse(BuzzBrowserAuthBridge.bundledDartDefines.isEmpty)
  }
}

private final class BrowserAuthTestMessenger: NSObject, FlutterBinaryMessenger {
  private var handler: FlutterBinaryMessageHandler?
  func send(onChannel channel: String, message: Data?) {}
  func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply?) {
    callback?(nil)
  }
  func setMessageHandlerOnChannel(_ channel: String,
    binaryMessageHandler handler: FlutterBinaryMessageHandler?) -> FlutterBinaryMessengerConnection {
    self.handler = handler
    return 1
  }
  func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) { handler = nil }
  func invoke(_ method: String, arguments: [String: String], reply: @escaping (Any?) -> Void) {
    let codec = FlutterStandardMethodCodec.sharedInstance()
    handler?(codec.encode(FlutterMethodCall(methodName: method, arguments: arguments))) {
      reply($0.flatMap { codec.decodeEnvelope($0) })
    }
  }
}
