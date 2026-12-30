import Darwin
import Foundation
import OpenCSVInExcelDarwin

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
            write: (Int32, UnsafeRawPointer, Int, off_t) -> Int
        ) throws -> OpenTarget? {
            guard let selection else { return nil }
            guard candidates.indices.contains(selection) else { throw FileError.invalidSelection }
            try confirmExcelAvailable()
            if bytes.starts(with: CSVEncoding.utf8BOM) {
                let original = Original(url: url, file: file, parent: parent, wasConverted: false)
                _ = try original.validatedURL()
                return .original(original)
            }

            let text = candidates[selection].text
            let converted = text.utf8.elementsEqual(bytes)
                ? Data(CSVEncoding.utf8BOM) + bytes
                : CSVEncoding.utf8WithBOM(text)
            let name = url.lastPathComponent
            let directory = try openParent(of: url)
            defer { close(directory) }
            let source = openat(directory, name, readFlags)
            guard source >= 0 else { throw FileError.system("Reopen CSV", errno) }
            defer { close(source) }
            try requireUnchangedSource(directory: directory, source: source)
            let writable = try canWrite(file, in: directory, at: name, mode: W_OK)
                && canWrite(FileStamp(directory), in: directory, at: ".", mode: W_OK | X_OK)
            if writable {
                guard file.links == 1 else { throw FileError.linkedSource }
                let writableSource = openat(directory, name, readFlags | O_RDWR)
                if writableSource >= 0 {
                    defer { close(writableSource) }
                    return .original(try writeBack(converted, directory: directory, source: writableSource,
                                                   confirmExcelAvailable: confirmExcelAvailable, sync: sync, write: write))
                }
                let failure = errno
                guard isWritePermissionError(failure) else { throw FileError.system("Open CSV for writing", failure) }
            }

            try requireUnchangedSource(directory: directory, source: source)
            let quarantine = try extendedAttribute(quarantineAttribute, on: source)
            try confirmExcelAvailable()
            let prepared = try cache().makeCopy(bytes: converted, originalName: name, quarantine: quarantine)
            try requireUnchangedSource(directory: directory, source: source)
            return .copy(try prepared.markHandedOff())
        }

        private func requireUnchangedSource(directory: Int32, source: Int32) throws {
            guard file.matchesAfterReading(try currentSource(directory: directory, source: source)) else {
                throw FileError.sourceChanged
            }
        }

        private func currentSource(directory: Int32, source: Int32) throws -> FileStamp {
            let held = try FileStamp(source)
            guard file.isSameObject(as: held), held.isRegular, held.links == file.links,
                  held.owner == file.owner, held.group == file.group, held.mode == file.mode, held.flags == file.flags,
                  parent.matchesParent(of: url), parent.isSameObject(as: try FileStamp(directory)),
                  let visible = revision(at: directory, name: url.lastPathComponent),
                  held.matchesAfterReading(visible), visible.links == held.links else {
                throw FileError.sourceChanged
            }
            return held
        }

        private func writeBack(
            _ converted: Data, directory: Int32, source: Int32, confirmExcelAvailable: () throws -> Void,
            sync: (Int32) throws -> Void, write: (Int32, UnsafeRawPointer, Int, off_t) -> Int
        ) throws -> Original {
            guard flock(source, LOCK_EX | LOCK_NB) == 0 else {
                throw FileError.system("Lock original CSV", errno)
            }
            // Release now even if a just-forked process still has the descriptor before exec.
            defer { _ = flock(source, LOCK_UN) }
            try requireUnchangedSource(directory: directory, source: source)
            guard try readFromStart(source, limit: bytes.count) == bytes else { throw FileError.sourceChanged }
            try requireUnchangedSource(directory: directory, source: source)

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

            var stamp = file
            var prefixCount = 0
            var length = bytes.count
            var attemptedWrite = false

            func current() throws {
                guard stamp.matchesAfterReading(try currentSource(directory: directory, source: source)) else {
                    throw FileError.sourceChanged
                }
            }

            func verify(_ expected: Data) throws {
                try current()
                guard try readFromStart(source, limit: expected.count) == expected else { throw FileError.sourceChanged }
                try current()
            }

            // The only revisions eligible for rollback are the exact prefix we wrote and the untouched tail.
            func expectedContents(_ data: Data, replacing previous: Data) -> Data {
                data.prefix(prefixCount) + previous.dropFirst(prefixCount).prefix(length - prefixCount)
            }

            func observeWrite() throws {
                let next = try currentSource(directory: directory, source: source)
                guard next.size == length else { throw FileError.sourceChanged }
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
            try verify(bytes)
            do {
                try overwrite(converted, replacing: bytes)
            } catch {
                guard attemptedWrite else { throw error }
                keepBackup = true
                do {
                    let partial = expectedContents(converted, replacing: bytes)
                    let original = try verifiedBackup()
                    try verify(partial)
                    if partial != bytes || !stamp.matchesAfterReading(file) {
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
            return Original(url: url, file: stamp, parent: parent, wasConverted: true)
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

        public let wasConverted: Bool
        public var identity: Identity { Identity(file) }

        public func validatedURL() throws -> URL {
            guard parent.matchesParent(of: url),
                  let current = revision(at: AT_FDCWD, name: url.path),
                  current.isRegular, file.matchesAfterReading(current) else { throw FileError.sourceChanged }
            return url
        }
    }

    public static func inspect(_ selection: URL) throws -> Document {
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
        let bytes = try readBytes(source, limit: Int(file.size), limitError: .sourceChanged)
        guard Int64(bytes.count) == file.size, file.matchesAfterReading(try FileStamp(source)),
              parent.matchesParent(of: url),
              let visible = revision(at: directory, name: url.lastPathComponent),
              file.matchesAfterReading(visible) else { throw FileError.sourceChanged }
        return Document(url: url, candidates: try CSVEncoding.candidates(for: bytes),
                        bytes: bytes, file: file, parent: parent)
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

private func readFromStart(_ descriptor: Int32, limit: Int) throws -> Data {
    guard lseek(descriptor, 0, SEEK_SET) == 0 else { throw FileError.system("Seek CSV", errno) }
    return try readBytes(descriptor, limit: limit, limitError: .sourceChanged)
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

func extendedAttribute(_ name: String, on descriptor: Int32) throws -> Data? {
    let size = fgetxattr(descriptor, name, nil, 0, 0, 0)
    if size < 0 {
        if errno == ENOATTR || errno == ENOTSUP { return nil }
        throw FileError.system("Inspect CSV extended attribute", errno)
    }
    var value = Data(count: size)
    guard value.withUnsafeMutableBytes({ fgetxattr(descriptor, name, $0.baseAddress, $0.count, 0, 0) }) == size else {
        throw FileError.sourceChanged
    }
    return value
}
