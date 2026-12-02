import AuthenticationServices
import Flutter
import UIKit

private extension Data {
  var webEncoding: String {
    base64EncodedString().replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
  }
}

private final class PasskeyPresentation: NSObject, ASAuthorizationControllerPresentationContextProviding {
  let window: UIWindow
  init(window: UIWindow) { self.window = window }
  func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor { window }
}

final class AccountPasskeys: NSObject, ASAuthorizationControllerDelegate {
  enum RequestError: Error { case invalid, unsupported }
  private var pending: (ASAuthorizationController, PasskeyPresentation, FlutterResult)?

  static func relyingParty(_ setting: String?) -> String? {
    guard let host = setting, host.utf8.count <= 253,
          host.range(of: #"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+\z"#,
                     options: .regularExpression) != nil else { return nil }
    return host
  }

  private static func bytes(_ value: Any?) throws -> Data {
    guard let text = value as? String, !text.isEmpty else { throw RequestError.invalid }
    let base = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    let padded = base + String(repeating: "=", count: (4 - base.utf8.count % 4) % 4)
    guard let data = Data(base64Encoded: padded), data.webEncoding == text else { throw RequestError.invalid }
    return data
  }

  @available(iOS 16.0, *)
  private static func descriptors(_ value: Any?) throws -> [ASAuthorizationPlatformPublicKeyCredentialDescriptor] {
    guard let raw = value, !(raw is NSNull) else { return [] }
    guard let items = raw as? [[String: Any]] else { throw RequestError.invalid }
    return try items.map { item in
      guard item["type"] as? String == "public-key" else { throw RequestError.invalid }
      return ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: try bytes(item["id"]))
    }
  }

  @available(iOS 16.0, *)
  static func request(_ method: String, _ options: [String: Any], rp: String) throws -> ASAuthorizationRequest {
    let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: rp)
    let challenge = try bytes(options["challenge"])
    if let extensions = options["extensions"], !(extensions is NSNull), (extensions as? [String: Any])?.isEmpty != true {
      throw RequestError.unsupported
    }
    if method == "get" {
      guard options["rpId"] as? String == rp, options["userVerification"] as? String == "required"
        else { throw RequestError.invalid }
      let request = provider.createCredentialAssertionRequest(challenge: challenge)
      request.userVerificationPreference = .required
      request.allowedCredentials = try descriptors(options["allowCredentials"])
      return request
    }
    guard method == "create", (options["rp"] as? [String: Any])?["id"] as? String == rp,
          let user = options["user"] as? [String: Any], let name = user["name"] as? String, !name.isEmpty,
          let selection = options["authenticatorSelection"] as? [String: Any],
          selection["userVerification"] as? String == "required", selection["residentKey"] as? String == "required",
          let algorithms = options["pubKeyCredParams"] as? [[String: Any]],
          algorithms.contains(where: { $0["type"] as? String == "public-key" && $0["alg"] as? Int == -7 }),
          options["attestation"] as? String == "none",
          selection["authenticatorAttachment"] as? String != "cross-platform" else { throw RequestError.invalid }
    let request = provider.createCredentialRegistrationRequest(challenge: challenge, name: name,
                                                               userID: try bytes(user["id"]))
    request.displayName = user["displayName"] as? String
    request.userVerificationPreference = .required
    request.attestationPreference = .none
    let excluded = try descriptors(options["excludeCredentials"])
    if !excluded.isEmpty {
      guard #available(iOS 17.4, *) else { throw RequestError.unsupported }
      request.excludedCredentials = excluded
    }
    return request
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard ["origin", "create", "get"].contains(call.method) else { result(FlutterMethodNotImplemented); return }
    let rp = Self.relyingParty(Bundle.main.object(forInfoDictionaryKey: "SecureMeshPasskeyRPID") as? String)
    guard #available(iOS 16.0, *), let rp = rp else {
      if call.method == "origin" { result(nil) } else { result(error("UNAVAILABLE")) }
      return
    }
    if call.method == "origin" { result("https://" + rp); return }
    guard pending == nil else { result(error("BUSY")); return }
    guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
      .first(where: { $0.activationState == .foregroundActive })?.windows.first(where: { $0.isKeyWindow })
      else { result(error("UNAVAILABLE")); return }
    do {
      guard let args = call.arguments as? [String: Any], let json = args["requestJson"] as? String,
            json.utf8.count <= 65536,
            let options = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        else { throw RequestError.invalid }
      let controller = ASAuthorizationController(authorizationRequests: [try Self.request(call.method, options, rp: rp)])
      let presentation = PasskeyPresentation(window: window)
      controller.presentationContextProvider = presentation
      controller.delegate = self
      pending = (controller, presentation, result)
      controller.performRequests()
    } catch RequestError.unsupported { result(error("UNAVAILABLE")) }
      catch { result(self.error("FAILED")) }
  }

  private func error(_ suffix: String) -> FlutterError {
    FlutterError(code: "PASSKEY_" + suffix, message: nil, details: nil)
  }

  func authorizationController(controller: ASAuthorizationController, didCompleteWithError failure: Error) {
    guard let (active, _, result) = pending, active === controller else { return }
    pending = nil
    result(error((failure as? ASAuthorizationError)?.code == .canceled ? "CANCELLED" : "FAILED"))
  }

  func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
    guard let (active, _, result) = pending, active === controller else { return }
    pending = nil
    let id: String
    let response: [String: Any]
    if let creation = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialRegistration,
       let attestation = creation.rawAttestationObject {
      id = creation.credentialID.webEncoding
      response = ["attestationObject": attestation.webEncoding, "clientDataJSON": creation.rawClientDataJSON.webEncoding,
                  "transports": ["internal"]]
    } else if let assertion = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialAssertion,
              let signature = assertion.signature as Data?, let authenticatorData = assertion.rawAuthenticatorData as Data?,
              let user = assertion.userID as Data?, !user.isEmpty {
      id = assertion.credentialID.webEncoding
      response = ["signature": signature.webEncoding, "authenticatorData": authenticatorData.webEncoding,
                  "clientDataJSON": assertion.rawClientDataJSON.webEncoding, "userHandle": user.webEncoding]
    } else { result(error("FAILED")); return }
    let credential: [String: Any] = ["id": id, "rawId": id, "type": "public-key", "response": response,
                                     "clientExtensionResults": [:], "authenticatorAttachment": "platform"]
    guard let data = try? JSONSerialization.data(withJSONObject: credential),
          let json = String(data: data, encoding: .utf8) else { result(error("FAILED")); return }
    result(json)
  }
}
