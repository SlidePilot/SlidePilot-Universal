import Foundation

/// An export written for the system share sheet (NOTES-06, DRAW-10, NOTES-11): a temporary
/// file in a folder of its own, so Save to Files, AirDrop and Mail keep the suggested name
/// and two exports with the same name do not overwrite each other.
public struct TemporaryShareFile: Sendable, Identifiable, Equatable {
    public let id: UUID
    public let url: URL

    /// Writes `data` as `<directory>/<unique folder>/<fileName>`.
    public static func write(
        _ data: Data,
        named fileName: String,
        in directory: URL = .temporaryDirectory
    ) throws -> TemporaryShareFile {
        let id = UUID()
        let folder = directory.appending(path: id.uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A slash in the name would be read as a folder.
        let name = fileName.replacingOccurrences(of: "/", with: ":")
        let url = folder.appending(path: name, directoryHint: .notDirectory)
        do {
            try data.write(to: url)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return TemporaryShareFile(id: id, url: url)
    }

    /// Removes the file and its folder. Call it when the share sheet is done with the file.
    public func remove() {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}
