import SwiftUI

/// Spotify's "Connect to a device" sheet: this phone and every other phone signed in to the account.
struct DevicesSheet: View {
    @ObservedObject var c = Connect.shared
    @ObservedObject var p = Player.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                if Jam.shared.ready { Section(footer: Text("Friends choose the music from their own phones.")) {
                    Button { dismiss(); Task { try? await Task.sleep(nanoseconds: 450_000_000); Jam.shared.show() } } label: {
                        Label(Jam.shared.code == nil ? "Start or join a Jam" : "Open the Jam", systemImage: "dot.radiowaves.left.and.right").font(.body.weight(.semibold))
                    }
                } }
                if let t = c.trouble { Section { Label(t, systemImage: "exclamationmark.circle").font(.footnote) } }
                Section {
                    row(icon: "iphone", name: c.myName, detail: p.here ? (p.current?.title ?? "Playing") : "This device", on: p.away == nil && c.moving == nil) {
                        if let r = c.remote { c.playHere(from: r) }
                        dismiss()
                    }
                }
                Section(header: Text("Other devices")) {
                    let online = c.devices.filter(\.online)
                    if online.isEmpty {
                        Text("Open Shir on your Apple Watch or another phone with the same account and it shows up here.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(online) { d in
                        let playing = d.state?.isPlaying == true
                        row(icon: deviceIcon(d), name: d.name,
                            detail: c.moving == d.id ? "Connecting…" : playing ? "Playing " + (d.state?.current?.title ?? "") : "Available", on: c.remote?.id == d.id) {
                            // Already the one: nothing changes, it only goes on if it was paused.
                            if c.remote?.id == d.id { if !p.isPlaying { p.toggle() } }
                            else if p.here { c.transfer(to: d) }
                            else if let r = c.remote { c.move(from: r, to: d) }
                            else if p.current != nil { c.transfer(to: d) } else if d.state != nil { c.send("resume", to: d.id) }
                            if c.moving == nil { dismiss() }        // otherwise when the other one has it
                        }
                    }
                }
            }
            .navigationTitle("Connect to a device").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .onAppear { c.start(); c.trouble = nil }
        .onChange(of: c.moving) { was, now in if was != nil, now == nil, c.trouble == nil { dismiss() } }
    }
    func row(icon: String, name: String, detail: String, on: Bool, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 24)).foregroundStyle(on ? spGreen : .primary).frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.body.weight(.semibold)).foregroundStyle(on ? spGreen : .primary)
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if on { Image(systemName: "speaker.wave.2.fill").foregroundStyle(spGreen) }
            }.contentShape(Rectangle())
        }.buttonStyle(Press())
    }
}

func deviceIcon(_ d: Connect.Device) -> String { let m = d.model.lowercased(); return m.contains("watch") ? "applewatch" : m.contains("ipad") ? "ipad" : m.contains("mac") ? "laptopcomputer" : "iphone" }

/// The button that opens the device sheet (green while another device is playing).
struct DevicesButton: View {
    @ObservedObject var c = Connect.shared
    @LabState private var show = false
    var size: CGFloat = 20, named = false
    var body: some View {
        Button { show = true } label: {
            HStack(spacing: 7) {
                Image(systemName: c.remote.map(deviceIcon) ?? "hifispeaker.and.homepod").font(.system(size: size)).foregroundStyle(c.remote != nil ? spGreen : .white)
                if named, let d = c.remote { Text(d.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(spGreen).lineLimit(1).frame(maxWidth: 150, alignment: .leading).fixedSize(horizontal: true, vertical: false) }
            }
        }
        .buttonStyle(Press())
        .sheet(isPresented: $show) { DevicesSheet() }
    }
}

/// Which of your devices the sound comes out of, when it isn't this one: the green line under the title, the same everywhere.
struct AwayLabel: View {
    let away: Player.Away; var size: CGFloat = 12
    var body: some View {
        HStack(spacing: 4) { Image(systemName: away.icon).font(.system(size: size)); Text(away.name).lineLimit(1) }
            .font(.system(size: size, weight: .semibold)).foregroundStyle(spGreen).accessibilityLabel("Playing on \(away.name)")
    }
}

/// Signing in is required (like Spotify), then the email has to be verified.
struct AccountGate: View {
    @ObservedObject var acct = Account.shared
    @ObservedObject var gate = Gate.shared
    @LabState private var checking = false
    @LabState private var note: String?
    var body: some View {
        if Lab.on { EmptyView() }
        else if !acct.signedIn {
            AccountSheet(required: true).transition(.opacity)
        } else if gate.need != nil {
            GateScreen().transition(.opacity)
        } else if !acct.emailVerified {
            VStack(spacing: 18) {
                Spacer()
                Image(systemName: "envelope.badge").font(.system(size: 54)).foregroundStyle(spGreen)
                Text("Check your email").font(.system(size: 28, weight: .bold))
                Text("We sent a link to \(acct.email ?? "your email"). Tap it, then come back here. (Look in junk too — it comes from Shir.)")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal, 30)
                Button { check() } label: {
                    HStack { if checking { ProgressView() } else { Text("I've verified my email").bold() } }
                        .frame(maxWidth: 280).frame(height: 50).background(spGreen, in: Capsule()).foregroundStyle(.black)
                }.buttonStyle(Press())
                Button("Send the email again") { Task { try? await acct.resendVerification(); note = "Sent. It can take a minute to arrive." } }
                if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
                Button("Use a different account", role: .destructive) { acct.signOut() }.font(.footnote)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(white: 0.07).ignoresSafeArea())
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in check() }
        } else if !isFullName(acct.name ?? "") {
            NameGate().transition(.opacity)
        } else if gate.offer {
            PasskeyOffer().transition(.opacity)
        } else if acct.phone == nil && acct.phoneMissing && !acct.phonePutOff {
            PhoneSheet(gate: true).transition(.opacity)
        }
    }
    func check() {
        checking = true
        Task { await acct.refreshVerified(); checking = false; if !acct.emailVerified { note = "Not verified yet. Tap the link in the email first." } }
    }
}

/// Older accounts made before a last name was required are asked for one.
struct NameGate: View {
    @ObservedObject var acct = Account.shared
    @LabState private var name = ""
    @LabState private var saving = false
    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "person.crop.circle.badge.plus").font(.system(size: 54)).foregroundStyle(spGreen)
            Text("Add your full name").font(.system(size: 28, weight: .bold))
            Text("Shir now needs your first and last name.").multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal, 30)
            TextField("First and last name", text: $name).textContentType(.name).textInputAutocapitalization(.words).autocorrectionDisabled()
                .padding(14).background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 10)).frame(maxWidth: 320)
            Button { save() } label: {
                HStack { if saving { ProgressView() } else { Text("Save").bold() } }
                    .frame(maxWidth: 280).frame(height: 50).background(spGreen, in: Capsule()).foregroundStyle(.black)
            }.buttonStyle(Press()).disabled(!isFullName(name) || saving).opacity(isFullName(name) ? 1 : 0.5)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.07).ignoresSafeArea())
        .onAppear { name = acct.name ?? "" }
    }
    func save() {
        saving = true
        Task { await acct.setName(name.trimmingCharacters(in: .whitespaces)); saving = false }
    }
}
