import Darwin
import Foundation
import Testing
import OpenCSVInExcelCore

final class CSVFilesTests {
    private let directory: URL
    private let cacheURL: URL
    private let cache: CSVCache

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        cacheURL = directory.appendingPathComponent("copies", isDirectory: true)
        cache = try CSVCache(root: cacheURL)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func testCopiesAreUniquePrivateAndLeaveOriginalBytesIntact() throws {
        let original = directory.appendingPathComponent("模拟 样例.CSV")
        let originalBytes = Data([0xD6, 0xD0, 0x2C, 0x31, 0x0D, 0x0A])
        try originalBytes.write(to: original)
        let candidates = try CSVEncoding.candidates(for: CSVFiles.read(original))
        let text = try #require(candidates.first { $0.text == "中,1\r\n" }).text
        let first = try cache.makeCopy(text: text, originalName: original.lastPathComponent)
        let second = try cache.makeCopy(text: text, originalName: original.lastPathComponent)
        #expect(!FileManager.default.fileExists(atPath: first.url.path))
        #expect(first.url != second.url)

        for copy in [first, second] {
            try copy.markHandedOff()
            #expect(copy.url.lastPathComponent == original.lastPathComponent)
            #expect(try Data(contentsOf: copy.url) == CSVEncoding.utf8WithBOM(text))
            let attributes = try FileManager.default.attributesOfItem(atPath: copy.url.path)
            #expect(attributes[.posixPermissions] as? Int == 0o600)
            let entry = copy.url.deletingLastPathComponent()
            #expect(try FileManager.default.contentsOfDirectory(atPath: entry.path) == [original.lastPathComponent])
        }
        #expect(try Data(contentsOf: original) == originalBytes)
    }

    @Test func testSourceRejectsSymlinkDirectoryFIFOAndWrongExtension() throws {
        let original = directory.appendingPathComponent("original.csv")
        try Data("a,b".utf8).write(to: original)
        let symlink = directory.appendingPathComponent("symlink.csv")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: original)
        let folder = directory.appendingPathComponent("folder.csv")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let pipe = directory.appendingPathComponent("pipe.csv")
        #expect(mkfifo(pipe.path, 0o600) == 0)
        let wrongType = directory.appendingPathComponent("notes.txt")
        try Data("a,b".utf8).write(to: wrongType)
        for url in [symlink, folder, pipe, wrongType] {
            #expect(throws: (any Error).self, Comment(rawValue: url.path)) { _ = try CSVFiles.read(url) }
        }
        #expect(throws: (any Error).self) { _ = try cache.makeCopy(text: "a,b", originalName: "../escape.csv") }
        #expect(throws: (any Error).self) { _ = try cache.makeCopy(text: "a,b", originalName: "embedded\0.csv") }
    }

    @Test func testUnsafeCacheRootIsRejected() throws {
        let symlink = directory.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: cacheURL)
        #expect(throws: (any Error).self) { _ = try CSVCache(root: symlink) }
        #expect(chmod(cacheURL.path, 0o755) == 0)
        #expect(throws: (any Error).self) { _ = try CSVCache(root: cacheURL) }
    }

    @Test func testCleanupKeepsFreshAndLockedCopiesAndRemovesOnlyExpiredPendingCopy() throws {
        let active = try cache.makeCopy(text: "a,b", originalName: "active.csv")
        let abandoned = try abandonCopy()
        #expect(cache.removeExpiredCopies(now: Date().addingTimeInterval(6 * 86_400)) == 0)
        let afterRetention = Date().addingTimeInterval(8 * 86_400)
        #expect(cache.removeExpiredCopies(now: afterRetention) == 1)
        #expect(!FileManager.default.fileExists(atPath: abandoned.path))
        #expect(FileManager.default.fileExists(atPath: entry(for: active).path))
        try active.markHandedOff()
        #expect(cache.removeExpiredCopies(now: afterRetention) == 0)
        #expect(FileManager.default.fileExists(atPath: active.url.path))
    }

    @Test func testCleanupPreservesModifiedUnknownReplacedAndLinkedCopies() throws {
        let modified = try abandonCopy()
        let modifiedPayload = modified.appendingPathComponent(".prepared")
        let modification = try FileHandle(forWritingTo: modifiedPayload)
        try modification.write(contentsOf: Data([0x41]))
        try modification.close()

        let unknown = try abandonCopy()
        try Data([0x41]).write(to: unknown.appendingPathComponent("extra"))
        let replaced = try abandonCopy()
        let replacedPayload = replaced.appendingPathComponent(".prepared")
        try FileManager.default.removeItem(at: replacedPayload)
        try Data([0x41]).write(to: replacedPayload, options: [])
        #expect(chmod(replacedPayload.path, 0o600) == 0)

        let linked = try abandonCopy()
        let linkedPayload = linked.appendingPathComponent(".prepared")
        let extraLink = directory.appendingPathComponent("other.csv")
        #expect(link(linkedPayload.path, extraLink.path) == 0)

        let symlinked = try abandonCopy()
        let symlinkedPayload = symlinked.appendingPathComponent(".prepared")
        try FileManager.default.removeItem(at: symlinkedPayload)
        try FileManager.default.createSymbolicLink(at: symlinkedPayload, withDestinationURL: extraLink)

        let noMarker = try abandonCopy()
        try FileManager.default.removeItem(at: noMarker.appendingPathComponent(".pending.json"))
        let malformedMarker = try abandonCopy()
        try Data([0x41]).write(to: malformedMarker.appendingPathComponent(".pending.json"))

        #expect(cache.removeExpiredCopies(now: Date().addingTimeInterval(8 * 86_400)) == 0)
        for url in [modified, unknown, replaced, linked, symlinked, noMarker, malformedMarker, extraLink] {
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
    }

    @Test func testPublishingNeverOverwritesAnExistingPath() throws {
        let copy = try cache.makeCopy(text: "a,b", originalName: "sample.csv")
        let existing = Data("keep this".utf8)
        try existing.write(to: copy.url)
        #expect(throws: (any Error).self) { _ = try copy.markHandedOff() }
        #expect(try Data(contentsOf: copy.url) == existing)
        #expect(cache.removeExpiredCopies(now: Date().addingTimeInterval(8 * 86_400)) == 0)
    }

    @Test func testCacheRootReplacementPreventsPreparingAndHandingOffCopies() throws {
        let original = try cache.makeCopy(text: "one,two", originalName: "original.csv")
        let oldRoot = directory.appendingPathComponent("old-cache")
        try FileManager.default.moveItem(at: cacheURL, to: oldRoot)
        #expect(mkdir(cacheURL.path, 0o700) == 0)
        #expect(throws: (any Error).self) { _ = try cache.makeCopy(text: "one,two", originalName: "other.csv") }
        #expect(throws: (any Error).self) { _ = try original.markHandedOff() }
        let stagedEntry = oldRoot.appendingPathComponent(entry(for: original).lastPathComponent)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: stagedEntry.path))
                == [".pending.json", ".prepared"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: cacheURL.path).isEmpty)
    }

    @Test func testEntryReplacementPreventsHandingOffTheRenamedCopy() throws {
        let copy = try cache.makeCopy(text: "one,two", originalName: "sample.csv")
        let liveEntry = entry(for: copy)
        let oldEntry = directory.appendingPathComponent("old-entry")
        try FileManager.default.moveItem(at: liveEntry, to: oldEntry)
        try FileManager.default.createSymbolicLink(at: liveEntry, withDestinationURL: oldEntry)
        #expect(throws: (any Error).self) { _ = try copy.markHandedOff() }
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: oldEntry.path))
                == [".pending.json", ".prepared"])
    }

    @Test func testPublishedURLRejectsAReplacedVisibleFile() throws {
        let text = "one,two"
        let copy = try cache.makeCopy(text: text, originalName: "sample.csv")
        let handoff = try copy.markHandedOff()
        #expect(try handoff.validatedURL() == copy.url)
        try FileManager.default.moveItem(at: copy.url, to: directory.appendingPathComponent("moved.csv"))
        try CSVEncoding.utf8WithBOM(text).write(to: copy.url)
        #expect(chmod(copy.url.path, 0o600) == 0)
        #expect(throws: (any Error).self) { _ = try handoff.validatedURL() }
    }

    private func abandonCopy() throws -> URL {
        let prepared = try cache.makeCopy(text: "模,拟\r\n", originalName: "pending.csv")
        return entry(for: prepared)
    }

    private func entry(for copy: CSVCache.PreparedCopy) -> URL {
        copy.url.deletingLastPathComponent()
    }
}
