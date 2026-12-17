import SwiftUI

/// Settings → Account: shows who's signed in and sync state, or a button to sign in / create an account.
struct AccountSection: View {
    @ObservedObject var acct = Account.shared
    @LabState private var showSheet = false
    var body: some View {
        Section(header: Text("Account"), footer: Text(acct.signedIn
            ? "Your liked songs, playlists, downloads list, recently played and recent searches stay the same on every phone you sign in to."
            : "Sign in to keep your liked songs, playlists and history on all your devices.")) {
            if acct.signedIn {
                HStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.fill").font(.system(size: 34)).foregroundStyle(Theme.shared.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(acct.email ?? "Signed in").font(.body.weight(.semibold))
                        Text(acct.syncing ? "Syncing…" : acct.syncError ?? (acct.lastSync.map { "Synced " + $0.formatted(date: .omitted, time: .shortened) } ?? "Synced"))
                            .font(.caption).foregroundStyle(acct.syncError == nil ? Color.secondary : Color.red)
                    }
                }
                if !acct.emailVerified {
                    Button("Resend verification email") { Task { try? await acct.resendVerification() } }
                }
                Button("Sync now") { Task { await acct.push() } }
                Button("Sign out", role: .destructive) { acct.signOut() }
            } else {
                Button { showSheet = true } label: { Label("Sign in or create account", systemImage: "person.crop.circle.badge.plus") }
            }
        }
        .sheet(isPresented: $showSheet) { AccountSheet() }
    }
}

struct AccountSheet: View {
    @ObservedObject var acct = Account.shared
    @Environment(\.dismiss) private var dismiss
    @LabState private var creating = false
    @LabState private var email = ""
    @LabState private var password = ""
    @LabState private var busy = false
    @LabState private var message: String?
    @LabState private var isError = false
    var body: some View {
        NavigationStack {
            Form {
                Picker("", selection: $creating) { Text("Sign in").tag(false); Text("Create account").tag(true) }
                    .pickerStyle(.segmented).listRowBackground(Color.clear)
                Section {
                    TextField("Email", text: $email).keyboardType(.emailAddress).textContentType(.emailAddress)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Password", text: $password).textContentType(creating ? .newPassword : .password)
                }
                if let message { Text(message).font(.footnote).foregroundStyle(isError ? .red : .secondary) }
                Section {
                    Button { go() } label: {
                        HStack { Spacer(); if busy { ProgressView() } else { Text(creating ? "Create account" : "Sign in").bold() }; Spacer() }
                    }.disabled(busy || email.isEmpty || password.count < 6)
                    if !creating {
                        Button("Forgot password?") { forgot() }.disabled(busy || email.isEmpty)
                    }
                }
            }
            .navigationTitle(creating ? "Create account" : "Sign in").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
    func go() {
        busy = true; message = nil
        Task {
            do {
                if creating { try await acct.signUp(email.trimmingCharacters(in: .whitespaces), password) }
                else { try await acct.signIn(email.trimmingCharacters(in: .whitespaces), password) }
                dismiss()
            } catch { message = error.localizedDescription; isError = true }
            busy = false
        }
    }
    func forgot() {
        busy = true
        Task {
            do { try await acct.resetPassword(email.trimmingCharacters(in: .whitespaces)); message = "Check your email for a link to reset your password (look in junk too)."; isError = false }
            catch { message = error.localizedDescription; isError = true }
            busy = false
        }
    }
}
