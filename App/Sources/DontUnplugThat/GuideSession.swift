import DontUnplugThatShared
import Foundation
import Observation

enum GuideSaveState: Equatable {
    case notSaved
    case saving
    case saved
    case failed(String)
}

/// Owns the photo/result selection and keeps a completed analysis available if saving fails.
@MainActor @Observable
final class GuideSession {
    private(set) var photoURLs: [URL] = []
    private(set) var guide: Guide?
    private(set) var activePhotoIndex = 0
    private(set) var selectedDisplayNumber = 0
    private(set) var saveState = GuideSaveState.notSaved
    private var generation = UUID()
    var contentVersion: UUID { generation }

    var selectedComponent: GuideComponent? {
        guide?.components.first {
            $0.displayNumber == selectedDisplayNumber && $0.photoIndex == activePhotoIndex
        }
    }

    var activePhotoComponents: [GuideComponent] {
        guide?.components.filter { $0.photoIndex == activePhotoIndex } ?? []
    }

    var hasUnsavedGuide: Bool { guide != nil && saveState != .saved }

    func selectPhoto(_ index: Int) {
        guard photoURLs.indices.contains(index) else { return }
        activePhotoIndex = index
        if selectedComponent == nil {
            selectedDisplayNumber = activePhotoComponents.first?.displayNumber ?? 0
        }
    }

    func selectComponent(_ number: Int) {
        guard let component = guide?.components.first(where: { $0.displayNumber == number }),
              photoURLs.indices.contains(component.photoIndex) else { return }
        activePhotoIndex = component.photoIndex
        selectedDisplayNumber = number
    }

    func replacePhotos(_ urls: [URL]) {
        guard urls != photoURLs else { return }
        generation = UUID()
        photoURLs = Array(urls.prefix(maximumGuidePhotoCount))
        guide = nil
        saveState = .notSaved
        selectedDisplayNumber = 0
        activePhotoIndex = min(activePhotoIndex, max(0, photoURLs.count - 1))
    }

    func show(_ guide: Guide, photoURLs: [URL], saved: Bool) {
        generation = UUID()
        self.photoURLs = photoURLs
        self.guide = guide
        saveState = saved ? .saved : .notSaved
        activePhotoIndex = 0
        selectedDisplayNumber = 0
        if let first = guide.components.first { selectComponent(first.displayNumber) }
    }

    func reset() {
        generation = UUID()
        photoURLs = []
        guide = nil
        activePhotoIndex = 0
        selectedDisplayNumber = 0
        saveState = .notSaved
    }

    /// Only a saved reader follows repository changes. An unfinished analysis
    /// remains owned by this session until the user saves or discards it.
    func refreshSavedGuide(_ record: LocalGuideRecord?, photoURLs: [URL]) {
        guard saveState == .saved, let current = guide else { return }
        guard let record else {
            reset()
            return
        }
        guard record.id == current.id else { return }
        guard record.syncState.status != .deletePending else {
            reset()
            return
        }
        let selectedID = selectedComponent?.id
        guide = record.guide
        self.photoURLs = photoURLs
        selectedDisplayNumber = 0
        if let selected = record.guide.components.first(where: { $0.id == selectedID }) {
            selectComponent(selected.displayNumber)
        } else {
            selectPhoto(min(activePhotoIndex, max(0, photoURLs.count - 1)))
        }
    }

    func save(using persist: (Guide, [URL]) async throws -> Void) async {
        guard let guide, saveState != .saving, saveState != .saved else { return }
        let savingGeneration = generation
        let urls = photoURLs
        saveState = .saving
        do {
            try await persist(guide, urls)
            guard generation == savingGeneration else { return }
            saveState = .saved
        } catch {
            guard generation == savingGeneration else { return }
            saveState = .failed(error is CancellationError
                ? "Saving was cancelled. Your analysis is still available. Retry saving."
                : error.localizedDescription)
        }
    }
}
