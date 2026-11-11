import DontUnplugThatShared
import Foundation
import SkipAuthenticationServices
import SwiftUI

struct SyncSettingsView: View {
    @Environment(\.dismiss) var dismiss
    #if !os(Android)
    let browserAuthenticator = BrowserAuthenticator()
    #endif

    let coordinator: AppCoordinator
    var session: AccountSession { coordinator.authentication }
    var baseURL: URL? { coordinator.baseURL }
    var isWorking: Bool { coordinator.isBusy }

    @State var confirmsDeletion = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Privacy") {
                    Text("Analysis always stays on this device. Sync uploads private, resized JPEG copies with photo metadata removed. Sync is optional and is not end-to-end encrypted.")
                }

                if let account = session.account {
                    Section("Account") {
                        LabeledContent("Signed in", value: account.email)
                        LabeledContent("Provider", value: account.provider.rawValue.capitalized)
                        Button("Sync now") { Task { await coordinator.runSync() } }
                            .disabled(isWorking)
                        Button("Sign out") { Task { await coordinator.signOut() } }
                            .disabled(isWorking)
                    }
                    Section("Delete account") {
                        if confirmsDeletion {
                            Text("This permanently deletes synced guides and photos. Guides saved on this device stay here.")
                                .foregroundStyle(AppTheme.warning)
                            Button("Permanently delete account", role: .destructive) {
                                Task { await coordinator.deleteAccount() }
                            }
                            .disabled(isWorking)
                        } else {
                            Button("Delete account", role: .destructive) {
                                confirmsDeletion = true
                            }
                            .disabled(isWorking)
                        }
                    }
                } else if session.state == .restoring {
                    Section("Account") { ProgressView("Restoring your account…") }
                } else if session.state == .temporarilyUnavailable {
                    Section("Account temporarily unavailable") {
                        Text("Your account could not be restored. Retry to resume sync, or sign out on this device.")
                        Button("Retry connection") { Task { await coordinator.restoreAccount() } }
                            .disabled(isWorking)
                        Button("Sign out on this device") { Task { await coordinator.signOut() } }
                            .disabled(isWorking)
                    }
                } else {
                    Section("Turn on Sync") {
                        Text("Use the same provider on your other devices. Provider linking is not available yet.")
                        Button { Task { await coordinator.signIn(.apple, authenticate: authenticate) } } label: {
                            AppLabel("Continue with Apple", systemImage: "apple.logo")
                        }
                        .disabled(isWorking || baseURL == nil)
                        Button { Task { await coordinator.signIn(.google, authenticate: authenticate) } } label: {
                            AppLabel("Continue with Google", systemImage: "person.crop.circle.badge.checkmark")
                        }
                        .disabled(isWorking || baseURL == nil)
                        if baseURL == nil {
                            Text("Sync is not configured in this build.")
                                .font(.caption)
                                .foregroundStyle(AppTheme.warning)
                        }
                    }
                }

                if isWorking {
                    ProgressView()
                }
                if let message = coordinator.syncMessage {
                    Text(message)
                        .foregroundStyle(AppTheme.warning)
                }
                if let sessionMessage = session.message {
                    Text(sessionMessage).foregroundStyle(AppTheme.warning)
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppTheme.pageBackground)
            .navigationTitle("Sync")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(AppTheme.accent)
        .font(.system(.body, design: .rounded))
    }

    private func authenticate(_ url: URL) async throws -> URL {
        #if os(Android)
        return try await WebAuthenticationSession().authenticate(
            using: url,
            callbackURLScheme: SyncConfiguration.callbackScheme,
            preferredBrowserSession: .ephemeral
        )
        #else
        return try await browserAuthenticator.authenticate(url)
        #endif
    }

}
