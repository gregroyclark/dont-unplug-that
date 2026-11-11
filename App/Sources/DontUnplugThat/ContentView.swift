import DontUnplugThatShared
import Foundation
import SwiftUI

struct ContentView: View {
    @Environment(\.scenePhase) var scenePhase

    @State var session = GuideSession()
    @State var authentication = AccountSession()
    @State var isEditingPhotos = false
    @State var showsComponentDetails = false
    @State var pendingNavigation: GuideNavigation?
    @State var confirmsDiscard = false
    @State var analysisAvailability = AnalysisAvailability.checking
    @State var modelCheckError: String?
    @State var isCheckingModel = false
    @State var isWorking = false
    @State var errorMessage: String?
    @State var savedGuides: [LocalGuideRecord] = []
    @State var unreadableGuideIDs: [UUID] = []
    @State var libraryMessage: String?
    @State var showsLibrary = false
    @State var showsSyncSettings = false
    @State var isSyncing = false
    @State var syncMessage: String?

    let repository = LocalGuideRepository.live()

    enum GuideNavigation {
        case newSetup
        case editPhotos
        case open(LocalGuideRecord)
    }

    var account: Account? { authentication.account }
    var isSaving: Bool { session.saveState == .saving }
    var navigationDisabled: Bool { isWorking || isSaving }

    var photoBinding: Binding<[URL]> {
        Binding(get: { session.photoURLs }, set: {
            session.replacePhotos($0)
            errorMessage = nil
        })
    }

    var photoIndexBinding: Binding<Int> {
        Binding(get: { session.activePhotoIndex }, set: { session.selectPhoto($0) })
    }

    var componentBinding: Binding<Int> {
        Binding(get: { session.selectedDisplayNumber }, set: {
            session.selectComponent($0)
            showsComponentDetails = session.selectedComponent != nil
        })
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: AppTheme.sectionSpacing) {
                            appNavigation
                                .id("guide-top")

                            if let guide = session.guide, !isEditingPhotos {
                                guideReader(guide)
                            } else {
                                captureFlow
                            }

                            savedGuidesSection
                            syncCard
                        }
                        .padding(AppTheme.pagePadding)
                        .frame(width: min(geometry.size.width, 640.0))
                        .frame(maxWidth: .infinity)
                    }
                    .onChange(of: session.guide?.id) { _, _ in
                        scroll.scrollTo("guide-top", anchor: .top)
                    }
                    .onChange(of: isEditingPhotos) { _, _ in
                        scroll.scrollTo("guide-top", anchor: .top)
                    }
                    .onChange(of: session.photoURLs.isEmpty) { _, isEmpty in
                        if isEmpty { scroll.scrollTo("guide-top", anchor: .top) }
                    }
                }
            }
            .background(AppTheme.pageBackground)
            #if !os(macOS)
            .toolbar(.hidden, for: .navigationBar)
            #endif
        }
        .tint(AppTheme.accent)
        .task {
            await refreshAvailability()
            reloadLibrary()
            await restoreAccount()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task {
                    await refreshAvailability()
                    await restoreAccount()
                }
            }
        }
        .task(id: analysisAvailability) {
            while analysisAvailability == .downloading {
                do { try await Task.sleep(nanoseconds: 5_000_000_000) }
                catch { return }
                guard !Task.isCancelled else { return }
                if scenePhase == .active { await refreshAvailability() }
            }
        }
        .sheet(isPresented: $showsLibrary) {
            GuideLibraryView(
                records: savedGuides,
                repository: repository,
                isSyncing: isSyncing,
                unreadableIDs: unreadableGuideIDs,
                message: libraryMessage ?? syncMessage,
                retry: reloadLibrary,
                open: openGuide,
                delete: deleteGuide,
                resolve: resolveConflict
            )
        }
        .sheet(isPresented: $showsSyncSettings) {
            SyncSettingsView(
                session: authentication,
                isSyncing: $isSyncing,
                baseURL: SyncConfiguration.apiBaseURL,
                repository: repository,
                didChange: reloadLibrary,
                syncNow: syncWhileLocked,
                retryRestore: restoreAccount
            )
        }
        .sheet(isPresented: $showsComponentDetails) {
            NavigationStack {
                ScrollView {
                    if let component = session.selectedComponent {
                        ComponentExplanationView(component: component)
                            .padding(AppTheme.pagePadding)
                    }
                }
                .navigationTitle("Item details")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showsComponentDetails = false }
                    }
                }
            }
            .tint(AppTheme.accent)
        }
        .alert("Discard unsaved guide?", isPresented: $confirmsDiscard) {
            Button("Keep guide", role: .cancel) { pendingNavigation = nil }
            Button("Discard and continue", role: .destructive) {
                if let action = pendingNavigation { navigate(action) }
                pendingNavigation = nil
            }
        } message: {
            Text("This analysis has not been saved. Stay here to retry saving, or discard it to continue.")
        }
    }

    var activePhotoURL: URL? {
        guard session.photoURLs.indices.contains(session.activePhotoIndex) else {
            return nil
        }
        return session.photoURLs[session.activePhotoIndex]
    }

    @ViewBuilder var captureFlow: some View {
        AppHeaderView(itemCount: nil)
        if !session.photoURLs.isEmpty {
            HStack {
                Button("New setup") { requestNavigation(.newSetup) }
                Spacer()
                if session.guide != nil {
                    Button("Back to guide") { isEditingPhotos = false }
                }
            }
            .frame(minHeight: 44.0)
            .disabled(navigationDisabled)
        }
        if session.photoURLs.isEmpty && analysisAvailability != .available {
            analysisControls
        }
        PhotoCaptureView(
            photoURLs: photoBinding,
            activePhotoIndex: photoIndexBinding,
            canCapture: analysisAvailability == .available
        )
        .disabled(navigationDisabled)
        if !session.photoURLs.isEmpty {
            photoCanvas
            analysisControls
        }
    }

    @ViewBuilder func guideReader(_ guide: Guide) -> some View {
        Text(guide.title)
            .font(.system(.title2, design: .rounded, weight: .bold))
            .foregroundStyle(AppTheme.ink)
            .accessibilityAddTraits(.isHeader)
        HStack {
            Button("Edit photos") { requestNavigation(.editPhotos) }
            Spacer()
            Button("New setup") { requestNavigation(.newSetup) }
        }
        .font(.subheadline)
        .frame(minHeight: 44.0)
        .disabled(navigationDisabled)
        photoCanvas
        if session.photoURLs.count > 1 {
            PhotoCaptureView(
                photoURLs: photoBinding,
                activePhotoIndex: photoIndexBinding,
                allowsEditing: false
            )
        }
        saveStatus
        if let component = session.selectedComponent {
            ComponentExplanationView(component: component)
        } else {
            Text("No items were identified in this photo. Choose another angle to inspect its items.")
                .foregroundStyle(AppTheme.secondaryInk)
        }
        ComponentStripView(
            components: guide.components,
            selectedDisplayNumber: componentBinding
        )
        guideSummary(guide)
    }

    var photoCanvas: some View {
        VStack(spacing: AppTheme.compactSpacing) {
            SetupCanvasView(
                photoURL: activePhotoURL,
                components: session.activePhotoComponents,
                selectedDisplayNumber: componentBinding
            )
            Text("Photo \(session.activePhotoIndex + 1) of \(session.photoURLs.count)")
                .font(.caption)
                .foregroundStyle(AppTheme.secondaryInk)
            if !session.activePhotoComponents.isEmpty {
                Text("Tap a number for item details")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryInk)
            }
        }
    }

    @ViewBuilder var saveStatus: some View {
        switch session.saveState {
        case .saving:
            ProgressView("Saving guide on this device…")
        case .failed(let message):
            VStack(alignment: .leading, spacing: AppTheme.compactSpacing) {
                Text("Your analysis is ready, but this guide has not been saved.")
                    .font(.headline)
                Text(message).font(.footnote)
                Button("Retry saving") { Task { await saveCurrentGuide() } }
                    .frame(minHeight: 44.0)
            }
            .foregroundStyle(AppTheme.warning)
        case .saved:
            Text("Saved on this device")
                .font(.footnote)
                .foregroundStyle(AppTheme.secondaryInk)
        case .notSaved:
            EmptyView()
        }
    }

    var appNavigation: some View {
        HStack(spacing: AppTheme.compactSpacing) {
            HStack(spacing: AppTheme.compactSpacing) {
                Image("DaylightBrand", bundle: .module)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 32.0, height: 32.0)
                    .accessibilityHidden(true)
                Text("Don’t Unplug That")
            }
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(AppTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4.0)
            Button("Saved guides") { showsLibrary = true }
                .font(.system(.caption, design: .rounded, weight: .medium))
                .frame(minHeight: 44.0)
                .disabled(navigationDisabled)
        }
    }

    var savedGuidesSection: some View {
        VStack(alignment: .leading, spacing: AppTheme.standardSpacing) {
            Divider().overlay(AppTheme.separator)
            Text("Your saved guides")
                .font(.system(.headline, design: .rounded))
                .foregroundStyle(AppTheme.ink)
                .padding(.top, 8.0)

            if let libraryMessage {
                Text(libraryMessage).foregroundStyle(AppTheme.warning)
            }
            if !unreadableGuideIDs.isEmpty {
                Button("Some saved guides could not be read. View details") { showsLibrary = true }
                    .foregroundStyle(AppTheme.warning)
            }
            if let record = savedGuides.first(where: { $0.syncState.status != .deletePending }) {
                Button { openGuide(record) } label: {
                    HStack(spacing: AppTheme.standardSpacing) {
                        SelectedPhotoView(url: repository.photoURLs(for: record).first)
                            .frame(width: 88.0, height: 66.0)
                            .clipped()
                            .clipShape(.rect(cornerRadius: 8.0))
                        Text(record.guide.title)
                            .font(.system(.subheadline, design: .rounded, weight: .medium))
                            .foregroundStyle(AppTheme.ink)
                            .multilineTextAlignment(.leading)
                        Spacer()
                        AppSymbol(systemName: "chevron.right")
                            .foregroundStyle(AppTheme.secondaryInk)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open saved guide: \(record.guide.title)")
                .disabled(navigationDisabled)
            } else if !savedGuides.isEmpty {
                Button("View pending deletions") { showsLibrary = true }
            } else if unreadableGuideIDs.isEmpty && libraryMessage == nil {
                Text("Your first guide starts with a photo. It will be saved here automatically.")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.secondaryInk)
            }
        }
    }

    var syncCard: some View {
        VStack(alignment: .leading, spacing: AppTheme.compactSpacing) {
            Button { showsSyncSettings = true } label: {
                HStack(spacing: AppTheme.compactSpacing) {
                    AppSymbol(systemName: account == nil ? "lock" : "icloud")
                    Text(account == nil ? "Privacy & optional sync" : "Privacy & sync")
                    Spacer()
                    if isSyncing { ProgressView() }
                    AppSymbol(systemName: "chevron.right")
                }
                .font(.footnote)
                .frame(minHeight: 44.0)
            }
            .buttonStyle(.plain)
            .foregroundStyle(AppTheme.secondaryInk)
            if let syncMessage {
                Text(syncMessage)
                    .font(.footnote)
                    .foregroundStyle(AppTheme.warning)
            }
            if let message = authentication.message {
                Text(message).font(.footnote).foregroundStyle(AppTheme.warning)
            }
            if authentication.state == .temporarilyUnavailable {
                Button("Retry connection") { Task { await restoreAccount() } }
                    .disabled(isSyncing)
            }
        }
    }

    @ViewBuilder var analysisControls: some View {
        VStack(alignment: .leading, spacing: AppTheme.standardSpacing) {
            if analysisAvailability != .available {
                AppLabel(analysisAvailability.title, systemImage: analysisAvailability.systemImage)
                    .font(.headline)
                    .foregroundStyle(analysisAvailability == .unavailable ? AppTheme.warning : AppTheme.accent)

                Text(analysisAvailability.message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                if let modelCheckError {
                    Text(modelCheckError)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Model service details: \(modelCheckError)")
                }

                Button(isCheckingModel ? "Checking model…" : "Check again") {
                    Task { await refreshAvailability() }
                }
                .disabled(isWorking || isCheckingModel)
            }

            if let errorMessage {
                AppLabel(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.warning)
                    .accessibilityLabel("Analysis error. \(errorMessage)")
            }

            if analysisAvailability == .downloadable || !session.photoURLs.isEmpty {
                Button(action: performPrimaryAction) {
                    HStack {
                        if isWorking {
                            ProgressView()
                                .tint(.white)
                        }
                        AppLabel(primaryActionTitle, systemImage: "sparkles")
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity, minHeight: 50.0)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isWorking || isCheckingModel || !canPerformPrimaryAction)
            }
        }
        .padding(AppTheme.cardPadding)
        .background(AppTheme.accentSoft)
        .clipShape(.rect(cornerRadius: AppTheme.cardRadius))
    }

    @ViewBuilder func guideSummary(_ guide: Guide) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.compactSpacing) {
            Text("Setup overview")
                .font(.title2)
                .bold()
                .foregroundStyle(AppTheme.ink)
            Text(guide.summary)
                .font(.body)
                .foregroundStyle(.secondary)
        }
        .padding(AppTheme.cardPadding)
        .background(AppTheme.accentSoft)
        .clipShape(.rect(cornerRadius: AppTheme.cardRadius))
    }

    var primaryActionTitle: String {
        if isWorking {
            return analysisAvailability == .downloadable ? "Preparing model" : "Analyzing photos"
        }
        return analysisAvailability == .downloadable ? "Download on-device model" : "Analyze on this device"
    }

    var canPerformPrimaryAction: Bool {
        analysisAvailability == .downloadable
            || (analysisAvailability == .available && !session.photoURLs.isEmpty)
    }

    func performPrimaryAction() {
        guard !navigationDisabled, !isCheckingModel, canPerformPrimaryAction else { return }
        isWorking = true
        let inputPhotoURLs = session.photoURLs
        Task {
            errorMessage = nil

            do {
                if analysisAvailability == .downloadable {
                    try await OnDeviceAnalyzer.prepareModel()
                    await refreshAvailability()
                    isWorking = false
                    return
                }

                let analyzedGuide = try await OnDeviceAnalyzer.analyze(photoURLs: inputPhotoURLs)
                guard session.photoURLs == inputPhotoURLs else {
                    isWorking = false
                    return
                }
                session.show(analyzedGuide, photoURLs: inputPhotoURLs, saved: false)
                isEditingPhotos = false
                isWorking = false
                await saveCurrentGuide()
            } catch {
                isWorking = false
                errorMessage = error.localizedDescription
                await refreshAvailability()
            }
        }
    }

    func saveCurrentGuide() async {
        await session.save { guide, urls in
            _ = try await repository.saveAnalyzedGuide(guide, sourcePhotoURLs: urls)
        }
        reloadLibrary()
        if session.saveState == .saved, account != nil { await runSync() }
    }

    func refreshAvailability() async {
        guard !isCheckingModel else { return }
        isCheckingModel = true
        defer { isCheckingModel = false }
        do {
            analysisAvailability = try await OnDeviceAnalyzer.availability()
            modelCheckError = nil
        } catch {
            analysisAvailability = .checkFailed
            // Availability errors contain service diagnostics, never photo inference content.
            modelCheckError = error.localizedDescription
        }
    }

    func reloadLibrary() {
        do {
            let snapshot = try repository.librarySnapshot()
            savedGuides = snapshot.records
            unreadableGuideIDs = snapshot.unreadableIDs
            libraryMessage = nil
            if let id = session.guide?.id, !snapshot.unreadableIDs.contains(id) {
                let record = snapshot.records.first { $0.id == id }
                session.refreshSavedGuide(record, photoURLs: record.map { repository.photoURLs(for: $0) } ?? [])
                if session.guide == nil {
                    showsComponentDetails = false
                    isEditingPhotos = false
                }
            }
        } catch {
            libraryMessage = "Saved guides could not be loaded. Your files have been kept. Try again."
        }
    }

    func restoreAccount() async {
        guard !isSyncing, let baseURL = SyncConfiguration.apiBaseURL else { return }
        isSyncing = true
        let client = AuthClient(baseURL: baseURL)
        do {
            if try await authentication.resumeDeletion(using: client, repository: repository) {
                reloadLibrary()
            } else {
                await authentication.restore(using: client, ownerIDs: repository.syncOwnerIDs)
            }
        } catch {
            syncMessage = error.localizedDescription
        }
        isSyncing = false
        if account != nil { await runSync() }
    }

    func runSync() async {
        guard let account, let baseURL = SyncConfiguration.apiBaseURL, !isSyncing else { return }
        isSyncing = true
        syncMessage = nil
        defer { isSyncing = false }
        do {
            try await syncWhileLocked(account: account, baseURL: baseURL)
        } catch {
            syncMessage = error.localizedDescription
        }
    }

    func syncWhileLocked() async throws {
        guard let account, let baseURL = SyncConfiguration.apiBaseURL else {
            throw AuthClientError.syncUnavailable
        }
        try await syncWhileLocked(account: account, baseURL: baseURL)
    }

    private func syncWhileLocked(account: Account, baseURL: URL) async throws {
        defer { reloadLibrary() }
        let client = SyncClient(baseURL: baseURL)
        do {
            if try await authentication.resumeDeletion(using: AuthClient(baseURL: baseURL), repository: repository) { return }
            try await SyncCoordinator(
                repository: repository,
                client: client,
                accountID: account.id
            ).sync()
        } catch {
            authentication.handleAuthenticationFailure(error, using: client.sessionStore)
            throw error
        }
    }

    func openGuide(_ record: LocalGuideRecord) {
        requestNavigation(.open(record))
    }

    func requestNavigation(_ action: GuideNavigation) {
        guard !navigationDisabled else { return }
        if session.hasUnsavedGuide {
            pendingNavigation = action
            confirmsDiscard = true
        } else {
            navigate(action)
        }
    }

    func navigate(_ action: GuideNavigation) {
        showsComponentDetails = false
        errorMessage = nil
        switch action {
        case .newSetup:
            session.reset()
            isEditingPhotos = false
        case .editPhotos:
            if session.hasUnsavedGuide {
                let urls = session.photoURLs
                session.reset()
                session.replacePhotos(urls)
            }
            isEditingPhotos = true
        case .open(let record):
            session.show(record.guide, photoURLs: repository.photoURLs(for: record), saved: true)
            isEditingPhotos = false
        }
    }

    func deleteGuide(_ record: LocalGuideRecord) {
        Task {
            guard !isSyncing else { return }
            isSyncing = true
            syncMessage = nil
            defer { isSyncing = false }
            do {
                try repository.requestDelete(id: record.id, confirmedLocalOnly: record.syncState.status == .localOnly)
                if session.guide?.id == record.id { session.reset() }
                reloadLibrary()
                if let baseURL = SyncConfiguration.apiBaseURL, let account {
                    try await syncWhileLocked(account: account, baseURL: baseURL)
                }
            } catch {
                syncMessage = error.localizedDescription
            }
        }
    }

    func resolveConflict(_ record: LocalGuideRecord, choice: ConflictResolution) {
        Task {
            guard let baseURL = SyncConfiguration.apiBaseURL, let account else { return }
            guard !isSyncing else { return }
            isSyncing = true
            defer { isSyncing = false }
            let coordinator = SyncCoordinator(
                repository: repository,
                client: SyncClient(baseURL: baseURL),
                accountID: account.id
            )
            do {
                switch choice {
                case .useCloud:
                    try await coordinator.useCloud(id: record.id)
                case .overwriteCloud:
                    try await coordinator.overwriteCloud(id: record.id)
                case .saveAsNew:
                    _ = try coordinator.saveAsNew(id: record.id)
                }
                try await syncWhileLocked(account: account, baseURL: baseURL)
            } catch {
                authentication.handleAuthenticationFailure(error, using: coordinator.client.sessionStore)
                syncMessage = error.localizedDescription
            }
        }
    }
}
