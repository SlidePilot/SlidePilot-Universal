import SlidePilotCore
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// The `.slidepilot` file (NOTES-11, ADR 0019). Exported in Info.plist as the bundle ID
    /// plus `.slidepilot`, so no bundle ID is written here.
    nonisolated static var slidePilotFile: UTType {
        UTType(exportedAs: "\(Bundle.main.bundleIdentifier ?? "SlidePilot").\(SlidePilotFileFormat.fileExtension)", conformingTo: .data)
    }

    /// Every type a `.slidepilot` file may have. Several builds on one device (App Store,
    /// TestFlight, development) each declare their own type for the extension, and the system
    /// gives the file only one of them, so matching only this build's type would grey the
    /// file out in the open panel.
    nonisolated static var slidePilotFileTypes: [UTType] {
        let declared = UTType.types(tag: SlidePilotFileFormat.fileExtension, tagClass: .filenameExtension, conformingTo: nil)
        return [.slidePilotFile] + declared.filter { $0 != .slidePilotFile }
    }
}

/// A `.slidepilot` file opened as a document of its own (double-click, AirDrop, Open With,
/// File ▸ Open; NOTES-11). The exports write theirs with `fileExport`.
///
/// `nonisolated` because the document system reads files off the main actor.
nonisolated struct SlidePilotFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { UTType.slidePilotFileTypes }

    /// A file from a later app version opens with an explanation instead of the system's
    /// generic error.
    let content: Result<SlidePilotFile, SlidePilotFileFormat.DecodingError>

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        do {
            content = .success(try SlidePilotFileFormat.decode(data))
        } catch .newerVersion {
            content = .failure(.newerVersion)
        } catch {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    /// A document that already holds a decoded file, for the Mac snapshots.
    init(file: SlidePilotFile) {
        content = .success(file)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        guard case .success(let file) = content else { throw CocoaError(.fileWriteUnknown) }
        return FileWrapper(regularFileWithContents: try SlidePilotFileFormat.encode(file))
    }
}

extension ExportedFile {
    /// A `.slidepilot` file for `fileExport`, encoded off the main actor (NOTES-11).
    @concurrent
    static func slidePilotFile(_ file: SlidePilotFile, named fileName: String) async throws -> ExportedFile {
        ExportedFile(data: try SlidePilotFileFormat.encode(file), contentType: .slidePilotFile, fileName: fileName)
    }
}
