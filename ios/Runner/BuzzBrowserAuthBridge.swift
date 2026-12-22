import AuthenticationServices
import Flutter
import UIKit

/// Keeps the authentication callback scoped to the system browser session.
final class BuzzBrowserAuthBridge: NSObject, ASWebAuthenticationPresentationContextProviding {
  private let channel: FlutterMethodChannel
  private var session: ASWebAuthenticationSession?
  private var pending: FlutterResult?
  private var attemptID: UUID?

  private let isActive: () -> Bool
  private let startSession: (ASWebAuthenticationSession) -> Bool
  private var activationObserver: NSObjectProtocol?
  private var activationTimeout: DispatchWorkItem?

  init(
    messenger: FlutterBinaryMessenger,
    dartDefines: String = BuzzBrowserAuthBridge.bundledDartDefines,
    isActive: @escaping () -> Bool = { UIApplication.shared.applicationState == .active },
    startSession: @escaping (ASWebAuthenticationSession) -> Bool = { $0.start() }
  ) {
    let internalHost = Self.internalLoginHost(dartDefines: dartDefines)
    self.isActive = isActive
    self.startSession = startSession
    channel = FlutterMethodChannel(name: "buzz/browser_auth", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return }
      if call.method == "cancel" {
        self.session?.cancel()
        self.finish(nil, code: "cancelled")
        result(nil)
        return
      }
      guard call.method == "start" else { result(FlutterMethodNotImplemented); return }
      // Dart owns the callback scheme (BUZZ_AUTH_CALLBACK_SCHEME) and sends it
      // with every start; ASWebAuthenticationSession needs no URL-type entry.
      guard self.session == nil,
        let args = call.arguments as? [String: String],
        let raw = args["url"], let url = URL(string: raw),
        let callbackScheme = args["callbackScheme"], !callbackScheme.isEmpty,
        Self.allowsLogin(url, internalHost: internalHost)
      else { result(FlutterError(code: "unavailable", message: nil, details: nil)); return }
      self.pending = result
      let attemptID = UUID()
      self.attemptID = attemptID
      let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { [weak self] callback, error in
        DispatchQueue.main.async {
          guard self?.attemptID == attemptID else { return }
          let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
          self?.finish(callback?.absoluteString, code: cancelled ? "cancelled" : "unavailable")
        }
      }
      session.presentationContextProvider = self
      session.prefersEphemeralWebBrowserSession = false
      #if DEBUG
      session.prefersEphemeralWebBrowserSession = args["ephemeral"] == "true"
      #endif
      self.session = session
      self.startWhenActive(attemptID)

    }
  }

  /// The `--dart-define`s this app was built with, as Flutter encodes them:
  /// comma-separated base64 `NAME=value`. They come from the signed
  /// Info.plist, so a channel caller cannot choose them.
  static let bundledDartDefines =
    Bundle.main.object(forInfoDictionaryKey: "BuzzDartDefines") as? String ?? ""

  /// The host of an internal build's `BUZZ_BUILDERLAB_URL`, or nil for other
  /// builds. Empty, which matches no URL, if that build names no usable host.
  static func internalLoginHost(dartDefines: String) -> String? {
    let defines = dartDefines.split(separator: ",").compactMap { encoded in
      Data(base64Encoded: String(encoded)).map { String(decoding: $0, as: UTF8.self) }
    }
    // A repeated define's last value wins, as in Dart.
    func value(_ name: String) -> String? {
      defines.last { $0.hasPrefix("\(name)=") }.map { String($0.dropFirst(name.count + 1)) }
    }
    guard value("BUZZ_DISTRIBUTION") == "internal" else { return nil }
    return value("BUZZ_BUILDERLAB_URL").flatMap { URL(string: $0)?.host?.lowercased() } ?? ""
  }

  /// An internal build opens only its own Builderlab's CLI login. Other builds
  /// open Builderlab login pages only: the public account's `/auth/native`, and
  /// a tenant's CLI login on its own host for organization sign-in.
  static func allowsLogin(_ url: URL, internalHost: String? = nil) -> Bool {
    guard url.scheme == "https", let host = url.host?.lowercased(),
      url.user == nil, url.password == nil, url.port == nil, url.fragment == nil
    else { return false }
    if let internalHost {
      return !host.isEmpty && host == internalHost && url.path == "/api/goose/v1/auth/login"
    }
    let publicHosts = ["app.builderlab.xyz", "app.builderlabstaging.xyz"]
    if publicHosts.contains(host) { return url.path == "/auth/native" }
    let tenant = ["builderlab.xyz", "builderlabstaging.xyz"].contains { domain in
      let label = host.dropLast(domain.count + 1)
      return host.hasSuffix(".\(domain)") && !label.isEmpty && !label.contains(".")
    }
    return tenant && url.path == "/api/goose/v1/auth/login"
  }

  // Safari delivers a deep link before UIKit finishes activating our app.
  // ASWebAuthenticationSession.start() rejects presentation during that handoff.
  private func startWhenActive(_ id: UUID) {
    guard attemptID == id, let session else { return }
    if isActive() {
      clearActivationWait()
      if !startSession(session) { finish(nil, code: "unavailable") }
      return
    }
    activationObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      guard let self, self.attemptID == id, self.isActive() else { return }
      self.startWhenActive(id)
    }
    let timeout = DispatchWorkItem { [weak self] in
      guard let self, self.attemptID == id else { return }
      self.finish(nil, code: "unavailable")
    }
    activationTimeout = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: timeout)
  }

  private func clearActivationWait() {
    if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
    activationObserver = nil
    activationTimeout?.cancel()
    activationTimeout = nil
  }

  deinit { clearActivationWait() }

  private func finish(_ callback: String?, code: String) {
    clearActivationWait()
    let result = pending
    attemptID = nil
    pending = nil
    session = nil
    if let callback { result?(callback) }
    else { result?(FlutterError(code: code, message: nil, details: nil)) }
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }.first(where: { $0.isKeyWindow }) ?? ASPresentationAnchor()
  }
}
