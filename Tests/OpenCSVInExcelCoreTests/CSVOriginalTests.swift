import Darwin
import Foundation
import Testing
@testable import OpenCSVInExcelCore

final class CSVOriginalTests {
    private let directory: URL
    private let originalDirectory: URL
    private let sourceURL: URL
    private let cacheURL: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        originalDirectory = directory.appendingPathComponent("originals")
        sourceURL = originalDirectory.appendingPathComponent("fixture.csv")
        cacheURL = directory.appendingPathComponent("cache")
        try FileManager.default.createDirectory(at: originalDirectory, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    // Keep each case on a single-argument Swift Testing entry point for runner compatibility.
    @Test(arguments: [1, 2])
    func finderLastUsedDateAddedBeforeWritingDoesNotRejectAnUnchangedCSV(_ boundary: Int) throws {
        try checkFinderLastUsedDateBeforeWriting(boundary, rewriteSameDate: false)
    }

    @Test(arguments: [1, 2])
    func finderLastUsedDateRewrittenBeforeWritingDoesNotRejectAnUnchangedCSV(_ boundary: Int) throws {
        try checkFinderLastUsedDateBeforeWriting(boundary, rewriteSameDate: true)
    }

    private func checkFinderLastUsedDateBeforeWriting(_ boundary: Int, rewriteSameDate: Bool) throws {
        let bytes = Data("name,value\n".utf8)
        try bytes.write(to: sourceURL)
        if rewriteSameDate { try updateLastUsed() }
        let before = try stamp(sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        var checks = 0
        let target = try #require(try document.prepareForExcel(selection: 0, confirmExcelAvailable: {
            checks += 1
            if checks == boundary {
                try updateLastUsed()
                let after = try stamp(sourceURL)
                #expect(after.changed != before.changed && after.modified == before.modified)
                #expect(after.isSameObject(as: before))
                #expect(try Data(contentsOf: sourceURL) == bytes)
            }
        }, cache: unavailableCache))
        #expect(checks == 2)
        #expect(target.wasConvertedInPlace)
        #expect(try target.validatedURL() == sourceURL.standardizedFileURL)
        #expect(try Data(contentsOf: sourceURL) == Data(CSVEncoding.utf8BOM) + bytes)
        #expect(try stamp(sourceURL).isSameObject(as: before))
    }

    @Test(arguments: [false, true])
    func lastUsedDateUpdateBeforeHandoffDoesNotRejectAnUnchangedCSV(_ alreadyHasBOM: Bool) throws {
        try checkMetadataRewriteBeforeHandoff(alreadyHasBOM, rewriteSameValue: false)
    }

    @Test(arguments: [false, true])
    func identicalMetadataRewriteBeforeHandoffDoesNotRejectAnUnchangedCSV(_ alreadyHasBOM: Bool) throws {
        try checkMetadataRewriteBeforeHandoff(alreadyHasBOM, rewriteSameValue: true)
    }

    private func checkMetadataRewriteBeforeHandoff(_ alreadyHasBOM: Bool, rewriteSameValue: Bool) throws {
        let converted = CSVEncoding.utf8WithBOM("a,b\n")
        let input = alreadyHasBOM ? converted : Data("a,b\n".utf8)
        try input.write(to: sourceURL)
        let name = "org.open-csv-in-excel.test"
        let value = Data("unchanged".utf8)
        if rewriteSameValue {
            try updateAttribute(name, value)
        } else {
            try updateLastUsed(seconds: 1_700_000_000)
        }
        let document = try CSVFiles.inspect(sourceURL)
        let target = try #require(try document.prepareForExcel(selection: 0, cache: unavailableCache))
        let before = try stamp(sourceURL)
        if rewriteSameValue {
            try updateAttribute(name, value)
        } else {
            try updateLastUsed()
        }
        let after = try stamp(sourceURL)
        #expect(after.changed != before.changed && after.modified == before.modified)
        #expect(after.isSameObject(as: before))
        #expect(target.wasConvertedInPlace != alreadyHasBOM)
        #expect(try target.validatedURL() == sourceURL.standardizedFileURL)
        #expect(try Data(contentsOf: sourceURL) == converted)
    }

    private static let concurrentChanges = [
        "content", "quarantine", "ACL", "mode", "xattr", "inode",
        "content-same-last-used", "quarantine-same-last-used", "invalid-last-used", "older-last-used",
    ]

    @Test(arguments: CSVOriginalTests.concurrentChanges)
    func finderLastUsedDateCannotHideOtherChangesBeforeWriting(_ change: String) throws {
        try checkFinderLastUsedDateWithOtherChanges(change, handoff: false)
    }

    @Test(arguments: CSVOriginalTests.concurrentChanges)
    func finderLastUsedDateCannotHideOtherChangesBeforeHandoff(_ change: String) throws {
        try checkFinderLastUsedDateWithOtherChanges(change, handoff: true)
    }

    private func checkFinderLastUsedDateWithOtherChanges(_ change: String, handoff: Bool) throws {
        let original = Data("a,b\n".utf8)
        try original.write(to: sourceURL)
        try #require(chmod(sourceURL.path, 0o600) == 0)
        if change.hasSuffix("-same-last-used") || change == "older-last-used" { try updateLastUsed() }
        let document = try CSVFiles.inspect(sourceURL)
        let target = handoff ? try document.prepareForExcel(selection: 0, cache: unavailableCache) : nil
        let before = try stamp(sourceURL)
        let expected = try Data(contentsOf: sourceURL)
        var latest = expected
        switch change {
        case "content", "content-same-last-used":
            latest[latest.count - 2] = 0x63
            let source = open(sourceURL.path, O_RDWR | O_NOFOLLOW)
            try #require(source >= 0)
            defer { close(source) }
            let written = latest.withUnsafeBytes { pwrite(source, $0.baseAddress, $0.count, 0) }
            try #require(written == latest.count)
            var times = [timespec(tv_sec: before.accessed.seconds, tv_nsec: before.accessed.nanoseconds),
                         timespec(tv_sec: before.modified.seconds, tv_nsec: before.modified.nanoseconds)]
            try #require(futimens(source, &times) == 0)
        case "quarantine", "quarantine-same-last-used":
            try updateAttribute(quarantineAttribute, Data("0081;67483965;TestFixture;".utf8))
        case "ACL":
            try addACL("readattr")
        case "mode":
            try #require(chmod(sourceURL.path, 0o640) == 0)
        case "xattr":
            try updateAttribute("org.open-csv-in-excel.test", Data("changed".utf8))
        case "inode":
            try latest.write(to: sourceURL, options: .atomic)
        case "invalid-last-used", "older-last-used":
            break
        default:
            Issue.record("Unexpected fixture change")
        }
        if change == "invalid-last-used" {
            try updateAttribute("com.apple.lastuseddate#PS", Data(repeating: 0, count: 16))
        } else if change == "older-last-used" {
            try updateLastUsed(seconds: 1_700_000_000)
        } else {
            try updateLastUsed()
        }
        if change.hasPrefix("content") {
            let after = try stamp(sourceURL)
            #expect(after.isSameObject(as: before) && after.size == before.size && after.modified == before.modified)
        }
        do {
            if let target {
                _ = try target.validatedURL()
            } else {
                _ = try document.prepareForExcel(selection: 0, cache: unavailableCache)
            }
            Issue.record("Expected the concurrent change to be rejected")
        } catch FileError.sourceChanged {}
        #expect(try Data(contentsOf: sourceURL) == latest)
        #expect(try FileManager.default.contentsOfDirectory(atPath: originalDirectory.path) == ["fixture.csv"])
    }

    @Test(arguments: [false, true])
    func finderLastUsedDateDuringWritingDoesNotRelaxRecoveryChecks(_ rewriteSameDate: Bool) throws {
        let bytes = Data("a,b\n".utf8)
        try bytes.write(to: sourceURL)
        if rewriteSameDate { try updateLastUsed() }
        let before = try stamp(sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        do {
            _ = try document.prepareForExcel(selection: 0, cache: unavailableCache, sync: { descriptor in
                if try FileStamp(descriptor).isSameObject(as: before) { try updateLastUsed() }
                try synchronize(descriptor)
            }, write: pwrite)
            Issue.record("Expected recovery to retain the backup when the file revision changed during writing")
        } catch FileError.recoveryRequired(.verified(let path)) {
            #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == bytes)
        }
        #expect(try Data(contentsOf: sourceURL) == Data(CSVEncoding.utf8BOM) + bytes)
    }

    @Test func identicalRewriteWithoutACompleteMetadataSnapshotStillFails() throws {
        let bytes = Data("a,b\n".utf8)
        try bytes.write(to: sourceURL)
        try updateAttribute("com.apple.ResourceFork", Data(repeating: 0x41, count: 257 * 1024))
        try updateLastUsed()
        let document = try CSVFiles.inspect(sourceURL)
        let before = try stamp(sourceURL)
        try updateLastUsed()
        #expect(try stamp(sourceURL).changed != before.changed)
        do {
            _ = try document.prepareForExcel(selection: 0, cache: unavailableCache)
            Issue.record("Expected an incomplete snapshot to prevent accepting a ctime change")
        } catch FileError.sourceChanged {}
        #expect(try Data(contentsOf: sourceURL) == bytes)
    }

    @Test func stableProvenanceUpdateAtWritableOpenUsesTheNewSnapshot() throws {
        let bytes = Data("a,b\n".utf8)
        try bytes.write(to: sourceURL)
        try markProvenance(1)
        let document = try CSVFiles.inspect(sourceURL, readMetadata: simulatedProvenance)
        let before = try stamp(sourceURL)
        let target = try #require(try document.prepareForExcel(
            selection: 0, cache: unavailableCache, readMetadata: simulatedProvenance,
            openForWriting: { directory, name in
                let source = openat(directory, name, readFlags | O_RDWR)
                if source >= 0 {
                    do { try markProvenance(2) }
                    catch { Issue.record(error) }
                }
                return source
            }, write: pwrite
        ))
        #expect(target.wasConvertedInPlace)
        #expect(try stamp(sourceURL).isSameObject(as: before))
        #expect(try attribute(provenanceFixtureName, at: sourceURL) == Data([2]))
        #expect(try Data(contentsOf: target.validatedURL()) == Data(CSVEncoding.utf8BOM) + bytes)
    }

    @Test(arguments: ["before-open", "after-backup", "unstable", "quarantine", "ACL", "same-length-edit"])
    func provenanceRecheckDoesNotAcceptConcurrentChanges(_ change: String) throws {
        let bytes = Data("a,b\n".utf8)
        try bytes.write(to: sourceURL)
        try markProvenance(1)
        let document = try CSVFiles.inspect(sourceURL, readMetadata: simulatedProvenance)
        let before = try stamp(sourceURL)
        var expected = bytes
        var checks = 0
        var reads = 0
        var opened = false
        do {
            _ = try document.prepareForExcel(selection: 0, confirmExcelAvailable: {
                checks += 1
                if checks == 1 && change == "before-open" { try markProvenance(2) }
                if checks == 2 && change == "after-backup" { try markProvenance(3) }
            }, cache: unavailableCache, readMetadata: { descriptor in
                let metadata = try simulatedProvenance(descriptor)
                reads += 1
                if change == "unstable" && reads == 3 { try markProvenance(3) }
                return metadata
            }, openForWriting: { directory, name in
                opened = true
                let source = openat(directory, name, readFlags | O_RDWR)
                guard source >= 0 else { return source }
                do {
                    try markProvenance(2)
                    switch change {
                    case "quarantine":
                        try updateAttribute(quarantineAttribute, Data("0081;67483965;TestFixture;".utf8))
                    case "ACL":
                        try addACL("readattr")
                    case "same-length-edit":
                        expected = Data("a,c\n".utf8)
                        let written = expected.withUnsafeBytes { pwrite(source, $0.baseAddress, $0.count, 0) }
                        try #require(written == expected.count)
                        var times = [timespec(tv_sec: before.accessed.seconds, tv_nsec: before.accessed.nanoseconds),
                                     timespec(tv_sec: before.modified.seconds, tv_nsec: before.modified.nanoseconds)]
                        try #require(futimens(source, &times) == 0)
                    default:
                        break
                    }
                } catch { Issue.record(error) }
                return source
            }, write: { _, _, _, _ in
                Issue.record("The writer must not run after a failed provenance recheck")
                errno = EIO
                return -1
            })
            Issue.record("Expected the concurrent change to be rejected")
        } catch FileError.sourceChanged {}
        #expect(opened == (change != "before-open"))
        #expect(try Data(contentsOf: sourceURL) == expected)
        #expect(try stamp(sourceURL).isSameObject(as: before))
        #expect(try FileManager.default.contentsOfDirectory(atPath: originalDirectory.path) == ["fixture.csv"])
    }

    private var provenanceFixtureName: String { "org.open-csv-in-excel.provenance-fixture" }

    private func markProvenance(_ token: UInt8) throws {
        try updateAttribute(provenanceFixtureName, Data([token]))
    }

    private func simulatedProvenance(_ descriptor: Int32) throws -> SourceMetadata {
        // APFS manages the real attribute. Map only a synthetic fixture attribute in test snapshots.
        let actual = try SourceMetadata(descriptor)
        var attributes = actual.attributes
        attributes[Data("com.apple.provenance".utf8)] = attributes.removeValue(forKey: Data(provenanceFixtureName.utf8))
        return SourceMetadata(lastUsed: actual.lastUsed, attributes: attributes, acl: actual.acl)
    }

    private func updateLastUsed(seconds: Int = 1_760_000_000) throws {
        var timestamp = timespec(tv_sec: seconds, tv_nsec: 0)
        let value = withUnsafeBytes(of: &timestamp) { Data($0) }
        try updateAttribute("com.apple.lastuseddate#PS", value)
    }

    private func updateAttribute(_ name: String, _ value: Data) throws {
        let descriptor = open(sourceURL.path, O_RDONLY | O_NOFOLLOW)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        try setExtendedAttribute(name, value: value, on: descriptor)
    }

    @Test func validUTF8BOMKeepsTheOriginalInodeEvenWhenReadOnly() throws {
        let bytes = CSVEncoding.utf8WithBOM("列,值\r\n1,2\n")
        try bytes.write(to: sourceURL)
        try #require(chmod(sourceURL.path, 0o444) == 0)
        let before = try stamp(sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        let target = try #require(try document.prepareForExcel(selection: 0, cache: unavailableCache))
        guard case .original = target else { Issue.record("Expected the original URL"); return }
        #expect(try target.validatedURL() == sourceURL.standardizedFileURL)
        #expect(try Data(contentsOf: sourceURL) == bytes)
        #expect(try stamp(sourceURL).matchesAfterReading(before))
    }

    @Test func bomlessUTF8PreservesEveryOriginalByteAndUpdatesTheOriginalPath() throws {
        let bytes = Data("e\u{0301},é\r\nnext,row\r".utf8)
        try bytes.write(to: sourceURL)
        let before = try stamp(sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        let utf8 = try #require(document.candidates.firstIndex { $0.name.hasPrefix("UTF-8") })
        let target = try #require(try document.prepareForExcel(selection: utf8, cache: unavailableCache))
        #expect(try target.validatedURL() == sourceURL.standardizedFileURL)
        #expect(try Data(contentsOf: sourceURL) == Data(CSVEncoding.utf8BOM) + bytes)
        #expect(try stamp(sourceURL).isSameObject(as: before))
        #expect(try FileManager.default.contentsOfDirectory(atPath: originalDirectory.path) == ["fixture.csv"])
    }

    @Test func selectedLegacyDecodingsAndBothUTF16ByteOrdersWriteBack() throws {
        let fixtures: [(Data, String)] = [
            (Data([0x95, 0x32, 0x82, 0x36, 0x2C, 0x31, 0x0D, 0x0A]), "𠀀,1\r\n"),
            (Data([0xD6, 0xD0, 0xCE, 0xC4, 0x2C, 0x31]), "中文,1"),
            (Data([0xA4, 0xA4, 0xA4, 0xE5, 0x2C, 0x31]), "中文,1"),
            (Data([0xFF, 0xFE, 0x2D, 0x4E, 0x2C, 0x00, 0x31, 0x00]), "中,1"),
            (Data([0xFE, 0xFF, 0x4E, 0x2D, 0x00, 0x2C, 0x00, 0x31]), "中,1"),
        ]
        for (bytes, expected) in fixtures {
            try bytes.write(to: sourceURL)
            let document = try CSVFiles.inspect(sourceURL)
            let choice = try #require(document.candidates.firstIndex { $0.text == expected })
            let target = try #require(try document.prepareForExcel(selection: choice, cache: unavailableCache))
            #expect(try target.validatedURL() == sourceURL.standardizedFileURL)
            #expect(try Data(contentsOf: sourceURL) == CSVEncoding.utf8WithBOM(expected))
        }
    }

    @Test func ambiguousCancellationAndMalformedInputLeaveOriginalsUntouched() throws {
        let ambiguous = Data([0xD6, 0xD0, 0xCE, 0xC4])
        try ambiguous.write(to: sourceURL)
        let before = try stamp(sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        #expect(document.candidates.count > 1)
        #expect(try document.prepareForExcel(selection: nil, cache: unavailableCache) == nil)
        #expect(try Data(contentsOf: sourceURL) == ambiguous)
        #expect(try stamp(sourceURL).matchesAfterReading(before))

        for invalid in [Data([0xEF, 0xBB, 0xBF, 0xFF]), Data([0, 0x2C, 1])] {
            try invalid.write(to: sourceURL)
            let before = try stamp(sourceURL)
            #expect(throws: CSVEncoding.DetectionError.self) { try CSVFiles.inspect(sourceURL) }
            #expect(try Data(contentsOf: sourceURL) == invalid)
            #expect(try stamp(sourceURL).matchesAfterReading(before))
        }
    }

    @Test func writeBackPreservesInodePermissionsACLAndAttributesAndAdvancesMtime() throws {
        try Data("name,value".utf8).write(to: sourceURL)
        let attrName = "org.open-csv-in-excel.test"
        let note = Data("fixture metadata".utf8)
        let quarantine = Data("0081;67483965;TestFixture;56C32E76-0A60-4B53-ADF5-486380F56117".utf8)
        try #require(chmod(sourceURL.path, 0o640) == 0)
        let descriptor = open(sourceURL.path, O_RDONLY)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        try setExtendedAttribute(attrName, value: note, on: descriptor)
        try setExtendedAttribute(quarantineAttribute, value: quarantine, on: descriptor)
        var timestamps = [timespec(tv_sec: 1_700_000_000, tv_nsec: 123_456_789),
                          timespec(tv_sec: 1_700_000_001, tv_nsec: 987_654_321)]
        try #require(futimens(descriptor, &timestamps) == 0)
        let chmodACL = try Process.run(URL(fileURLWithPath: "/bin/chmod"),
                                      arguments: ["+a", "\(NSUserName()) allow readattr,readextattr", sourceURL.path])
        chmodACL.waitUntilExit()
        try #require(chmodACL.terminationStatus == 0)
        let before = try FileStamp(descriptor)
        let document = try CSVFiles.inspect(sourceURL)
        let target = try #require(try document.prepareForExcel(selection: 0, cache: unavailableCache))
        #expect(try target.validatedURL() == sourceURL.standardizedFileURL)

        let after = try stamp(sourceURL)
        #expect(after.mode == before.mode)
        #expect(after.owner == before.owner && after.group == before.group)
        #expect(after.isSameObject(as: before))
        #expect(after.modified.seconds > before.modified.seconds)
        #expect(after.changed.seconds >= before.changed.seconds)
        #expect(try attribute(attrName, at: sourceURL) == note)
        #expect(try attribute(quarantineAttribute, at: sourceURL) == quarantine)
        let updated = open(sourceURL.path, O_RDONLY)
        try #require(updated >= 0)
        defer { close(updated) }
        let acl = try #require(acl_get_fd_np(updated, ACL_TYPE_EXTENDED))
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        let text = try #require(acl_to_text(acl, nil))
        defer { acl_free(text) }
        #expect(String(cString: text).contains("readattr"))
    }

    @Test func readonlyFileFallsBackToACacheCopyWithQuarantinePreserved() throws {
        let bytes = Data("a,b\r\n".utf8)
        let quarantine = Data("0081;67483965;TestFixture;56C32E76-0A60-4B53-ADF5-486380F56117".utf8)
        try bytes.write(to: sourceURL)
        let descriptor = open(sourceURL.path, O_RDONLY)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        try setExtendedAttribute(quarantineAttribute, value: quarantine, on: descriptor)
        try #require(chmod(sourceURL.path, 0o444) == 0)
        let document = try CSVFiles.inspect(sourceURL)
        let before = try stamp(sourceURL)
        let target = try #require(try document.prepareForExcel(selection: 0) { try CSVCache(root: cacheURL) })
        guard case .copy = target else { Issue.record("Expected a cache copy"); return }
        let copy = try target.validatedURL()
        #expect(copy.standardizedFileURL != sourceURL.standardizedFileURL)
        #expect(try Data(contentsOf: copy) == Data(CSVEncoding.utf8BOM) + bytes)
        #expect(try attribute(quarantineAttribute, at: copy) == quarantine)
        #expect(try Data(contentsOf: sourceURL) == bytes)
        #expect(try stamp(sourceURL).matchesAfterReading(before))
    }

    @Test func finderLockedFileFallsBackWithoutRemovingTheLock() throws {
        let bytes = Data("a,b".utf8)
        try bytes.write(to: sourceURL)
        let locked = UInt32(UF_IMMUTABLE)
        try #require(chflags(sourceURL.path, locked) == 0)
        defer { _ = chflags(sourceURL.path, 0) }
        let document = try CSVFiles.inspect(sourceURL)
        let target = try #require(try document.prepareForExcel(selection: 0) { try CSVCache(root: cacheURL) })
        guard case .copy = target else { Issue.record("Expected a cache copy"); return }
        #expect(try Data(contentsOf: target.validatedURL()) == Data(CSVEncoding.utf8BOM) + bytes)
        #expect(try stamp(sourceURL).flags & locked == locked)
        #expect(try Data(contentsOf: sourceURL) == bytes)
    }

    @Test(arguments: [0o555, 0o111])
    func readonlyParentFallsBackAndUnavailableCacheLeavesSourceIntact(mode: Int) throws {
        let bytes = Data("a,b".utf8)
        try bytes.write(to: sourceURL)
        try #require(chmod(originalDirectory.path, mode_t(mode)) == 0)
        defer { _ = chmod(originalDirectory.path, 0o755) }
        let before = try stamp(sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        #expect(throws: UnavailableCache.self) {
            try document.prepareForExcel(selection: 0, cache: unavailableCache)
        }
        let target = try #require(try document.prepareForExcel(selection: 0) { try CSVCache(root: cacheURL) })
        guard case .copy = target else { Issue.record("Expected a cache copy"); return }
        #expect(try Data(contentsOf: target.validatedURL()) == Data(CSVEncoding.utf8BOM) + bytes)
        #expect(try Data(contentsOf: sourceURL) == bytes)
        #expect(try stamp(sourceURL).matchesAfterReading(before))
    }

    @Test func readOnlyHardLinksFallBackWithoutChangingEitherName() throws {
        let bytes = Data("name,value".utf8)
        try bytes.write(to: sourceURL)
        let otherName = originalDirectory.appendingPathComponent("alias.csv")
        try #require(link(sourceURL.path, otherName.path) == 0)
        try #require(chmod(sourceURL.path, 0o444) == 0)
        let before = try stamp(sourceURL)

        let document = try CSVFiles.inspect(sourceURL)
        let target = try #require(try document.prepareForExcel(selection: 0) { try CSVCache(root: cacheURL) })
        guard case .copy = target else { Issue.record("Expected a cache copy"); return }
        #expect(try Data(contentsOf: target.validatedURL()) == Data(CSVEncoding.utf8BOM) + bytes)
        #expect(try Data(contentsOf: sourceURL) == bytes)
        #expect(try Data(contentsOf: otherName) == bytes)
        #expect(try stamp(sourceURL).matchesAfterReading(before))
        #expect(try stamp(otherName).isSameObject(as: before))
    }

    @Test func aclWriteGrantPermitsInPlaceConversionEvenWithReadOnlyModeBits() throws {
        let bytes = Data("name,value".utf8)
        try bytes.write(to: sourceURL)
        try #require(chmod(sourceURL.path, 0o444) == 0)
        try addACL("write")
        try #require(faccessat(AT_FDCWD, sourceURL.path, W_OK, AT_EACCESS) == 0)

        let document = try CSVFiles.inspect(sourceURL)
        let target = try #require(try document.prepareForExcel(selection: 0, cache: unavailableCache))
        #expect(target.wasConvertedInPlace)
        #expect(try target.validatedURL() == sourceURL.standardizedFileURL)
        #expect(try Data(contentsOf: sourceURL) == Data(CSVEncoding.utf8BOM) + bytes)
        #expect(try stamp(sourceURL).mode & 0o777 == 0o444)
        #expect(faccessat(AT_FDCWD, sourceURL.path, W_OK, AT_EACCESS) == 0)
    }

    @Test func changedSourceOrHardLinkCannotBeReplaced() throws {
        try Data("a,b".utf8).write(to: sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        let edited = Data("other,content".utf8)
        try edited.write(to: sourceURL)
        #expect(throws: FileError.self) {
            try document.prepareForExcel(selection: 0, cache: unavailableCache)
        }
        #expect(try Data(contentsOf: sourceURL) == edited)

        let alias = originalDirectory.appendingPathComponent("alias.csv")
        try #require(link(sourceURL.path, alias.path) == 0)
        let linked = try CSVFiles.inspect(sourceURL)
        #expect(throws: FileError.self) {
            try linked.prepareForExcel(selection: 0, cache: unavailableCache)
        }
        #expect(try Data(contentsOf: alias) == edited)
        #expect(try Data(contentsOf: sourceURL) == edited)
        let symlink = originalDirectory.appendingPathComponent("link.csv")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: sourceURL)
        #expect(throws: FileError.self) { try CSVFiles.inspect(symlink) }
    }

    @Test func replacingTheSourceParentAfterInspectionDoesNotTouchEitherCopy() throws {
        let previous = Data("old,content".utf8)
        let current = Data("new,content".utf8)
        try previous.write(to: sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        let oldDirectory = directory.appendingPathComponent("old")
        try FileManager.default.moveItem(at: originalDirectory, to: oldDirectory)
        try FileManager.default.createDirectory(at: originalDirectory, withIntermediateDirectories: false)
        try current.write(to: sourceURL)
        #expect(throws: FileError.self) {
            try document.prepareForExcel(selection: 0, cache: unavailableCache)
        }
        #expect(try Data(contentsOf: sourceURL) == current)
        #expect(try Data(contentsOf: oldDirectory.appendingPathComponent(sourceURL.lastPathComponent)) == previous)
    }

    @Test func excelBecomingUnavailableBeforeCommitLeavesOriginalIntact() throws {
        struct Unavailable: Error {}
        let bytes = Data("a,b".utf8)
        try bytes.write(to: sourceURL)
        let original = try stamp(sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        var availabilityChecks = 0
        #expect(throws: Unavailable.self) {
            try document.prepareForExcel(selection: 0, confirmExcelAvailable: {
                availabilityChecks += 1
                if availabilityChecks == 2 { throw Unavailable() }
            }, cache: unavailableCache)
        }
        #expect(availabilityChecks == 2)
        #expect(try stamp(sourceURL).matchesAfterReading(original))
        #expect(try Data(contentsOf: sourceURL) == bytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: originalDirectory.path) == ["fixture.csv"])
    }

    @Test func backupIsPrivateAndSyncedBeforeAnyBytesAreOverwritten() throws {
        let bytes = Data("a,b".utf8)
        try bytes.write(to: sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        var syncedBackup = false
        var checkedBackup = false
        let target = try #require(try document.prepareForExcel(
            selection: 0, cache: unavailableCache, sync: { fd in
                try synchronize(fd)
                if try FileStamp(fd).isPrivateFile { syncedBackup = true }
            }, write: { fd, start, count, offset in
                do {
                    let backup = try backupURL()
                    #expect(syncedBackup)
                    #expect(try stamp(backup).isPrivateFile)
                    #expect(try stamp(backup.deletingLastPathComponent()).isPrivateDirectory)
                    #expect(try Data(contentsOf: backup) == bytes)
                    #expect(try Data(contentsOf: sourceURL) == bytes)
                    checkedBackup = true
                    return pwrite(fd, start, count, offset)
                } catch {
                    Issue.record(error)
                    errno = EIO
                    return -1
                }
            }))
        #expect(checkedBackup && target.wasConvertedInPlace)
        #expect(try FileManager.default.contentsOfDirectory(atPath: originalDirectory.path) == ["fixture.csv"])
    }

    @Test func backupSyncFailureNeverWritesTheOriginal() throws {
        let bytes = Data("a,b".utf8)
        try bytes.write(to: sourceURL)
        let before = try stamp(sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        struct BackupFailure: Error {}
        #expect(throws: BackupFailure.self) {
            try document.prepareForExcel(selection: 0, cache: unavailableCache, sync: { _ in
                throw BackupFailure()
            }, write: { _, _, _, _ in
                Issue.record("Source write attempted after backup failure")
                return -1
            })
        }
        #expect(try stamp(sourceURL).matchesAfterReading(before))
        #expect(try Data(contentsOf: sourceURL) == bytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: originalDirectory.path) == ["fixture.csv"])
    }

    @Test func sourceLockContentionLeavesTheOriginalAndFolderUntouched() throws {
        let bytes = Data("a,b".utf8)
        try bytes.write(to: sourceURL)
        let fd = open(sourceURL.path, O_RDWR)
        try #require(fd >= 0)
        defer { close(fd) }
        try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)
        let document = try CSVFiles.inspect(sourceURL)
        do {
            _ = try document.prepareForExcel(selection: 0, cache: unavailableCache)
            Issue.record("Expected an exclusive lock conflict")
        } catch FileError.system(let operation, let code) {
            #expect(operation == "Lock original CSV" && code == EWOULDBLOCK)
        }
        #expect(try Data(contentsOf: sourceURL) == bytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: originalDirectory.path) == ["fixture.csv"])
    }

    @Test func partialWriteFailureRestoresAndVerifiesTheSameInode() throws {
        let bytes = Data("a,b".utf8)
        try bytes.write(to: sourceURL)
        let before = try stamp(sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        var attempts = 0
        do {
            _ = try document.prepareForExcel(selection: 0, cache: unavailableCache, write: { fd, start, count, offset in
                attempts += 1
                if attempts == 1 { return pwrite(fd, start, 2, offset) }
                if attempts == 2 { errno = EIO; return -1 }
                return pwrite(fd, start, count, offset)
            })
            Issue.record("Expected the partial write failure")
        } catch FileError.writeRestored {}
        #expect(attempts == 3)
        #expect(try stamp(sourceURL).isSameObject(as: before))
        #expect(try Data(contentsOf: sourceURL) == bytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: originalDirectory.path) == ["fixture.csv"])
    }

    @Test func aConcurrentTailEditAfterAShortWritePreventsFurtherOverwrites() throws {
        let bytes = Data("a,bcd".utf8)
        let competingTail = Data("XY".utf8)
        try bytes.write(to: sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        var writes = 0
        do {
            _ = try document.prepareForExcel(selection: 0, cache: unavailableCache, write: { fd, start, _, offset in
                writes += 1
                let result = pwrite(fd, start, 2, offset)
                if writes == 1 {
                    let editor = open(sourceURL.path, O_WRONLY)
                    if editor >= 0 {
                        let count = competingTail.withUnsafeBytes { pwrite(editor, $0.baseAddress, $0.count, 3) }
                        #expect(count == 2)
                        close(editor)
                    } else {
                        Issue.record("Could not open the simulated editor")
                    }
                }
                return result
            })
            Issue.record("Expected the short-write conflict")
        } catch FileError.recoveryRequired(.verified(let path)) {
            #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == bytes)
        }
        #expect(writes == 1)
        #expect(try Data(contentsOf: sourceURL) == Data(CSVEncoding.utf8BOM.prefix(2)) + Data("bXY".utf8))
    }

    @Test func syncFailureAfterShrinkingRestoresAllOriginalBytes() throws {
        let bytes = Data([0xFF, 0xFE, 0x61, 0x00, 0x2C, 0x00, 0x62, 0x00, 0x0A, 0x00])
        try bytes.write(to: sourceURL)
        let before = try stamp(sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        var sourceSyncs = 0
        do {
            _ = try document.prepareForExcel(selection: 0, cache: unavailableCache, sync: { fd in
                if try FileStamp(fd).isSameObject(as: before) {
                    sourceSyncs += 1
                    if sourceSyncs == 1 {
                        #expect(try Data(contentsOf: sourceURL) == CSVEncoding.utf8WithBOM("a,b\n"))
                        throw FileError.system("Fixture source sync", EIO)
                    }
                }
                try synchronize(fd)
            }, write: pwrite)
            Issue.record("Expected the source sync failure")
        } catch FileError.writeRestored {}
        #expect(sourceSyncs == 2)
        #expect(try stamp(sourceURL).isSameObject(as: before))
        #expect(try Data(contentsOf: sourceURL) == bytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: originalDirectory.path) == ["fixture.csv"])
    }

    @Test(arguments: [false, true])
    func concurrentEditorKeepsItsBytesAndLeavesARecoveryBackup(replacePath: Bool) throws {
        let bytes = Data("a,b".utf8)
        let latest = Data("independent,edit".utf8)
        try bytes.write(to: sourceURL)
        let before = try stamp(sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        do {
            _ = try document.prepareForExcel(selection: 0, cache: unavailableCache, sync: { fd in
                if try FileStamp(fd).isSameObject(as: before) {
                    try latest.write(to: sourceURL, options: replacePath ? .atomic : [])
                }
                try synchronize(fd)
            }, write: pwrite)
            Issue.record("Expected a reported concurrent edit")
        } catch FileError.recoveryRequired(.verified(let path)) {
            let backup = URL(fileURLWithPath: path)
            #expect(backup.standardizedFileURL == (try backupURL()).standardizedFileURL)
            #expect(try Data(contentsOf: backup) == bytes)
        }
        #expect(try Data(contentsOf: sourceURL) == latest)
    }

    @Test func substitutedBackupIsNeverUsedOrDeleted() throws {
        let bytes = Data("a,b".utf8)
        let unrelated = Data("unrelated,file".utf8)
        let moved = originalDirectory.appendingPathComponent("moved.bak")
        try bytes.write(to: sourceURL)
        let before = try stamp(sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        do {
            _ = try document.prepareForExcel(selection: 0, cache: unavailableCache, sync: { fd in
                if try FileStamp(fd).isSameObject(as: before) {
                    let backup = try backupURL()
                    try FileManager.default.moveItem(at: backup, to: moved)
                    try unrelated.write(to: backup)
                    throw FileError.system("Fixture source sync", EIO)
                }
                try synchronize(fd)
            }, write: pwrite)
            Issue.record("Expected a reported recovery backup")
        } catch FileError.recoveryRequired(.verified(let path)) {
            #expect(URL(fileURLWithPath: path).standardizedFileURL == moved.standardizedFileURL)
        }
        #expect(try Data(contentsOf: moved) == bytes)
        #expect(try Data(contentsOf: backupURL()) == unrelated)
        #expect(try Data(contentsOf: sourceURL) == Data(CSVEncoding.utf8BOM) + bytes)
    }

    private func backupURL() throws -> URL {
        let folders = try FileManager.default.contentsOfDirectory(atPath: originalDirectory.path)
        let name = try #require(folders.first { $0.hasPrefix(".open-csv-in-excel-") })
        return originalDirectory.appendingPathComponent(name).appendingPathComponent("original.csv.bak")
    }

    @Test @MainActor func successfulHandoffOnlyReportsFallbackAndFailedHandoffTracksConvertedOriginals() async throws {
        let bytes = Data("a,b".utf8)
        try bytes.write(to: sourceURL)
        let original = try CSVFiles.inspect(sourceURL)
        let converted = try #require(try original.prepareForExcel(selection: 0, cache: unavailableCache))
        let originalDelivery = CSVExcelHandoff.Delivery(sourceIdentity: original.identity, original: sourceURL,
                                                       destination: try converted.validatedURL(), target: converted)
        let readOnlyURL = originalDirectory.appendingPathComponent("readonly.csv")
        try bytes.write(to: readOnlyURL)
        try #require(chmod(readOnlyURL.path, 0o444) == 0)
        let readOnly = try CSVFiles.inspect(readOnlyURL)
        let copy = try #require(try readOnly.prepareForExcel(selection: 0) { try CSVCache(root: cacheURL) })
        let copyDestination = try copy.validatedURL()
        let copyDelivery = CSVExcelHandoff.Delivery(sourceIdentity: readOnly.identity, original: readOnlyURL,
                                                   destination: copyDestination, target: copy)

        let handoff = CSVExcelHandoff([originalDelivery, copyDelivery])
        struct ExcelRejected: Error {}
        var noticedCopies: [URL] = []
        await #expect(throws: ExcelRejected.self) {
            noticedCopies = try await handoff.open { _ in throw ExcelRejected() }
        }
        #expect(noticedCopies.isEmpty)
        #expect(handoff.convertedOriginals == [sourceURL])
        #expect(try Data(contentsOf: sourceURL) == Data(CSVEncoding.utf8BOM) + bytes)

        noticedCopies = try await handoff.open { destinations in
            #expect(destinations == [sourceURL.standardizedFileURL, copyDestination])
        }
        #expect(noticedCopies == [readOnlyURL])
    }

    @Test func cancelledSelectionCanBeRetriedInANewBatch() throws {
        try Data([0xD6, 0xD0, 0xCE, 0xC4]).write(to: sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        try #require(document.candidates.count > 1)
        var requests = CSVOpenRequests()
        requests.beginBatch()
        let firstPath = requests.attempt(sourceURL)
        let firstFile = requests.attempt(document.identity)
        #expect(firstPath && firstFile)
        #expect(try document.prepareForExcel(selection: nil, cache: unavailableCache) == nil)
        let repeatedPath = requests.attempt(sourceURL)
        let repeatedFile = requests.attempt(document.identity)
        #expect(!repeatedPath && !repeatedFile)

        requests.beginBatch()
        let retriedPath = requests.attempt(sourceURL)
        let retriedFile = requests.attempt(document.identity)
        #expect(retriedPath && retriedFile)
        let target = try #require(try document.prepareForExcel(selection: 0, cache: unavailableCache))
        requests.recordCompleted(.init(sourceIdentity: document.identity, original: sourceURL,
                                       destination: try target.validatedURL(), target: target))
        requests.beginBatch()
        let completedPath = requests.attempt(sourceURL)
        let completedFile = requests.attempt(document.identity)
        let replacedFile = requests.attempt(try CSVFiles.inspect(sourceURL).identity)
        #expect(!completedPath && !completedFile && !replacedFile)
    }

    private func addACL(_ permissions: String) throws {
        let process = try Process.run(URL(fileURLWithPath: "/bin/chmod"),
                                      arguments: ["+a", "\(NSUserName()) allow \(permissions)", sourceURL.path])
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }

    private func stamp(_ url: URL) throws -> FileStamp {
        try #require(revision(at: AT_FDCWD, name: url.path))
    }

    private func attribute(_ name: String, at url: URL) throws -> Data {
        let size = getxattr(url.path, name, nil, 0, 0, 0)
        try #require(size >= 0)
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, $0.count, 0, 0) }
        try #require(read == size)
        return data
    }

    private struct UnavailableCache: Error {}

    private func unavailableCache() throws -> CSVCache {
        throw UnavailableCache()
    }
}
