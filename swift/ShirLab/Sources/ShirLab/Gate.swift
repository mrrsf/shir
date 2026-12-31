import AuthenticationServices
import SwiftUI
import WebKit

/// The second step of signing in, the same file in Shir and Shir Admin. After the password, Shir's checker (a Google
/// function, ~/shir-work/gate2fa) says whether this sign-in needs a check: a passkey first, else a text or WhatsApp.
/// The database itself refuses a sign-in that hasn't passed, so this screen isn't what keeps anyone out.
@MainActor final class Gate: ObservableObject {
    static let shared = Gate()
    /// What the app around it provides.
    struct App { var token: () async throws -> String; var device: String; var signOut: () -> Void; var tint: Color; var name: String }
    static var app: App!
    static let domain = "site.shir.invalid"
    private static let checker = "https://check.shir.invalid/shirgate/"
    struct Need: Equatable { var methods: [String] = [], phone: String?, trouble: String? }

    /// Set while this sign-in still has to pass.
    @Published private(set) var need: Need?
    @Published private(set) var passkeys = -1            // on this account; -1 = not known yet
    @Published private(set) var offer = false            // ask once to set up a passkey
    @Published private(set) var busy = false
    @Published var note: String?
    private let d = UserDefaults.standard
    /// A fresh sign-in that hasn't passed yet: nothing is read from or saved to the account until it has.
    var pending: Bool { d.bool(forKey: "gate.pending") }
    private var waiting: [CheckedContinuation<Bool, Never>] = []

    func signingIn() { d.set(true, forKey: "gate.pending"); need = nil; note = nil; passkeys = -1 }
    func signedOut() { d.removeObject(forKey: "gate.pending"); need = nil; offer = false; passkeys = -1; done(false) }
    private func done(_ ok: Bool) { let w = waiting; waiting = []; w.forEach { $0.resume(returning: ok) } }

    /// Waits until this sign-in is let in. false = signed out instead.
    func pass() async -> Bool {
        await ask()
        if !pending { return true }
        return await withCheckedContinuation { waiting.append($0) }
    }
    /// Asks whether anything is needed. Also once per start of the app, so the checker knows this phone.
    func ask() async {
        busy = true; defer { busy = false }
        do {
            let j = try await call("start")
            if j["ok"] as? Bool == true { let n = j["passkeys"] as? Int ?? 0; passkeys = n; letIn(); if n == 0, !d.bool(forKey: "gate.offered") { offer = true } }
            else { d.set(true, forKey: "gate.pending"); need = Need(methods: j["methods"] as? [String] ?? [], phone: j["phone"] as? String) }
        } catch { if pending { need = Need(trouble: (error as? Trouble)?.text ?? "Can't check your sign-in right now. Look at your internet connection.") } }
    }
    private func letIn() { d.set(false, forKey: "gate.pending"); need = nil; note = nil; done(true) }
    func offered() { d.set(true, forKey: "gate.offered"); offer = false }

    // MARK: Ways in

    func usePasskey() async {
        await run {
            let o = try await self.call("passkey/options"), r = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: Self.domain).createCredentialAssertionRequest(challenge: try Self.bytes(o["challenge"]))
            r.allowedCredentials = (o["allowCredentials"] as? [[String: Any]] ?? []).compactMap { try? ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: Self.bytes($0["id"])) }
            r.userVerificationPreference = .required
            guard let c = try await Ask().run(r) as? ASAuthorizationPlatformPublicKeyCredentialAssertion else { throw Trouble(text: "That passkey can't be used here.") }
            let id = Self.text(c.credentialID)
            _ = try await self.call("passkey/check", ["response": ["id": id, "rawId": id, "type": "public-key", "clientExtensionResults": [:],
                "response": ["clientDataJSON": Self.text(c.rawClientDataJSON), "authenticatorData": Self.text(c.rawAuthenticatorData), "signature": Self.text(c.signature)]] as [String: Any]])
            self.passkeys = max(1, self.passkeys); self.letIn()
        }
    }
    @discardableResult func addPasskey() async -> Bool {
        await run {
            let o = try await self.call("passkey/new"), u = o["user"] as? [String: Any] ?? [:]
            let r = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: Self.domain).createCredentialRegistrationRequest(challenge: try Self.bytes(o["challenge"]), name: u["name"] as? String ?? "Shir", userID: try Self.bytes(u["id"]))
            r.userVerificationPreference = .required
            guard let c = try await Ask().run(r) as? ASAuthorizationPlatformPublicKeyCredentialRegistration, let a = c.rawAttestationObject else { throw Trouble(text: "The passkey couldn't be made.") }
            let id = Self.text(c.credentialID)
            _ = try await self.call("passkey/save", ["response": ["id": id, "rawId": id, "type": "public-key", "clientExtensionResults": [:],
                "response": ["clientDataJSON": Self.text(c.rawClientDataJSON), "attestationObject": Self.text(a), "transports": ["internal", "hybrid"]] as [String: Any]] as [String: Any]])
            self.passkeys = max(0, self.passkeys) + 1; self.offered()
        }
    }
    func texted(_ token: String) async { await run { _ = try await self.call("sms", ["token": token]); self.letIn() } }
    /// The WhatsApp message to send, from Shir's server, which sees which number it comes from.
    func whatsAppLink() async -> URL? {
        var q = URLRequest(url: URL(string: "https://music.shir.invalid/verify/start")!, timeoutInterval: 15); q.cachePolicy = .reloadIgnoringLocalCacheData
        guard let t = try? await Self.app.token() else { return nil }; q.setValue("Bearer " + t, forHTTPHeaderField: "Authorization")
        guard let (x, _) = try? await URLSession.shared.data(for: q), let l = ((try? JSONSerialization.jsonObject(with: x)) as? [String: Any])?["link"] as? String, let u = URL(string: l), u.host == "wa.me" else { return nil }
        return u
    }
    /// true = in; nil = the message hasn't come yet.
    func whatsAppArrived() async throws -> Bool { let j = try await call("whatsapp"); if j["ok"] as? Bool == true { letIn(); return true }; return false }

    @discardableResult private func run(_ f: @escaping () async throws -> Void) async -> Bool {
        guard !busy else { return false }
        busy = true; note = nil; defer { busy = false }
        do { try await f(); return true }
        catch let e as ASAuthorizationError where e.code == .canceled { note = nil }
        catch let e as Trouble { note = e.text }
        catch { note = error is ASAuthorizationError ? "Your iPhone couldn't use a passkey. Check that iCloud Keychain is on, or use another way." : "No connection. Try again." }
        return false
    }
    struct Trouble: Error { let text: String }
    private func call(_ what: String, _ more: [String: Any] = [:]) async throws -> [String: Any] {
        var q = URLRequest(url: URL(string: Self.checker + what)!, timeoutInterval: 20); q.httpMethod = "POST"
        q.setValue("Bearer " + (try await Self.app.token()), forHTTPHeaderField: "Authorization"); q.setValue("application/json", forHTTPHeaderField: "Content-Type")
        q.httpBody = try JSONSerialization.data(withJSONObject: more.merging(["device": ["id": Self.app.device, "model": UIDevice.current.model + " · iOS " + UIDevice.current.systemVersion]]) { a, _ in a })
        let (x, r) = try await URLSession.shared.data(for: q), j = (try? JSONSerialization.jsonObject(with: x)) as? [String: Any] ?? [:]
        guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw Trouble(text: j["error"] as? String ?? "Something went wrong. Try again.") }
        return j
    }
    private static func bytes(_ v: Any?) throws -> Data {
        var s = (v as? String ?? "").replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/"); while s.count % 4 != 0 { s += "=" }
        guard let x = Data(base64Encoded: s), !x.isEmpty else { throw Trouble(text: "Something went wrong. Try again.") }; return x
    }
    private static func text(_ x: Data) -> String { x.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }

    /// Shows Apple's passkey sheet and waits for the answer.
    @MainActor private final class Ask: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
        private var c: CheckedContinuation<ASAuthorizationCredential, Error>?, me: Ask?
        func run(_ r: ASAuthorizationRequest) async throws -> ASAuthorizationCredential {
            try await withCheckedThrowingContinuation { x in c = x; me = self; let a = ASAuthorizationController(authorizationRequests: [r]); a.delegate = self; a.presentationContextProvider = self; a.performRequests() }
        }
        func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization a: ASAuthorization) { c?.resume(returning: a.credential); c = nil; me = nil }
        func authorizationController(controller: ASAuthorizationController, didCompleteWithError e: Error) { c?.resume(throwing: e); c = nil; me = nil }
        func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
            let s = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.filter { $0.session.role == .windowApplication }
            return s.flatMap(\.windows).first(where: \.isKeyWindow) ?? s.first.map { UIWindow(windowScene: $0) } ?? UIWindow()
        }
    }
}

/// "Confirm it's you", over everything until the sign-in has passed.
struct GateScreen: View {
    @ObservedObject var gate = Gate.shared
    @LabState private var way = ""
    @LabState private var link: URL?
    @LabState private var asked = false
    private var tint: Color { Gate.app.tint }
    var body: some View {
        let n = gate.need ?? .init(), key = n.methods.contains("passkey")
        VStack(spacing: 16) {
            Spacer(minLength: 10)
            Image(systemName: key ? "person.badge.key.fill" : "lock.shield.fill").font(.system(size: 54)).foregroundStyle(tint)
            Text("Confirm it's you").font(.system(size: 28, weight: .bold))
            if let t = n.trouble { Text(t).multilineTextAlignment(.center).foregroundStyle(.secondary); main("Try again") { Task { await gate.ask() } } }
            else if way == "sms" { Text("Type your number\(n.phone.map { " (\($0))" } ?? ""), and we'll text you a code.").multilineTextAlignment(.center).foregroundStyle(.secondary); GateText { t in Task { await gate.texted(t) } } whatsApp: { whatsApp() }.frame(maxWidth: 460) }
            else if way == "whatsapp" {
                Text("Send us the message we've written for you in WhatsApp, then come back here.").multilineTextAlignment(.center).foregroundStyle(.secondary)
                if let link { main("Open WhatsApp") { UIApplication.shared.open(link) }; HStack(spacing: 8) { ProgressView(); Text("Waiting for your message").font(.footnote).foregroundStyle(.secondary) } } else { ProgressView() }
            } else if n.methods.isEmpty { Text("There's no passkey or phone number on this account to check with.").multilineTextAlignment(.center).foregroundStyle(.secondary) }
            else {
                Text(key ? "Use your passkey to finish signing in." : "This sign-in looks new, so we need to check it's you.").multilineTextAlignment(.center).foregroundStyle(.secondary)
                if key { main("Use passkey") { Task { await gate.usePasskey() } } }
                if n.methods.contains("sms") { if key { Button("Text me a code instead") { way = "sms" }.foregroundStyle(.secondary) } else { main("Text me a code") { way = "sms" } } }
            }
            if gate.busy { ProgressView() }
            if let t = gate.note { Text(t).font(.footnote).multilineTextAlignment(.center).foregroundStyle(.orange) }
            Spacer(minLength: 10)
            if !way.isEmpty { Button("Another way") { way = ""; link = nil; gate.note = nil }.foregroundStyle(.secondary) }
            Button("Use a different account", role: .destructive) { Gate.app.signOut() }.font(.footnote).padding(.bottom, 16)
        }
        .padding(.horizontal, 30).foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(white: 0.07).ignoresSafeArea()).preferredColorScheme(.dark)
        .onAppear { if key, !asked { asked = true; Task { await gate.usePasskey() } } }
        .task(id: link) {
            guard link != nil else { return }
            while !Task.isCancelled { try? await Task.sleep(nanoseconds: 3_000_000_000); if Task.isCancelled { return }
                do { if try await gate.whatsAppArrived() { return } } catch let e as Gate.Trouble { gate.note = e.text; return } catch {} }
        }
    }
    private func whatsApp() { way = "whatsapp"; link = nil; Task { link = await gate.whatsAppLink(); if link == nil { gate.note = "WhatsApp isn't available right now. Use your passkey or a text."; way = "" } } }
    private func main(_ t: String, _ f: @escaping () -> Void) -> some View { Button(action: f) { Text(t).bold().frame(maxWidth: 300).frame(height: 52).background(tint, in: Capsule()).foregroundStyle(.black) }.buttonStyle(.plain).disabled(gate.busy) }
}
/// Asked once: a passkey instead of codes.
struct PasskeyOffer: View {
    @ObservedObject var gate = Gate.shared
    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "person.badge.key.fill").font(.system(size: 54)).foregroundStyle(Gate.app.tint)
            Text("Set up a passkey").font(.system(size: 28, weight: .bold))
            Text("Keeps your account safe with Face ID instead of codes. It's saved in your Passwords, so it works on your other Apple devices too.").multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button { Task { await gate.addPasskey() } } label: { Group { if gate.busy { ProgressView().tint(.black) } else { Text("Set up passkey").bold() } }.frame(maxWidth: 300).frame(height: 52).background(Gate.app.tint, in: Capsule()).foregroundStyle(.black) }.buttonStyle(.plain).disabled(gate.busy)
            if let t = gate.note { Text(t).font(.footnote).multilineTextAlignment(.center).foregroundStyle(.orange) }
            Spacer()
            Button("Not now") { gate.offered() }.foregroundStyle(.secondary).padding(.bottom, 20)
        }
        .padding(.horizontal, 30).foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(white: 0.07).ignoresSafeArea()).preferredColorScheme(.dark)
    }
}
/// The page that texts a code and checks it; Google's signed proof goes to the checker.
private struct GateText: UIViewRepresentable {
    let done: (String) -> Void, whatsApp: () -> Void
    static let host = "texts.shir.invalid"
    func makeCoordinator() -> C { C(done, whatsApp) }
    func makeUIView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration(); c.websiteDataStore = .nonPersistent(); c.userContentController.add(context.coordinator, name: "shir")
        let w = WKWebView(frame: .zero, configuration: c); w.isOpaque = false; w.backgroundColor = .clear; w.scrollView.backgroundColor = .clear
        w.load(URLRequest(url: URL(string: "https://\(Self.host)/app.html?wa=1&gate=1")!, cachePolicy: .reloadIgnoringLocalCacheData)); return w
    }
    func updateUIView(_ w: WKWebView, context: Context) {}
    static func dismantleUIView(_ w: WKWebView, coordinator: C) { w.configuration.userContentController.removeScriptMessageHandler(forName: "shir") }
    final class C: NSObject, WKScriptMessageHandler {
        let done: (String) -> Void, whatsApp: () -> Void
        init(_ d: @escaping (String) -> Void, _ w: @escaping () -> Void) { done = d; whatsApp = w }
        func userContentController(_ u: WKUserContentController, didReceive m: WKScriptMessage) {
            guard m.frameInfo.isMainFrame, m.frameInfo.securityOrigin.host == GateText.host, let b = m.body as? [String: Any] else { return }
            if b["whatsapp"] as? Bool == true { whatsApp() } else if let t = b["token"] as? String { done(t) }
        }
    }
}
