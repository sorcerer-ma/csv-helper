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
        #expect(try stamp(sourceURL).inode != before.inode)
        #expect(try FileManager.default.contentsOfDirectory(atPath: originalDirectory.path) == ["fixture.csv"])
    }

    @Test func selectedLegacyDecodingsAndBothUTF16ByteOrdersReplaceTheOriginal() throws {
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

    @Test func replacementPreservesPermissionsOwnershipDatesACLAndExtendedAttributes() throws {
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
        #expect(after.birth == before.birth && after.modified == before.modified)
        #expect(after.accessed == before.accessed)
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

    @Test func atomicIOFailureDoesNotUseCacheOrDamageOriginal() throws {
        let bytes = Data("a,b".utf8)
        try bytes.write(to: sourceURL)
        let original = try stamp(sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        var attemptedExchange = false
        #expect(throws: FileError.self) {
            try document.prepareForExcel(selection: 0, cache: unavailableCache) { _, _, _ in
                attemptedExchange = true
                errno = EIO
                return -1
            }
        }
        #expect(attemptedExchange)
        #expect(try stamp(sourceURL).matchesAfterReading(original))
        #expect(try Data(contentsOf: sourceURL) == bytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: originalDirectory.path) == ["fixture.csv"])
    }

    @Test func editAtTheAtomicExchangeBoundaryRollsBackAndPreservesTheConcurrentEdit() throws {
        try Data("a,b".utf8).write(to: sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        let edited = Data("race,edited".utf8)
        #expect(throws: FileError.self) {
            try document.prepareForExcel(selection: 0, cache: unavailableCache) { fd, stage, name in
                let concurrent = openat(fd, name, O_WRONLY | O_TRUNC | O_NOFOLLOW | O_CLOEXEC)
                guard concurrent >= 0 else { Issue.record("Could not open synthetic source"); return -1 }
                defer { close(concurrent) }
                do { try writeBytes(edited, to: concurrent) }
                catch { Issue.record(error); errno = EIO; return -1 }
                return renameatx_np(fd, stage, fd, name, UInt32(RENAME_SWAP | RENAME_NOFOLLOW_ANY))
            }
        }
        #expect(try Data(contentsOf: sourceURL) == edited)
        #expect(try FileManager.default.contentsOfDirectory(atPath: originalDirectory.path) == ["fixture.csv"])
    }

    @Test(arguments: [false, true])
    func atomicSaveAtTheExchangeBoundaryPreservesTheUnverifiedEdit(renameParent: Bool) throws {
        let bytes = Data("a,b".utf8)
        let edited = Data("race,edited".utf8)
        try bytes.write(to: sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        let originalInode = try stamp(sourceURL).inode
        let actualDirectory = renameParent ? directory.appendingPathComponent("renamed") : originalDirectory
        let actualSource = actualDirectory.appendingPathComponent(sourceURL.lastPathComponent)
        var expectedCandidate: URL?
        var editedInode: UInt64?
        var reportedCandidate: String?
        do {
            _ = try document.prepareForExcel(selection: 0, cache: unavailableCache) { fd, stage, name in
                do {
                    try edited.write(to: self.sourceURL, options: .atomic)
                    editedInode = try self.stamp(self.sourceURL).inode
                    guard renameatx_np(fd, stage, fd, name, UInt32(RENAME_SWAP | RENAME_NOFOLLOW_ANY)) == 0 else {
                        Issue.record("Synthetic exchange failed")
                        return -1
                    }
                    expectedCandidate = actualDirectory.appendingPathComponent(stage)
                    if renameParent {
                        try FileManager.default.moveItem(at: self.originalDirectory, to: actualDirectory)
                    }
                } catch {
                    Issue.record(error)
                    errno = EIO
                    return -1
                }
                return 0
            }
            Issue.record("Unexpected Excel handoff for an unverified exchange")
        } catch let error as FileError {
            guard case let .recoveryRequired(.unverified(path)) = error else {
                Issue.record("Expected an unverified recovery location, got \(error)")
                return
            }
            reportedCandidate = path
            #expect(error.localizedDescription.contains(path))
            #expect(error.localizedDescription.contains("The contents at the original path may have changed."))
            #expect(error.localizedDescription.contains("Do not save that file again"))
            #expect(error.localizedDescription.contains("Its identity and contents could not be verified."))
        }

        let candidate = try #require(expectedCandidate)
        let reported = try #require(reportedCandidate)
        let latestInode = try #require(editedInode)
        #expect(latestInode != originalInode)
        #expect(URL(fileURLWithPath: reported).standardizedFileURL == candidate.standardizedFileURL)
        #expect(try stamp(candidate).inode == latestInode)
        #expect(try Data(contentsOf: candidate) == edited)
        #expect(try Data(contentsOf: actualSource) == Data(CSVEncoding.utf8BOM) + bytes)
    }

    @Test(arguments: ["com.apple.quarantine", "org.open-csv-in-excel.test"])
    func lateExtendedAttributeChangesSurviveRollback(name: String) throws {
        let original = Data("name,value".utf8)
        try original.write(to: sourceURL)
        let concurrent = open(sourceURL.path, O_RDONLY)
        try #require(concurrent >= 0)
        defer { close(concurrent) }
        if name != quarantineAttribute {
            try setExtendedAttribute(name, value: Data("old".utf8), on: concurrent)
        }
        let update = name == quarantineAttribute
            ? Data("0081;67483965;TestFixture;56C32E76-0A60-4B53-ADF5-486380F56117".utf8)
            : Data("concurrent metadata".utf8)

        try performConflictingExchange { _, _, _ in
            try setExtendedAttribute(name, value: update, on: concurrent)
        }
        #expect(try attribute(name, at: sourceURL) == update)
        #expect(try Data(contentsOf: sourceURL) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: originalDirectory.path) == ["fixture.csv"])
    }

    @Test func lateACLChangeSurvivesRollback() throws {
        let original = Data("name,value".utf8)
        try original.write(to: sourceURL)
        try performConflictingExchange { _, _, _ in try self.addACL("readattr,readextattr") }
        let fd = open(sourceURL.path, O_RDONLY)
        try #require(fd >= 0)
        defer { close(fd) }
        let acl = try #require(acl_get_fd_np(fd, ACL_TYPE_EXTENDED))
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        let aclText = try #require(acl_to_text(acl, nil))
        defer { acl_free(aclText) }
        #expect(String(cString: aclText).contains("readattr"))
        #expect(try Data(contentsOf: sourceURL) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: originalDirectory.path) == ["fixture.csv"])
    }

    @Test func substitutedDisplacedNameIsNeverRestoredOrDeleted() throws {
        let bytes = Data("a,b".utf8)
        let outsider = Data("unrelated payload".utf8)
        try bytes.write(to: sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        let moved = originalDirectory.appendingPathComponent("moved-away")
        var unknown: URL?
        var recovery: String?
        do {
            _ = try document.prepareForExcel(selection: 0, cache: unavailableCache) { fd, stage, name in
                guard renameatx_np(fd, stage, fd, name, UInt32(RENAME_SWAP | RENAME_NOFOLLOW_ANY)) == 0 else {
                    Issue.record("Synthetic exchange failed")
                    return -1
                }
                do {
                    let path = self.originalDirectory.appendingPathComponent(stage)
                    try FileManager.default.moveItem(at: path, to: moved)
                    try outsider.write(to: path)
                    unknown = path
                } catch { Issue.record(error) }
                return 0
            }
            Issue.record("Expected unsafe recovery to be reported")
        } catch let error as FileError {
            guard case let .recoveryRequired(.verified(path)) = error else {
                Issue.record("Expected the verified original location, got \(error)")
                return
            }
            recovery = path
            let unrelated = try #require(unknown)
            #expect(!error.localizedDescription.contains(unrelated.path))
            #expect(!error.localizedDescription.contains("Inspect this hidden file manually."))
        }
        let reported = try #require(recovery)
        #expect(URL(fileURLWithPath: reported).standardizedFileURL == moved.standardizedFileURL)
        #expect(try Data(contentsOf: moved) == bytes)
        #expect(try Data(contentsOf: #require(unknown)) == outsider)
        #expect(try Data(contentsOf: sourceURL) == Data(CSVEncoding.utf8BOM) + bytes)
    }

    @Test func recoveryAfterParentRenameReportsVerifiedCurrentPath() throws {
        let bytes = Data("a,b".utf8)
        let edited = Data("published,edited".utf8)
        try bytes.write(to: sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        let renamed = directory.appendingPathComponent("renamed")
        let renamedSource = renamed.appendingPathComponent(sourceURL.lastPathComponent)
        var expectedRecovery: URL?
        var recovery: String?
        do {
            _ = try document.prepareForExcel(selection: 0, cache: unavailableCache) { fd, stage, name in
                guard renameatx_np(fd, stage, fd, name, UInt32(RENAME_SWAP | RENAME_NOFOLLOW_ANY)) == 0 else {
                    Issue.record("Synthetic exchange failed")
                    return -1
                }
                do {
                    try FileManager.default.moveItem(at: self.originalDirectory, to: renamed)
                    try edited.write(to: renamedSource)
                    expectedRecovery = renamed.appendingPathComponent(stage)
                } catch { Issue.record(error) }
                return 0
            }
            Issue.record("Expected rollback to refuse replacing the edited file")
        } catch FileError.recoveryRequired(.verified(let path)) {
            recovery = path
        }
        let location = try #require(recovery)
        let expected = try #require(expectedRecovery)
        #expect(URL(fileURLWithPath: location).standardizedFileURL == expected.standardizedFileURL)
        #expect(try Data(contentsOf: URL(fileURLWithPath: location)) == bytes)
        #expect(try Data(contentsOf: renamedSource) == edited)
    }

    @Test func missingDisplacedInodeDoesNotProduceARecoveryPath() throws {
        try Data("a,b".utf8).write(to: sourceURL)
        let document = try CSVFiles.inspect(sourceURL)
        do {
            _ = try document.prepareForExcel(selection: 0, cache: unavailableCache) { fd, stage, name in
                guard renameatx_np(fd, stage, fd, name, UInt32(RENAME_SWAP | RENAME_NOFOLLOW_ANY)) == 0 else {
                    Issue.record("Synthetic exchange failed")
                    return -1
                }
                #expect(unlinkat(fd, stage, 0) == 0)
                return 0
            }
            Issue.record("Expected to be told that the original location could not be verified")
        } catch let error as FileError {
            guard case .recoveryRequired(.unavailable) = error else {
                Issue.record("Expected no recovery location, got \(error)")
                return
            }
            #expect(error.localizedDescription.contains("no hidden file could be located for inspection"))
        }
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

    private func performConflictingExchange(_ update: (Int32, String, String) throws -> Void) throws {
        let document = try CSVFiles.inspect(sourceURL)
        var didExchange = false
        #expect(throws: FileError.self) {
            try document.prepareForExcel(selection: 0, cache: unavailableCache) { fd, stage, name in
                do { try update(fd, stage, name) }
                catch { Issue.record(error); errno = EIO; return -1 }
                let result = renameatx_np(fd, stage, fd, name, UInt32(RENAME_SWAP | RENAME_NOFOLLOW_ANY))
                didExchange = result == 0
                return result
            }
        }
        #expect(didExchange)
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
