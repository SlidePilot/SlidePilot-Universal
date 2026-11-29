import Foundation
import Testing
@testable import SlidePilotCore

@Suite struct TemporaryShareFileTests {
    private let directory = FileManager.default.temporaryDirectory
        .appending(path: "TemporaryShareFileTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func contents() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
    }

    @Test func keepsTheSuggestedNameAndTheData() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try TemporaryShareFile.write(Data("notes".utf8), named: "Lecture 1-Notes.rtf", in: directory)

        #expect(file.url.lastPathComponent == "Lecture 1-Notes.rtf")
        #expect(try Data(contentsOf: file.url) == Data("notes".utf8))
    }

    @Test func exportsWithTheSameNameDoNotOverwriteEachOther() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try TemporaryShareFile.write(Data("first".utf8), named: "slides.slidepilot", in: directory)
        let second = try TemporaryShareFile.write(Data("second".utf8), named: "slides.slidepilot", in: directory)

        #expect(first.url != second.url)
        #expect(first != second)
        #expect(try Data(contentsOf: first.url) == Data("first".utf8))
        #expect(try Data(contentsOf: second.url) == Data("second".utf8))
    }

    @Test func removeDeletesTheFileAndItsFolderOnly() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try TemporaryShareFile.write(Data("first".utf8), named: "slides-Drawings.pdf", in: directory)
        let second = try TemporaryShareFile.write(Data("second".utf8), named: "slides-Drawings.pdf", in: directory)

        first.remove()

        #expect(!FileManager.default.fileExists(atPath: first.url.path(percentEncoded: false)))
        #expect(contents() == [second.id.uuidString])
        // Removing twice is harmless.
        first.remove()
        #expect(try Data(contentsOf: second.url) == Data("second".utf8))
    }

    @Test func aSlashInTheNameDoesNotCreateAFolder() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try TemporaryShareFile.write(Data(), named: "a/b.pdf", in: directory)

        #expect(file.url.lastPathComponent == "a:b.pdf")
        #expect(file.url.deletingLastPathComponent().lastPathComponent == file.id.uuidString)
    }
}
