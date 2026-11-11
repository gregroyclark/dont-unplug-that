import DontUnplugThatShared
import Foundation
import Testing
@testable import DontUnplugThat

private func sessionGuide() -> Guide {
    Guide(title: "Two angles", summary: "A connected setup.", components: [
        GuideComponent(displayNumber: 1, name: "Router", photoIndex: 1,
                       location: NormalizedCoordinate(x: 0.3, y: 0.4),
                       likelyPurpose: "Routes traffic", unpluggingImpact: "Network may stop",
                       evidenceLevel: .inferred, uncertaintyNotes: "Check the label"),
        GuideComponent(displayNumber: 2, name: "Cable", photoIndex: 0,
                       location: NormalizedCoordinate(x: 0.6, y: 0.7),
                       likelyPurpose: "Carries a signal", unpluggingImpact: "Signal may stop",
                       evidenceLevel: .observed, uncertaintyNotes: "Destination hidden")
    ])
}

private let sessionPhotos = (0..<3).map { URL(fileURLWithPath: "/tmp/photo-\($0).jpg") }

@MainActor @Test("Opening a guide selects the first component's actual photo")
func openingGuideSelectsMatchingPhoto() {
    let session = GuideSession()
    session.show(sessionGuide(), photoURLs: sessionPhotos, saved: true)
    #expect(session.activePhotoIndex == 1)
    #expect(session.selectedComponent?.name == "Router")
    #expect(!session.hasUnsavedGuide)
}

@MainActor @Test("Switching photos updates or clears the explanation; chips select their photo")
func switchingPhotosKeepsSelectionCoherent() {
    let session = GuideSession()
    session.show(sessionGuide(), photoURLs: sessionPhotos, saved: true)
    session.selectPhoto(0)
    #expect(session.selectedComponent?.name == "Cable")
    session.selectPhoto(2)
    #expect(session.selectedComponent == nil)
    #expect(session.activePhotoComponents.isEmpty)
    session.selectComponent(1)
    #expect(session.activePhotoIndex == 1)
    #expect(session.selectedComponent?.name == "Router")
    session.selectPhoto(99)
    #expect(session.activePhotoIndex == 1)
}

@MainActor @Test("A failed save retains the result and source photos for a retry without inference")
func saveFailureKeepsAnalysis() async {
    let session = GuideSession()
    let guide = sessionGuide()
    session.show(guide, photoURLs: sessionPhotos, saved: false)
    var attempts = 0
    await session.save { result, urls in
        attempts += 1
        #expect(session.guide == guide)
        #expect(session.saveState == .saving)
        #expect(result == guide && urls == sessionPhotos)
        throw CocoaError(.fileWriteOutOfSpace)
    }
    #expect(session.guide == guide)
    #expect(session.photoURLs == sessionPhotos)
    #expect(session.hasUnsavedGuide)
    guard case .failed = session.saveState else {
        Issue.record("Saving must report a separate failure")
        return
    }
    await session.save { result, urls in
        attempts += 1
        #expect(result == guide && urls == sessionPhotos)
    }
    #expect(attempts == 2)
    #expect(session.saveState == .saved)
    #expect(!session.hasUnsavedGuide)
    await session.save { _, _ in Issue.record("A saved result must not save twice") }
}

@MainActor @Test("An old save completion cannot mark a new setup as saved")
func saveCompletionCannotReplaceNewSession() async {
    let session = GuideSession()
    session.show(sessionGuide(), photoURLs: sessionPhotos, saved: false)
    await session.save { _, _ in session.reset() }
    #expect(session.guide == nil)
    #expect(session.photoURLs.isEmpty)
    #expect(session.saveState == .notSaved)
}

@MainActor @Test("Editing photos invalidates old annotations and new setup clears every selection")
func editingAndNewSetupClearStaleResults() {
    let session = GuideSession()
    session.show(sessionGuide(), photoURLs: sessionPhotos, saved: true)
    session.replacePhotos([sessionPhotos[0]])
    #expect(session.guide == nil)
    #expect(session.selectedComponent == nil)
    #expect(session.activePhotoIndex == 0)
    session.reset()
    #expect(session.photoURLs.isEmpty)
    #expect(session.selectedDisplayNumber == 0)
}

private func readerRecord(_ guide: Guide, state: LocalGuideSyncState = .synced(2, ownerID: "owner")) -> LocalGuideRecord {
    LocalGuideRecord(guide: guide, photos: [], syncState: state, createdAt: 1, updatedAt: 2)
}

@MainActor @Test("A saved reader follows remote changes and preserves selection by component ID")
func readerFollowsUpdatedGuide() {
    let session = GuideSession()
    var guide = sessionGuide()
    session.show(guide, photoURLs: sessionPhotos, saved: true)
    session.selectComponent(2)
    guide.title = "Updated elsewhere"
    guide.components[1].name = "Updated cable"
    guide.components[1].displayNumber = 3
    guide.components[1].photoIndex = 2
    session.refreshSavedGuide(readerRecord(guide), photoURLs: sessionPhotos)
    #expect(session.guide?.title == "Updated elsewhere")
    #expect(session.selectedComponent?.name == "Updated cable")
    #expect(session.activePhotoIndex == 2)
    #expect(session.selectedDisplayNumber == 3)
    guide.components.removeLast()
    session.refreshSavedGuide(readerRecord(guide), photoURLs: [sessionPhotos[0], sessionPhotos[1]])
    #expect(session.activePhotoIndex == 1)
    #expect(session.selectedComponent?.name == "Router")
}

@MainActor @Test("A remotely deleted or deletion-pending guide closes its saved reader", arguments: [false, true])
func readerClosesDeletedGuide(pending: Bool) {
    let session = GuideSession()
    let guide = sessionGuide()
    session.show(guide, photoURLs: sessionPhotos, saved: true)
    session.refreshSavedGuide(pending ? readerRecord(guide, state: .deletePending(2, ownerID: "owner")) : nil,
                              photoURLs: pending ? sessionPhotos : [])
    #expect(session.guide == nil)
    #expect(session.photoURLs.isEmpty)
    #expect(session.selectedComponent == nil)
}

@MainActor @Test("Library changes cannot discard an unsaved or failed analysis")
func readerRefreshPreservesUnsavedAnalysis() async {
    let session = GuideSession()
    let guide = sessionGuide()
    session.show(guide, photoURLs: sessionPhotos, saved: false)
    session.refreshSavedGuide(nil, photoURLs: [])
    #expect(session.guide == guide)
    await session.save { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
    var cloud = guide
    cloud.title = "Cloud copy"
    session.refreshSavedGuide(readerRecord(cloud), photoURLs: [])
    #expect(session.guide == guide)
    #expect(session.photoURLs == sessionPhotos)
    #expect(session.hasUnsavedGuide)
}
