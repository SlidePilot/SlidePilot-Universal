import Foundation
import Testing
import SlidePilotCore

/// The place of a PDF on the Mac's Desktop and Documents folders in iCloud (SYNC-01, ADR 0025).
@Suite
struct DeckLocationDeviceTests {
    private let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)

    private func location(_ path: String, isICloudItem: Bool = true) -> DeckLocation {
        DeckLocation(url: URL(filePath: path), isICloudItem: isICloudItem, homeDirectory: home)
    }

    @Test(arguments: [
        ("/Users/someone/Documents/Talks/Flows.pdf", ["Documents", "Talks"]),
        ("/Users/someone/Desktop/Flows.pdf", ["Desktop"]),
        ("/Users/someone/Documents/Flows.pdf", ["Documents"]),
    ])
    func desktopAndDocumentsInICloudAreICloudDrive(path: String, folders: [String]) {
        let location = location(path)
        #expect(location.fileName == "Flows.pdf")
        #expect(location.storage == DeckLocation.iCloudDriveStorage)
        #expect(location.folderNames == folders)
    }

    @Test func desktopNotInICloudIsLocal() {
        let location = location("/Users/someone/Documents/Talks/Flows.pdf", isICloudItem: false)
        #expect(location.storage == nil)
        #expect(location.folderNames.isEmpty)
    }

    @Test(arguments: [
        "/Users/someone/Downloads/Flows.pdf",
        "/Users/someone/Flows.pdf",
        "/Users/other/Documents/Flows.pdf",
        "/Volumes/Stick/Documents/Flows.pdf",
        "/Users/someone/Documentsx/Flows.pdf",
    ])
    func otherPlacesAreLocal(path: String) {
        let location = location(path)
        #expect(location.storage == nil)
        #expect(location.fileName == "Flows.pdf")
    }

    @Test func mobileDocumentsKeepTheirContainer() {
        let location = location("/Users/someone/Library/Mobile Documents/com~apple~CloudDocs/Documents/Flows.pdf")
        #expect(location.storage == "com~apple~CloudDocs")
        #expect(location.folderNames == ["Documents"])
        let iPad = DeckLocation(
            url: URL(filePath: "/private/var/mobile/Library/Mobile Documents/iCloud~com~example~Notes/Flows.pdf"),
            isICloudItem: true, homeDirectory: nil
        )
        #expect(iPad.storage == "iCloud~com~example~Notes")
        #expect(iPad.folderNames.isEmpty)
    }

    @Test func withoutAHomeFolderOnlyThePathCounts() {
        let location = DeckLocation(url: URL(filePath: "/Users/someone/Documents/Flows.pdf"), isICloudItem: true, homeDirectory: nil)
        #expect(location.storage == nil)
    }
}
