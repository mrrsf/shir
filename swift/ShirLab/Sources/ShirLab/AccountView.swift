import SwiftUI

// MARK: - Settings → Account

struct AccountSection: View {
    @ObservedObject var acct = Account.shared
    @LabState private var showDetails = false
    var body: some View {
        Section(header: Text("Account")) {
            Button { showDetails = true } label: {
                HStack(spacing: 12) {
                    AccountAvatar(size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(acct.name ?? acct.email ?? "Account").font(.body.weight(.semibold)).foregroundStyle(.primary)
                        Text(acct.email ?? "").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
            }
        }
        .sheet(isPresented: $showDetails) { AccountDetails() }
    }
}

/// The round initial at the top left of Home (like Spotify). Tap it to see your account.
struct AccountAvatar: View {
    @ObservedObject var acct = Account.shared
    @ObservedObject var th = Theme.shared
    var size: CGFloat = 32
    var body: some View {
        Text(acct.initial)
            .font(.system(size: size * 0.47, weight: .bold)).foregroundStyle(.black)
            .frame(width: size, height: size)
            .background(acct.color, in: Circle())
    }
}

// MARK: - Account details (from the avatar or Settings)

struct AccountDetails: View {
    @ObservedObject var acct = Account.shared
    @ObservedObject var gate = Gate.shared
    @Environment(\.dismiss) private var dismiss
    @LabState private var name = ""
    @LabState private var note: String?
    @LabState private var confirmOut = false
    @LabState private var addPhone = false
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 10) {
                        AccountAvatar(size: 96)
                        Text(acct.name ?? "Your account").font(.system(size: 26, weight: .bold))
                        Text(acct.email ?? "").foregroundStyle(.secondary)
                    }.padding(.top, 12)
                    card {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Name").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            HStack {
                                TextField("Your name", text: $name).textContentType(.name).font(.system(size: 17))
                                if name.trimmingCharacters(in: .whitespaces) != (acct.name ?? "") && isFullName(name) {
                                    Button("Save") { Task { await acct.setName(name); note = "Saved" } }.bold().foregroundStyle(Theme.shared.accent)
                                }
                            }
                        }
                    }
                    card {
                        VStack(alignment: .leading, spacing: 12) {
                            info("envelope", "Email", acct.email ?? "")
                            info(acct.emailVerified ? "checkmark.seal.fill" : "exclamationmark.triangle", "Email verified", acct.emailVerified ? "Yes" : "Not yet")
                            Button { addPhone = true } label: {
                                info("phone", "Phone number", acct.phone ?? "Add").contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Button { Task { if await gate.addPasskey() { note = "Passkey saved" } else { note = gate.note } } } label: {
                                info("person.badge.key", "Passkey", gate.busy ? "…" : gate.passkeys > 0 ? "On · add another" : "Set up").contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(gate.busy)
                            info("arrow.triangle.2.circlepath", "Sync", acct.syncing ? "Syncing…" : acct.syncError ?? (acct.lastSync.map { "Up to date · " + $0.formatted(date: .omitted, time: .shortened) } ?? "Up to date"))
                            info("hifispeaker.and.homepod", "Devices", "\(Connect.shared.devices.filter(\.online).count + 1) signed in now")
                        }
                    }
                    Text("Your liked songs, playlists, downloads list, recently played and recent searches are the same on every phone you sign in to.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 20)
                    VStack(spacing: 12) {
                        Button { Task { await acct.push(); note = "Synced" } } label: { pill("Sync now", filled: false) }.buttonStyle(Press())
                        Button { if let e = acct.email { Task { try? await acct.resetPassword(e); note = "We emailed you a link to change your password." } } } label: { pill("Change password", filled: false) }.buttonStyle(Press())
                        Button { confirmOut = true } label: { pill("Log out", filled: true) }.buttonStyle(Press())
                    }
                    if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
                }
                .padding(20)
            }
            .background(Theme.shared.surface.ignoresSafeArea())
            .navigationTitle("Account").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Log out of Shir?", isPresented: $confirmOut, titleVisibility: .visible) {
                Button("Log out", role: .destructive) { acct.signOut(); dismiss() }
            }
        }
        .onAppear { name = acct.name ?? "" }
        .sheet(isPresented: $addPhone) { PhoneSheet() }
        .preferredColorScheme(.dark)
    }
    func card<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        c().frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
    func info(_ icon: String, _ title: String, _ value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).frame(width: 24).foregroundStyle(Theme.shared.accent)
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary).lineLimit(1)
        }.font(.system(size: 15))
    }
    func pill(_ t: String, filled: Bool) -> some View {
        Text(t).font(.system(size: 16, weight: .bold)).frame(maxWidth: .infinity).frame(height: 50)
            .foregroundStyle(filled ? .black : .white)
            .background(filled ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.clear), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(filled ? 0 : 0.5), lineWidth: 1))
    }
}

// MARK: - Welcome / sign up / log in (Spotify-style, step by step)

struct AccountSheet: View {
    var required: Bool
    @ObservedObject var acct = Account.shared
    @ObservedObject var th = Theme.shared
    @Environment(\.dismiss) private var dismiss
    enum Step { case welcome, email, password, name, login, forgot }
    @LabState private var step = Step.welcome
    init(required: Bool = false, step: Step = .welcome) { self.required = required; _step = LabState(wrappedValue: step) }
    @LabState private var email = ""
    @LabState private var password = ""
    @LabState private var name = ""
    @LabState private var lastName = ""
    @FocusState private var lastFocused: Bool
    @LabState private var busy = false
    @LabState private var error: String?
    @LabState private var info: String?
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            Color(white: 0.06).ignoresSafeArea()     // solid: this screen lies over Home
            LinearGradient(colors: [th.accent.opacity(0.35), .clear, .clear], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            GeometryReader { g in
                // On a big screen the form sits in the middle; on a normal iPhone it starts under the top bar.
                let roomy = g.size.width >= 500 && g.size.height >= 420
                // The Duo keeps a clock column on the right: leave the same room on the left, so things are centred on the glass.
                let even = g.size.width >= 560 ? max(0, g.safeAreaInsets.trailing - g.safeAreaInsets.leading) : 0
                ScrollView(showsIndicators: false) {
                    page(roomy: roomy)
                        .padding(.horizontal, 24).padding(.leading, even)
                        .padding(.vertical, roomy ? 24 : 0)
                        .padding(.top, roomy ? 0 : 52)      // clear of the top bar
                        .frame(maxWidth: .infinity).frame(minHeight: g.size.height, alignment: roomy || step == .welcome ? .center : .top)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
                .overlay(alignment: .top) { topBar(roomy: roomy) }
            }
            .foregroundStyle(.white)
            .animation(.spring(response: 0.38, dampingFraction: 0.9), value: step)
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(required)
    }
    @ViewBuilder func page(roomy: Bool) -> some View {
        Group {
            switch step {
            case .welcome: welcome
            case .email: field("What's your email?", "You'll need to confirm it later.", $email, .emailAddress, next: "Next") { step = .password }
            case .password: secure("Create a password", "Use at least 8 characters.", next: "Next", ok: password.count >= 8) { step = .name }
            case .name: nameStep
            case .login: login(roomy: roomy)
            case .forgot: field("Reset your password", "We'll email you a link to set a new one.", $email, .emailAddress, next: "Send link") { forgot() }
            }
        }
        .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
    }
    /// Back (or close) in the corner with room around it. The page name is only needed where there's no big heading.
    func topBar(roomy: Bool) -> some View {
        ZStack {
            if step != .welcome && !roomy { Text(title).font(.system(size: 16, weight: .bold)) }
            HStack {
                if step != .welcome { corner("chevron.left") { back() } }
                else if !required { corner("xmark") { dismiss() } }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 44)
        .padding(.horizontal, roomy ? 24 : 12).padding(.top, roomy ? 24 : 4)
    }
    func corner(_ icon: String, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            Image(systemName: icon).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 44, height: 44).modifier(Glass(shape: Circle()))
        }.buttonStyle(Press())
    }
    var title: String {
        switch step { case .login: return "Log in"; case .forgot: return "Forgot password"; default: return "Create account" }
    }
    func back() {
        error = nil; info = nil
        switch step { case .password: step = .email; case .name: step = .password; case .forgot: step = .login; default: step = .welcome }
    }

    var welcome: some View {
        VStack(spacing: 14) {
            AppLogo(size: 100)
            Text("Kosher music.\nAll in one place.").font(.system(size: 32, weight: .heavy)).multilineTextAlignment(.center).padding(.top, 10)
            Text("Free on Shir.").font(.system(size: 20, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
            Color.clear.frame(height: 44)
            Button { step = .email } label: { big("Sign up free", filled: true) }.buttonStyle(Press())
            Button { step = .login } label: { big("Log in", filled: false) }.buttonStyle(Press())
        }.frame(maxWidth: 420).frame(maxWidth: .infinity)
    }

    func login(roomy: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if roomy {
                VStack(spacing: 16) { AppLogo(size: 72); Text("Log in to Shir").font(.system(size: 28, weight: .heavy)) }
                    .frame(maxWidth: .infinity).padding(.bottom, 10)
            }
            label("Email")
            input(TextField("", text: $email).keyboardType(.emailAddress).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled())
            label("Password")
            PasswordBox(text: $password, type: .password, submit: .go, done: logIn).tint(th.accent)
            messages
            Button(action: logIn) { big(busy ? "…" : "Log in", filled: true) }
                .buttonStyle(Press()).disabled(busy).opacity(email.isEmpty || password.isEmpty ? 0.5 : 1).padding(.top, 8)
            Button("Forgot your password?") { error = nil; step = .forgot }.font(.system(size: 14, weight: .semibold)).frame(maxWidth: .infinity)
        }.padding(.top, 20).frame(maxWidth: 420).frame(maxWidth: .infinity)
    }
    func logIn() {
        guard !busy else { return }
        guard !email.isEmpty, !password.isEmpty else { error = "Type your email and password first."; return }
        go { try await acct.signIn(email.trimmingCharacters(in: .whitespaces), password) }
    }

    func field(_ q: String, _ hint: String, _ v: Binding<String>, _ type: UITextContentType, next: String, _ go: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(q).font(.system(size: 26, weight: .bold)).padding(.top, 20)
            input(TextField("", text: v).textContentType(type)
                .keyboardType(type == .emailAddress ? .emailAddress : .default)
                .textInputAutocapitalization(type == .name ? .words : .never).autocorrectionDisabled()
                .focused($focused).submitLabel(.next).onSubmit { if ok(v.wrappedValue, type) { go() } })
            Text(hint).font(.footnote).foregroundStyle(.white.opacity(0.7))
            messages
            Button { go() } label: { big(busy ? "…" : next, filled: true, small: true) }.buttonStyle(Press())
                .disabled(busy || !ok(v.wrappedValue, type)).opacity(ok(v.wrappedValue, type) ? 1 : 0.5)
                .frame(maxWidth: .infinity).padding(.top, 14)
        }
        .frame(maxWidth: 420).frame(maxWidth: .infinity)
        .onAppear { focused = true }
    }
    func secure(_ q: String, _ hint: String, next: String, ok: Bool, _ go: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(q).font(.system(size: 26, weight: .bold)).padding(.top, 20)
            PasswordBox(text: $password, type: .newPassword, submit: .next, startTyping: true) { if ok { go() } }.tint(th.accent)
            Text(hint).font(.footnote).foregroundStyle(.white.opacity(0.7))
            Button { go() } label: { big(next, filled: true, small: true) }.buttonStyle(Press())
                .disabled(!ok).opacity(ok ? 1 : 0.5).frame(maxWidth: .infinity).padding(.top, 14)
        }
        .frame(maxWidth: 420).frame(maxWidth: .infinity)
    }
    func ok(_ v: String, _ type: UITextContentType) -> Bool {
        let t = v.trimmingCharacters(in: .whitespaces)
        if type == .emailAddress { return t.contains("@") && t.contains(".") }
        if type == .name { return isFullName(t) }
        return !t.isEmpty
    }
    @ViewBuilder var messages: some View {
        if let error { Text(error).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color(red: 1, green: 0.45, blue: 0.45)) }
        if let info { Text(info).font(.system(size: 14)).foregroundStyle(.white.opacity(0.85)) }
    }
    func label(_ t: String) -> some View { Text(t).font(.system(size: 15, weight: .bold)).padding(.top, 4) }
    func input<V: View>(_ v: V) -> some View { InputBox(field: v).tint(th.accent) }
    func big(_ t: String, filled: Bool, small: Bool = false) -> some View {
        Text(t).font(.system(size: 17, weight: .bold))
            .frame(maxWidth: small ? 220 : .infinity).frame(height: 52)
            .foregroundStyle(filled ? .black : .white)
            .background(filled ? AnyShapeStyle(th.accent) : AnyShapeStyle(Color.clear), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(filled ? 0 : 0.6), lineWidth: 1))
    }

    func go(_ op: @escaping () async throws -> Void) {
        busy = true; error = nil; info = nil
        Task {
            do { try await op(); if !required { dismiss() } } catch { self.error = error.localizedDescription }
            busy = false
        }
    }
    func create() {
        go {
            try await acct.signUp(email.trimmingCharacters(in: .whitespaces), password)
            await acct.setName(fullName)
        }
    }
    var fullName: String { (name.trimmingCharacters(in: .whitespaces) + " " + lastName.trimmingCharacters(in: .whitespaces)).trimmingCharacters(in: .whitespaces) }
    var namesOK: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty && !lastName.trimmingCharacters(in: .whitespaces).isEmpty }
    /// First (and middle) names in one box, last name in another.
    var nameStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What's your name?").font(.system(size: 26, weight: .bold)).padding(.top, 20)
            label("First name (and middle names)")
            input(TextField("", text: $name).textContentType(.givenName).textInputAutocapitalization(.words).autocorrectionDisabled()
                .focused($focused).submitLabel(.next).onSubmit { lastFocused = true })
            label("Last name")
            input(TextField("", text: $lastName).textContentType(.familyName).textInputAutocapitalization(.words).autocorrectionDisabled()
                .focused($lastFocused).submitLabel(.done).onSubmit { if namesOK { create() } })
            Text("This appears on your Shir profile.").font(.footnote).foregroundStyle(.white.opacity(0.7))
            messages
            Button { create() } label: { big(busy ? "…" : "Create account", filled: true, small: true) }.buttonStyle(Press())
                .disabled(busy || !namesOK).opacity(namesOK ? 1 : 0.5)
                .frame(maxWidth: .infinity).padding(.top, 14)
        }
        .frame(maxWidth: 420).frame(maxWidth: .infinity)
        .onAppear { focused = true }
    }
    func forgot() {
        busy = true; error = nil
        Task {
            do { try await acct.resetPassword(email.trimmingCharacters(in: .whitespaces)); info = "Check your email for a link (look in junk too). Then log in with your new password." }
            catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}

/// Shir's own icon, as on the Home Screen.
struct AppLogo: View {
    let size: CGFloat
    private static let image = Backend.resourceBundle.url(forResource: "logo", withExtension: "png").flatMap { UIImage(contentsOfFile: $0.path) }
    var body: some View {
        if let i = Self.image {
            Image(uiImage: i).resizable().interpolation(.high).frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
                .shadow(color: .black.opacity(0.35), radius: size * 0.14, y: size * 0.05)
                .accessibilityLabel("Shir")
        }
    }
}

/// A text box you can tap anywhere, not just on the line of text.
private struct InputBox<Field: View>: View {
    let field: Field
    @FocusState private var typing: Bool
    var body: some View {
        field.focused($typing).font(.system(size: 17)).padding(.horizontal, 14).frame(height: 52)
            .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { typing = true }
    }
}

/// A password with an eye at the end: tap it to read what you've typed, tap again for the dots.
private struct PasswordBox: View {
    @Binding var text: String
    let type: UITextContentType, submit: SubmitLabel
    var startTyping = false
    let done: () -> Void
    @LabState private var shown = false
    @FocusState private var at: Bool?          // in the field that shows it (true) or the one with dots (false)
    var body: some View {
        HStack(spacing: 0) {
            Group {
                if shown { TextField("", text: $text).textInputAutocapitalization(.never).autocorrectionDisabled().focused($at, equals: true) }
                else { SecureField("", text: $text).focused($at, equals: false) }
            }
            .textContentType(type).submitLabel(submit).onSubmit(done)
            .font(.system(size: 17)).padding(.leading, 14).frame(maxWidth: .infinity, minHeight: 52)
            Button {
                let typing = at != nil
                shown.toggle()
                if typing { let s = shown; DispatchQueue.main.async { at = s } }       // the keyboard stays
            } label: {
                Image(systemName: shown ? "eye.slash" : "eye").font(.system(size: 17, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                    .frame(width: 50, height: 52).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(shown ? "Hide password" : "Show password")
        }
        .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { at = shown }
        .onAppear { if startTyping { at = false } }
    }
}

/// A first and a last name: at least two words.
func isFullName(_ s: String) -> Bool {
    s.split(whereSeparator: { $0 == " " }).filter { !$0.isEmpty }.count >= 2
}
