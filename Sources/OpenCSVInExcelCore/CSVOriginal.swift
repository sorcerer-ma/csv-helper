import CryptoKit
import Darwin
import Foundation
import OpenCSVInExcelDarwin
import OSLog

extension CSVFiles {
    public struct Identity: Hashable, Sendable {
        fileprivate let device: Int32
        fileprivate let inode: UInt64

        fileprivate init(_ stamp: FileStamp) {
            device = stamp.device
            inode = stamp.inode
        }
    }

    public struct Document: Sendable {
        public let url: URL
        public let candidates: [CSVEncoding.Candidate]
        public var identity: Identity { Identity(file) }

        fileprivate let bytes: Data
        fileprivate let file: FileStamp
        fileprivate let parent: FileStamp
        fileprivate let metadata: SourceMetadata?

        public func prepareForExcel(
            selection: Int?, confirmExcelAvailable: () throws -> Void = {}, cache: () throws -> CSVCache
        ) throws -> OpenTarget? {
            try prepareForExcel(selection: selection, confirmExcelAvailable: confirmExcelAvailable,
                                cache: cache, write: Darwin.pwrite)
        }

        // Inject the write and sync boundaries for failure and concurrent-edit tests.
        func prepareForExcel(
            selection: Int?, confirmExcelAvailable: () throws -> Void = {},
            cache: () throws -> CSVCache, sync: (Int32) throws -> Void = synchronize,
            readMetadata: (Int32) throws -> SourceMetadata = SourceMetadata.init,
            openForWriting: (Int32, String) -> Int32 = { openat($0, $1, readFlags | O_RDWR) },
            write: (Int32, UnsafeRawPointer, Int, off_t) -> Int
        ) throws -> OpenTarget? {
            guard let selection else { return nil }
            guard candidates.indices.contains(selection) else { throw FileError.invalidSelection }
            try confirmExcelAvailable()
            let name = url.lastPathComponent
            let directory = try openParent(of: url)
            defer { close(directory) }
            let source = openat(directory, name, readFlags)
            guard source >= 0 else { throw FileError.system("Reopen CSV", errno) }
            defer { close(source) }
            if bytes.starts(with: CSVEncoding.utf8BOM) {
                let current = try unchangedSource(directory: directory, source: source)
                return .original(Original(url: url, file: current, parent: parent, source: source,
                                          bytes: bytes, wasConverted: false))
            }
            _ = try currentSource(directory: directory, source: source, stage: .prepare)

            let text = candidates[selection].text
            let converted = text.utf8.elementsEqual(bytes)
                ? Data(CSVEncoding.utf8BOM) + bytes
                : CSVEncoding.utf8WithBOM(text)
            let writable = try canWrite(file, in: directory, at: name, mode: W_OK)
                && canWrite(FileStamp(directory), in: directory, at: ".", mode: W_OK | X_OK)
            if writable {
                guard file.links == 1 else { throw FileError.linkedSource }
                let beforeOpen = try unchangedSource(directory: directory, source: source)
                let beforeOpenMetadata = metadata == nil ? nil : (try? readMetadata(source))
                guard beforeOpen.matchesAfterReading(try currentSource(directory: directory, source: source,
                                                                       stage: .prepare)) else {
                    throw sourceChanged(.prepare, "unstable-revision")
                }
                let writableSource = openForWriting(directory, name)
                if writableSource >= 0 {
                    defer { close(writableSource) }
                    let afterOpen = try currentSource(directory: directory, source: writableSource,
                                                      stage: .writablePreflight)
                    return .original(try writeBack(
                        converted, directory: directory, source: writableSource,
                        opening: (beforeOpen, beforeOpenMetadata, afterOpen),
                        confirmExcelAvailable: confirmExcelAvailable, sync: sync, readMetadata: readMetadata, write: write
                    ))
                }
                let failure = errno
                guard isWritePermissionError(failure) else { throw FileError.system("Open CSV for writing", failure) }
            }

            let copySource = try unchangedSource(directory: directory, source: source)
            let quarantine = try extendedAttribute(quarantineAttribute, on: source)
            guard copySource.matchesAfterReading(try currentSource(directory: directory, source: source,
                                                                   stage: .prepare)) else {
                throw sourceChanged(.prepare, "unstable-revision")
            }
            try confirmExcelAvailable()
            let prepared = try cache().makeCopy(bytes: converted, originalName: name, quarantine: quarantine)
            _ = try unchangedSource(directory: directory, source: source)
            return .copy(try prepared.markHandedOff())
        }

        private func unchangedSource(directory: Int32, source: Int32, stage: SourceCheckStage = .prepare) throws -> FileStamp {
            try verifiedSourceRevision(file: file, metadata: metadata, parent: parent, url: url,
                                       directory: directory, source: source, stage: stage) {
                try readFromStart(source, limit: bytes.count, stage: stage) == bytes
            }
        }

        private func currentSource(directory: Int32, source: Int32, stage: SourceCheckStage) throws -> FileStamp {
            try sourceRevision(file: file, parent: parent, url: url, directory: directory, source: source, stage: stage)
        }

        private func writeBack(
            _ converted: Data, directory: Int32, source: Int32,
            opening: (before: FileStamp, metadata: SourceMetadata?, after: FileStamp),
            confirmExcelAvailable: () throws -> Void, sync: (Int32) throws -> Void, readMetadata: (Int32) throws -> SourceMetadata,
            write: (Int32, UnsafeRawPointer, Int, off_t) -> Int
        ) throws -> Original {
            guard flock(source, LOCK_EX | LOCK_NB) == 0 else {
                throw FileError.system("Lock original CSV", errno)
            }
            // Release now even if a just-forked process still has the descriptor before exec.
            defer { _ = flock(source, LOCK_UN) }
            var openedMetadata = opening.metadata
            var stamp = try verifiedSourceRevision(
                file: opening.before, metadata: opening.metadata, parent: parent, url: url, directory: directory,
                source: source, stage: .writablePreflight, acceptProvenanceSnapshot: { openedMetadata = $0 },
                readMetadata: readMetadata
            ) {
                try readFromStart(source, limit: bytes.count, stage: .writablePreflight) == bytes
            }
            guard opening.after.matchesAfterReading(stamp) else {
                throw sourceChanged(.writablePreflight, "revision-changed-after-open")
            }
            let openedStamp = stamp
            guard try readFromStart(source, limit: bytes.count, stage: .writablePreflight) == bytes else {
                throw sourceChanged(.writablePreflight, "contents")
            }
            guard stamp.matchesAfterReading(try currentSource(directory: directory, source: source,
                                                              stage: .writablePreflight)) else {
                throw sourceChanged(.writablePreflight, "unstable-revision")
            }

            let folderName = ".open-csv-in-excel-\(UUID().uuidString)"
            let backupName = "original.csv.bak"
            guard mkdirat(directory, folderName, 0o700) == 0 else {
                throw FileError.system("Create CSV backup directory", errno)
            }
            let folder = openat(directory, folderName, directoryFlags)
            guard folder >= 0 else { throw FileError.system("Open CSV backup directory", errno) }
            defer { close(folder) }
            let folderStamp = try FileStamp(folder)
            var keepBackup = false
            defer {
                if !keepBackup, let visible = revision(at: directory, name: folderName),
                   folderStamp.isSameObject(as: visible) {
                    _ = unlinkat(directory, folderName, AT_REMOVEDIR)
                }
            }
            guard folderStamp.isPrivateDirectory else { throw FileError.unsafeBackup }
            try requireNoBackupACL(folder)

            let backup = openat(folder, backupName, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard backup >= 0 else { throw FileError.system("Create CSV backup", errno) }
            defer { close(backup) }
            let created = try FileStamp(backup)
            var cleanupStamp = created
            defer {
                if !keepBackup, let visible = revision(at: folder, name: backupName),
                   cleanupStamp.matchesAfterReading(visible), visible.links == 1 {
                    _ = unlinkat(folder, backupName, 0)
                }
            }
            guard created.isPrivateFile else { throw FileError.unsafeBackup }
            try requireNoBackupACL(backup)
            do {
                try writeBytes(bytes, to: backup)
            } catch {
                // A failed backup write may leave a partial file. Only remove our held inode.
                if let partial = try? FileStamp(backup) { cleanupStamp = partial }
                throw error
            }
            cleanupStamp = try FileStamp(backup)
            try sync(backup)
            try sync(folder)
            try sync(directory)
            let saved = try FileStamp(backup)

            func verifiedBackup() throws -> Data {
                guard let visibleFolder = revision(at: directory, name: folderName),
                      visibleFolder.isPrivateDirectory, folderStamp.isSameObject(as: visibleFolder),
                      let visibleBackup = revision(at: folder, name: backupName),
                      visibleBackup.isPrivateFile, saved.matchesAfterReading(visibleBackup) else {
                    throw FileError.unsafeBackup
                }
                try requireNoBackupACL(folder)
                try requireNoBackupACL(backup)
                let contents = try readFromStart(backup, limit: bytes.count)
                guard contents == bytes, saved.matchesAfterReading(try FileStamp(backup)) else {
                    throw FileError.unsafeBackup
                }
                return contents
            }

            var prefixCount = 0
            var length = bytes.count
            var attemptedWrite = false

            func current(_ stage: SourceCheckStage = .write) throws {
                guard stamp.matchesAfterReading(try currentSource(directory: directory, source: source, stage: stage)) else {
                    throw sourceChanged(stage, "unstable-revision")
                }
            }

            func verify(_ expected: Data, stage: SourceCheckStage = .write) throws {
                try current(stage)
                guard try readFromStart(source, limit: expected.count, stage: stage) == expected else {
                    throw sourceChanged(stage, "contents")
                }
                try current(stage)
            }

            // The only revisions eligible for rollback are the exact prefix we wrote and the untouched tail.
            func expectedContents(_ data: Data, replacing previous: Data) -> Data {
                data.prefix(prefixCount) + previous.dropFirst(prefixCount).prefix(length - prefixCount)
            }

            func observeWrite() throws {
                let next = try currentSource(directory: directory, source: source, stage: .write)
                guard next.size == length else { throw sourceChanged(.write, "size") }
                stamp = next
            }

            func overwrite(_ data: Data, replacing previous: Data) throws {
                prefixCount = 0
                try data.withUnsafeBytes { buffer in
                    guard let start = buffer.baseAddress else { return }
                    while prefixCount < buffer.count {
                        try current()
                        attemptedWrite = true
                        let count = write(source, start + prefixCount, buffer.count - prefixCount, off_t(prefixCount))
                        if count < 0 && errno == EINTR { continue }
                        guard count > 0, count <= buffer.count - prefixCount else {
                            throw FileError.system("Write original CSV", count < 0 ? errno : EIO)
                        }
                        prefixCount += count
                        length = max(length, prefixCount)
                        try observeWrite()
                        if prefixCount < buffer.count {
                            try verify(expectedContents(data, replacing: previous))
                        }
                    }
                }
                if length != data.count {
                    try verify(expectedContents(data, replacing: previous))
                    attemptedWrite = true
                    guard ftruncate(source, off_t(data.count)) == 0 else {
                        throw FileError.system("Resize original CSV", errno)
                    }
                    length = data.count
                    try observeWrite()
                }
                try sync(source)
                try verify(data)
            }

            try confirmExcelAvailable()
            _ = try verifiedBackup()
            stamp = try verifiedSourceRevision(
                file: openedStamp, metadata: openedMetadata, parent: parent, url: url, directory: directory,
                source: source, stage: .beforeWrite, readMetadata: readMetadata
            ) {
                try readFromStart(source, limit: bytes.count, stage: .beforeWrite) == bytes
            }
            try verify(bytes, stage: .beforeWrite)
            let beforeWriting = stamp
            do {
                try overwrite(converted, replacing: bytes)
            } catch {
                guard attemptedWrite else { throw error }
                keepBackup = true
                do {
                    let partial = expectedContents(converted, replacing: bytes)
                    let original = try verifiedBackup()
                    try verify(partial, stage: .recovery)
                    if partial != bytes || !stamp.matchesAfterReading(beforeWriting) {
                        try overwrite(original, replacing: partial)
                    }
                    keepBackup = false
                } catch {
                    // Only advertise the held, still-verified backup, even if its containing folder was renamed.
                    let recoveryPath = verifiedBackupPath(backup, matching: saved, bytes: bytes)
                    throw FileError.recoveryRequired(recoveryPath.map(FileError.RecoveryLocation.verified) ?? .unavailable)
                }
                throw FileError.writeRestored(error.localizedDescription)
            }
            return Original(url: url, file: stamp, parent: parent, source: source,
                            bytes: converted, wasConverted: true)
        }
    }

    public enum OpenTarget: Sendable {
        case original(Original)
        case copy(CSVCache.Handoff)

        public var wasConvertedInPlace: Bool {
            if case let .original(original) = self { return original.wasConverted }
            return false
        }

        public func validatedURL() throws -> URL {
            switch self {
            case let .original(original): return try original.validatedURL()
            case let .copy(copy): return try copy.validatedURL()
            }
        }
    }

    public struct Original: Sendable {
        fileprivate let url: URL
        fileprivate let file: FileStamp
        fileprivate let parent: FileStamp
        private let metadata: SourceMetadata?
        private let digest: Data?

        public let wasConverted: Bool
        public var identity: Identity { Identity(file) }

        fileprivate init(url: URL, file: FileStamp, parent: FileStamp, source: Int32, bytes: Data,
                         wasConverted: Bool) {
            self.url = url
            self.file = file
            self.parent = parent
            self.wasConverted = wasConverted
            if let snapshot = try? SourceMetadata(source), let held = try? FileStamp(source),
               file.matchesAfterReading(held) {
                metadata = snapshot
                // Keep a compact fingerprint for batched handoffs, which need not retain each converted CSV.
                digest = Data(SHA256.hash(data: bytes))
            } else {
                metadata = nil
                digest = nil
            }
        }

        public func validatedURL() throws -> URL {
            guard parent.matchesParent(of: url),
                  let current = revision(at: AT_FDCWD, name: url.path), current.isRegular,
                  file.isSameObject(as: current) else {
                throw sourceChanged(.handoff, "path-or-identity")
            }
            if file.matchesAfterReading(current) { return url }
            guard file.size == current.size, file.modified == current.modified else {
                throw sourceChanged(.handoff, "size-or-mtime")
            }
            guard let digest else { throw sourceChanged(.handoff, "snapshot-unavailable") }
            let directory = try openParent(of: url)
            defer { close(directory) }
            let source = openat(directory, url.lastPathComponent, readFlags)
            guard source >= 0 else { throw sourceChanged(.handoff, "source-unavailable") }
            defer { close(source) }
            _ = try verifiedSourceRevision(file: file, metadata: metadata, parent: parent, url: url,
                                           directory: directory, source: source, stage: .handoff) {
                Data(SHA256.hash(data: try readFromStart(source, limit: Int(file.size), stage: .handoff))) == digest
            }
            return url
        }
    }

    public static func inspect(_ selection: URL) throws -> Document {
        try inspect(selection, readMetadata: SourceMetadata.init)
    }

    static func inspect(_ selection: URL, readMetadata: (Int32) throws -> SourceMetadata) throws -> Document {
        guard selection.isFileURL, isCSVName(selection.lastPathComponent) else { throw FileError.notCSV }
        let url = selection.standardizedFileURL
        let directory = try openParent(of: url)
        defer { close(directory) }
        let parent = try FileStamp(directory)
        let source = openat(directory, url.lastPathComponent, readFlags)
        guard source >= 0 else { throw FileError.system("Open CSV", errno) }
        defer { close(source) }
        let file = try FileStamp(source)
        guard file.isRegular else { throw FileError.notRegular }
        // If the filesystem cannot provide a complete snapshot, retain strict ctime checking.
        let metadata = try? readMetadata(source)
        let bytes: Data
        do {
            bytes = try readBytes(source, limit: Int(file.size), limitError: .sourceChanged)
        } catch FileError.sourceChanged {
            throw sourceChanged(.inspect, "size")
        }
        guard Int64(bytes.count) == file.size, file.matchesAfterReading(try FileStamp(source)),
              parent.matchesParent(of: url),
              let visible = revision(at: directory, name: url.lastPathComponent),
              file.matchesAfterReading(visible) else { throw sourceChanged(.inspect, "unstable-revision") }
        return Document(url: url, candidates: try CSVEncoding.candidates(for: bytes),
                        bytes: bytes, file: file, parent: parent, metadata: metadata)
    }
}

private enum SourceCheckStage: String {
    case inspect, prepare, writablePreflight, beforeWrite, write, recovery, handoff
}

private let sourceCheckLog = Logger(subsystem: "com.sorcerer-ma.csv-helper", category: "SourceValidation")

private func sourceChanged(_ stage: SourceCheckStage, _ category: String) -> FileError {
    sourceCheckLog.notice("sourceChanged stage=\(stage.rawValue, privacy: .public) category=\(category, privacy: .public)")
    return .sourceChanged
}

private func sourceRevision(file: FileStamp, parent: FileStamp, url: URL,
                            directory: Int32, source: Int32, stage: SourceCheckStage) throws -> FileStamp {
    let held = try FileStamp(source)
    guard file.isSameObject(as: held), held.isRegular, held.links == file.links,
          held.owner == file.owner, held.group == file.group, held.mode == file.mode, held.flags == file.flags,
          parent.matchesParent(of: url), parent.isSameObject(as: try FileStamp(directory)),
          let visible = revision(at: directory, name: url.lastPathComponent),
          held.matchesAfterReading(visible), visible.links == held.links else {
        throw sourceChanged(stage, "path-identity-or-permissions")
    }
    return held
}

private func verifiedSourceRevision(
    file: FileStamp, metadata: SourceMetadata?, parent: FileStamp, url: URL, directory: Int32, source: Int32,
    stage: SourceCheckStage, acceptProvenanceSnapshot: ((SourceMetadata) -> Void)? = nil,
    readMetadata: (Int32) throws -> SourceMetadata = SourceMetadata.init,
    contentsMatch: () throws -> Bool
) throws -> FileStamp {
    let current = try sourceRevision(file: file, parent: parent, url: url, directory: directory,
                                     source: source, stage: stage)
    if file.matchesAfterReading(current) { return current }

    guard current.size == file.size, current.modified == file.modified else {
        throw sourceChanged(stage, "size-or-mtime")
    }
    guard let metadata, let observed = try? readMetadata(source) else {
        throw sourceChanged(stage, "snapshot-unavailable")
    }
    // An identical metadata rewrite can advance ctime. Compare the whole snapshot before accepting it.
    let ordinaryMatch = observed == metadata || observed.isLastUsedUpdate(from: metadata)
    let refreshingProvenance = !ordinaryMatch && acceptProvenanceSnapshot != nil
        && observed.isAPFSProvenanceUpdate(from: metadata, source: source)
    guard ordinaryMatch || refreshingProvenance else { throw sourceChanged(stage, "attributes-or-acl") }
    guard try contentsMatch() else { throw sourceChanged(stage, "contents") }
    guard current.matchesAfterReading(try sourceRevision(file: file, parent: parent, url: url,
                                                         directory: directory, source: source, stage: stage)) else {
        throw sourceChanged(stage, "unstable-revision")
    }
    if refreshingProvenance {
        guard let confirmed = try? readMetadata(source), observed == confirmed,
              current.matchesAfterReading(try sourceRevision(file: file, parent: parent, url: url,
                                                             directory: directory, source: source, stage: stage)) else {
            throw sourceChanged(stage, "unstable-provenance")
        }
        acceptProvenanceSnapshot?(confirmed)
    }
    return current
}

struct SourceMetadata: Equatable, Sendable {
    let lastUsed: Data?
    let attributes: [Data: Data]
    let acl: String?

    init(lastUsed: Data?, attributes: [Data: Data], acl: String?) {
        self.lastUsed = lastUsed
        self.attributes = attributes
        self.acl = acl
    }

    func isAPFSProvenanceUpdate(from previous: Self, source: Int32) -> Bool {
        // Only a change to an existing system-managed APFS record can be adopted before writing.
        let key = Data("com.apple.provenance".utf8)
        guard lastUsed == previous.lastUsed, acl == previous.acl,
              let old = previous.attributes[key], let current = attributes[key],
              !old.isEmpty, current.count == old.count, current != old else { return false }
        var expected = previous.attributes
        expected[key] = current
        guard attributes == expected else { return false }
        var filesystem = statfs()
        guard fstatfs(source, &filesystem) == 0 else { return false }
        return withUnsafeBytes(of: filesystem.f_fstypename) { name in
            name.prefix { $0 != 0 }.elementsEqual("apfs".utf8)
        }
    }

    func isLastUsedUpdate(from previous: Self) -> Bool {
        guard attributes == previous.attributes, acl == previous.acl,
              let current = Self.lastUsedTimestamp(lastUsed) else { return false }
        guard previous.lastUsed != nil else { return true }
        guard let old = Self.lastUsedTimestamp(previous.lastUsed) else { return false }
        return current > old
    }

    private static func lastUsedTimestamp(_ value: Data?) -> (Int64, Int64)? {
        // Recognize the observed little-endian timespec format.
        guard let value, value.count == 16 else { return nil }
        let timestamp = value.withUnsafeBytes {
            (Int64(littleEndian: $0.loadUnaligned(as: Int64.self)),
             Int64(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: Int64.self)))
        }
        guard timestamp.0 > 0, timestamp.0 <= Int64(Date().timeIntervalSince1970),
              (0..<1_000_000_000).contains(timestamp.1) else { return nil }
        return timestamp
    }

    init(_ descriptor: Int32) throws {
        let lastUsedName = Data("com.apple.lastuseddate#PS".utf8)
        // Bound snapshots of large resource forks or other metadata. Incomplete snapshots cannot relax ctime.
        let flags = XATTR_SHOWCOMPRESSION
        var remaining = 256 * 1024
        let length = flistxattr(descriptor, nil, 0, flags)
        guard length >= 0, length <= remaining else { throw FileError.sourceChanged }
        var names = [UInt8](repeating: 0, count: length)
        guard flistxattr(descriptor, &names, length, flags) == length,
              names.isEmpty || names.last == 0 else { throw FileError.sourceChanged }
        remaining -= length

        var values: [Data: Data] = [:]
        for rawName in names.split(separator: 0) {
            guard let name = String(bytes: rawName, encoding: .utf8),
                  let value = try extendedAttribute(name, on: descriptor, options: flags, limit: remaining) else {
                throw FileError.sourceChanged
            }
            remaining -= value.count
            values[Data(rawName)] = value
        }
        lastUsed = values.removeValue(forKey: lastUsedName)
        attributes = values
        if let access = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) {
            defer { acl_free(UnsafeMutableRawPointer(access)) }
            guard let text = acl_to_text(access, nil) else { throw FileError.sourceChanged }
            defer { acl_free(text) }
            acl = String(cString: text)
        } else {
            guard errno == ENOENT else { throw FileError.sourceChanged }
            acl = nil
        }
    }
}

private func openParent(of file: URL) throws -> Int32 {
    let path = file.deletingLastPathComponent().path
    let directory = open(path, directoryFlags)
    if directory >= 0 { return directory }
    guard errno == EACCES || errno == EPERM else { throw FileError.system("Open CSV folder", errno) }
    // Opening a known name only requires search permission on the directory.
    let searchable = open(path, O_SEARCH | O_NOFOLLOW | O_CLOEXEC)
    guard searchable >= 0 else { throw FileError.system("Search CSV folder", errno) }
    return searchable
}

private func readFromStart(_ descriptor: Int32, limit: Int, stage: SourceCheckStage? = nil) throws -> Data {
    guard lseek(descriptor, 0, SEEK_SET) == 0 else { throw FileError.system("Seek CSV", errno) }
    do {
        return try readBytes(descriptor, limit: limit, limitError: .sourceChanged)
    } catch FileError.sourceChanged {
        if let stage { throw sourceChanged(stage, "size") }
        throw FileError.sourceChanged
    }
}

private func requireNoBackupACL(_ descriptor: Int32) throws {
    if let acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) {
        acl_free(UnsafeMutableRawPointer(acl))
        throw FileError.unsafeBackup
    }
    guard errno == ENOENT else { throw FileError.system("Check CSV backup permissions", errno) }
}

private func verifiedBackupPath(_ descriptor: Int32, matching original: FileStamp, bytes: Data) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    guard let held = try? FileStamp(descriptor), held.isPrivateFile,
          original.isSameObject(as: held), (try? requireNoBackupACL(descriptor)) != nil,
          (try? readFromStart(descriptor, limit: bytes.count)) == bytes,
          buffer.withUnsafeMutableBufferPointer({ open_csv_in_excel_descriptor_path(descriptor, $0.baseAddress) }) == 0,
          let path = String(validatingUTF8: buffer), path.hasPrefix("/"),
          let visible = revision(at: AT_FDCWD, name: path),
          held.matchesAfterReading(visible) else { return nil }
    return path
}

private extension FileStamp {
    func matchesParent(of file: URL) -> Bool {
        guard let current = revision(at: AT_FDCWD, name: file.deletingLastPathComponent().path) else { return false }
        return current.mode & S_IFMT == S_IFDIR && isSameObject(as: current)
    }
}

private func isWritePermissionError(_ code: Int32) -> Bool {
    code == EACCES || code == EPERM || code == EROFS
}

private func canWrite(_ stamp: FileStamp, in directory: Int32, at name: String, mode: Int32) throws -> Bool {
    let locked = UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND)
    guard stamp.flags & locked == 0 else { return false }
    if faccessat(directory, name, mode, AT_EACCESS | AT_SYMLINK_NOFOLLOW) == 0 { return true }
    let failure = errno
    if isWritePermissionError(failure) { return false }
    throw FileError.system("Check CSV write permission", failure)
}

let quarantineAttribute = "com.apple.quarantine"

func setExtendedAttribute(_ name: String, value: Data, on descriptor: Int32) throws {
    let result = value.withUnsafeBytes { Darwin.fsetxattr(descriptor, name, $0.baseAddress, $0.count, 0, 0) }
    guard result == 0 else { throw FileError.system("Write CSV extended attribute", errno) }
}

func extendedAttribute(
    _ name: String, on descriptor: Int32, options: Int32 = 0, limit: Int = .max
) throws -> Data? {
    let size = fgetxattr(descriptor, name, nil, 0, 0, options)
    if size < 0 {
        if errno == ENOATTR || errno == ENOTSUP { return nil }
        throw FileError.system("Inspect CSV extended attribute", errno)
    }
    guard size <= limit else { throw FileError.sourceChanged }
    var value = Data(count: size)
    guard value.withUnsafeMutableBytes({ fgetxattr(descriptor, name, $0.baseAddress, $0.count, 0, options) }) == size else {
        throw FileError.sourceChanged
    }
    return value
}
