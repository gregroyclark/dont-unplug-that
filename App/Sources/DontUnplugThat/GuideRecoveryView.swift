import Foundation
import SwiftUI

struct GuideRecoveryView: View {
    let guideID: UUID
    let coordinator: AppCoordinator
    @Environment(\.dismiss) var dismiss
    @State var selectedCopy: GuideRecoveryCopy?
    @State var confirmsRestore = false
    @State var shareError: String?

    var body: some View {
        NavigationStack {
            List {
                Text("Your original files will be kept. Recovery copies are checked against their saved photo hashes before restoration.")
                if coordinator.recoveryGuideID == guideID, let message = coordinator.recoveryMessage { Text(message) }
                if coordinator.recoveryGuideID == guideID && coordinator.unreadableGuideIDs.contains(guideID) {
                    Section("Available copies") {
                        if coordinator.recoveryCopies.isEmpty {
                            Text("No verified recovery copy is available for this guide.")
                        }
                        ForEach(coordinator.recoveryCopies) { copy in
                            Button {
                                selectedCopy = copy
                                confirmsRestore = true
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(copy.record.guide.title)
                                    Text(Date(timeIntervalSince1970: Double(copy.record.updatedAt) / 1_000), style: .date)
                                        .font(.caption)
                                }
                            }
                            .disabled(coordinator.isBusy)
                        }
                    }
                    Section("Export remaining files") {
                        Text("The recovery archive includes this guide's photos and saved metadata. Choose a private destination when sharing it. It cannot be imported by the app.")
                        Button("Prepare recovery export") {
                            Task { await coordinator.exportRecovery(id: guideID) }
                        }
                        .disabled(coordinator.isBusy)
                        if let url = coordinator.recoveryExportURL {
                            #if os(Android)
                            Button("Save or share recovery archive") {
                                do { try shareAndroidRecovery(path: url.path) }
                                catch { shareError = "The archive could not be shared. Try another destination." }
                            }
                            #else
                            ShareLink("Save or share recovery archive", item: url)
                            #endif
                        }
                        if let shareError { Text(shareError).foregroundStyle(AppTheme.warning) }
                    }
                }
            }
            .navigationTitle("Recover guide")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task { await coordinator.loadRecovery(id: guideID) }
        .alert("Restore this copy?", isPresented: $confirmsRestore) {
            Button("Cancel", role: .cancel) { selectedCopy = nil }
            Button("Restore copy") {
                if let selectedCopy {
                    Task { await coordinator.restoreGuide(id: guideID, copyID: selectedCopy.id) }
                }
            }
            .disabled(coordinator.isBusy)
        } message: {
            Text("This restores the guide and its sync status from the selected copy. Cloud-owned guides keep their original account. Damaged files remain in recovery storage.")
        }
    }
}

#if SKIP
import android.content.Intent
import androidx.core.content.FileProvider

func shareAndroidRecovery(path: String) throws {
    let context = ProcessInfo.processInfo.androidContext
    let uri = FileProvider.getUriForFile(context, context.packageName + ".fileprovider", java.io.File(path))
    let intent = Intent(Intent.ACTION_SEND)
    intent.setType("application/json")
    intent.putExtra(Intent.EXTRA_STREAM, uri)
    intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    let chooser = Intent.createChooser(intent, "Save recovery archive")
    chooser.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    context.startActivity(chooser)
}
#endif
