import SwiftUI
import WebKit

/// Adding a phone number: the page texts a code and checks it (a separate project with a small daily limit),
/// then hands the verified number to the app, which keeps it with the account.
struct PhoneSheet: View {
    var gate = false
    @ObservedObject var acct = Account.shared
    @Environment(\.dismiss) private var dismiss
    @LabState private var saving = false
    @LabState private var failed: String?
    @LabState private var whatsApp = false
    @LabState private var link: URL?
    @LabState private var note: String?
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "phone.badge.checkmark").font(.system(size: 46)).foregroundStyle(spGreen).padding(.top, 34)
            Text("Add your number").font(.system(size: 28, weight: .bold))
            Text(whatsApp ? "Send us the message we've written for you in WhatsApp, then come back here." : "We'll text you a code to check it's yours.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal, 30)
            if let number = failed {
                Text("Your number is verified, but it couldn't be saved. Check your internet.")
                    .multilineTextAlignment(.center).padding(.horizontal, 30).padding(.top, 20)
                Button("Try again") { save(number) }.bold().foregroundStyle(spGreen).disabled(saving)
                Spacer()
            } else if whatsApp && !saving {
                waiting
                Spacer()
            } else if saving {
                ProgressView().padding(.top, 40); Spacer()
            } else {
                PhonePage(done: { save($0) }, useWhatsApp: { whatsApp = true; Task { await startWhatsApp() } }).frame(maxWidth: 460)
            }
            Button("Not now") { acct.phoneLater(); if !gate { dismiss() } }.foregroundStyle(.secondary).padding(.bottom, 14)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 18 / 255, green: 18 / 255, blue: 18 / 255).ignoresSafeArea())
        .preferredColorScheme(.dark)
        // While WhatsApp is open Shir may sleep; this carries on as soon as it's back.
        .task(id: link) {
            guard link != nil else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                if Task.isCancelled { return }
                guard let r = try? await acct.whatsAppCheck() else { continue }
                if let n = r.phone { save(n); return }
                if r.expired { link = nil; note = "That code has expired. Get a new one."; return }
            }
        }
    }
    @ViewBuilder private var waiting: some View {
        VStack(spacing: 16) {
            if let link {
                Button { UIApplication.shared.open(link) } label: {
                    Text("Open WhatsApp").bold().frame(maxWidth: 300).frame(height: 52).background(spGreen, in: Capsule()).foregroundStyle(.black)
                }.buttonStyle(Press())
                HStack(spacing: 8) { ProgressView(); Text("Waiting for your message").font(.footnote).foregroundStyle(.secondary) }
            } else if let note {
                Text(note).multilineTextAlignment(.center).padding(.horizontal, 30)
                Button("Try again") { Task { await startWhatsApp() } }.bold().foregroundStyle(spGreen)
            } else { ProgressView() }
        }.padding(.top, 24)
    }
    private func startWhatsApp() async {
        note = nil; link = nil
        do { link = try await acct.whatsAppStart() }
        catch { note = "WhatsApp isn't available right now. A text works again tomorrow, and you can carry on without a number until then." }
    }
    private func save(_ number: String) {
        guard !saving else { return }
        saving = true
        Task {
            do { try await acct.savePhone(number); failed = nil; if !gate { dismiss() } } catch { failed = number }
            saving = false
        }
    }
}

private struct PhonePage: UIViewRepresentable {
    let done: (String) -> Void
    let useWhatsApp: () -> Void
    static let host = "texts.shir.invalid"
    func makeCoordinator() -> Coordinator { Coordinator(done, useWhatsApp) }
    func makeUIView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.userContentController.add(context.coordinator, name: "shir")
        let w = WKWebView(frame: .zero, configuration: c)
        w.isOpaque = false; w.backgroundColor = .clear; w.scrollView.backgroundColor = .clear
        w.load(URLRequest(url: URL(string: "https://\(Self.host)/app.html?wa=1")!, cachePolicy: .reloadIgnoringLocalCacheData))
        return w
    }
    func updateUIView(_ w: WKWebView, context: Context) {}
    static func dismantleUIView(_ w: WKWebView, coordinator: Coordinator) {
        w.configuration.userContentController.removeScriptMessageHandler(forName: "shir")
    }
    final class Coordinator: NSObject, WKScriptMessageHandler {
        let done: (String) -> Void, useWhatsApp: () -> Void
        init(_ d: @escaping (String) -> Void, _ w: @escaping () -> Void) { done = d; useWhatsApp = w }
        func userContentController(_ u: WKUserContentController, didReceive m: WKScriptMessage) {
            guard m.frameInfo.isMainFrame, m.frameInfo.securityOrigin.host == PhonePage.host, let b = m.body as? [String: Any] else { return }
            if b["whatsapp"] as? Bool == true { useWhatsApp(); return }
            guard let p = b["phone"] as? String, p.hasPrefix("+") else { return }
            done(p)
        }
    }
}
