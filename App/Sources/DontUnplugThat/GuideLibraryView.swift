import Foundation
import SwiftUI

struct GuideLibraryView: View {
    @Environment(\.dismiss) var dismiss

    let records: [LocalGuideRecord]
    let repository: LocalGuideRepository
    let isSyncing: Bool
    let unreadableIDs: [UUID]
    let message: String?
    let retry: () -> Void
    let open: (LocalGuideRecord) -> Bool
    let delete: (LocalGuideRecord) -> Void
    let resolve: (LocalGuideRecord, ConflictResolution) -> Void
    let coordinator: AppCoordinator
    @State var pendingDeletion: LocalGuideRecord?
    @State var confirmsDeletion = false
    @State var recoveryID: UUID?
    @State var showsRecovery = false

    var body: some View {
        NavigationStack {
            List {
                if let message {
                    Text(message).foregroundStyle(AppTheme.warning)
                    Button("Try loading again", action: retry)
                }
                if !unreadableIDs.isEmpty {
                    Section("Guides that need attention") {
                        Text("These saved guides could not be read. You can restore a verified recovery copy or export the remaining files.")
                            .foregroundStyle(AppTheme.warning)
                        ForEach(unreadableIDs, id: \.self) { id in
                            Button("Recover guide \(id.uuidString)") {
                                recoveryID = id
                                showsRecovery = true
                            }
                            .font(.caption)
                            .disabled(isSyncing)
                        }
                        Button("Try loading again", action: retry)
                    }
                }
                if records.isEmpty && unreadableIDs.isEmpty && message == nil {
                    VStack(spacing: AppTheme.standardSpacing) {
                        AppSymbol(systemName: "books.vertical")
                            .font(.largeTitle)
                            .foregroundStyle(AppTheme.accent)
                        Text("No saved guides")
                            .font(.headline)
                            .foregroundStyle(AppTheme.ink)
                        Text("Analyze a setup and it will appear here.")
                            .foregroundStyle(AppTheme.secondaryInk)
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, AppTheme.sectionSpacing)
                }
                ForEach(records) { record in
                    VStack(alignment: .leading, spacing: AppTheme.compactSpacing) {
                        Button {
                            if open(record) { dismiss() }
                        } label: {
                            HStack(spacing: AppTheme.standardSpacing) {
                                SelectedPhotoView(url: repository.photoURLs(for: record).first)
                                    .frame(width: 72.0, height: 54.0)
                                    .clipped()
                                    .clipShape(.rect(cornerRadius: 10.0))
                                VStack(alignment: .leading, spacing: 3.0) {
                                    Text(record.guide.title)
                                        .font(.headline)
                                        .foregroundStyle(AppTheme.ink)
                                    Text(statusText(record.syncState.status))
                                        .font(.caption)
                                        .foregroundStyle(record.syncState.status == .conflicted ? AppTheme.warning : .secondary)
                                }
                                Spacer()
                                AppSymbol(systemName: "chevron.right")
                                    .foregroundStyle(AppTheme.secondaryInk)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(isSyncing || record.syncState.status == .deletePending)

                        if let error = record.syncError {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(AppTheme.warning)
                        }
                        if let conflict = record.syncState.conflict {
                            GuideConflictView(conflict: conflict, isDisabled: isSyncing) { choice in
                                resolve(record, choice)
                            }
                        } else if record.syncState.status == .localOnly ||
                                    record.syncState.status == .pendingUpload ||
                                    record.syncState.status == .synced ||
                                    record.syncState.status == .dirty {
                            Button(role: .destructive) {
                                pendingDeletion = record
                                confirmsDeletion = true
                            } label: {
                                AppLabel(record.deletionTitle, systemImage: "trash")
                            }
                            .font(.caption)
                            .disabled(isSyncing)
                        } else if record.syncState.status == .deletePending {
                            Text("Deletion will finish when you are connected and signed into the original account.")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondaryInk)
                        }
                    }
                    .padding(.vertical, 4.0)
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppTheme.pageBackground)
            .navigationTitle("Saved Guides")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(AppTheme.accent)
        .font(.system(.body, design: .rounded))
        .sheet(isPresented: $showsRecovery) {
            if let recoveryID { GuideRecoveryView(guideID: recoveryID, coordinator: coordinator) }
        }
        .alert(pendingDeletion?.deletionTitle ?? "Delete guide", isPresented: $confirmsDeletion) {
            Button("Cancel", role: .cancel) { pendingDeletion = nil }
            Button(pendingDeletion?.deletionTitle ?? "Delete guide", role: .destructive) {
                if let record = pendingDeletion { delete(record) }
                pendingDeletion = nil
            }
            .disabled(isSyncing)
        } message: {
            Text(pendingDeletion?.deletionMessage ?? "")
        }
    }

    private func statusText(_ status: LocalSyncStatus) -> String {
        switch status {
        case .localOnly: "On this device"
        case .pendingUpload: "Waiting to sync"
        case .synced: "Synced"
        case .dirty: "Waiting to sync changes"
        case .deletePending: "Waiting to delete"
        case .conflicted: "Needs your choice"
        }
    }
}
