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
                                cache: cache, exchange: exchangeFiles)
        }

        // The exchange can be injected to exercise the commit boundary on synthetic files.
        func prepareForExcel(
            selection: Int?, confirmExcelAvailable: () throws -> Void = {},
            cache: () throws -> CSVCache, exchange: (Int32, String, String) -> Int32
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
                if let original = try replace(with: converted, directory: directory, source: source,
                                              confirmExcelAvailable: confirmExcelAvailable, exchange: exchange) {
                    return .original(original)
                }
            }

            try requireUnchangedSource(directory: directory, source: source)
            let quarantine = try extendedAttribute(quarantineAttribute, on: source)
            try confirmExcelAvailable()
            let prepared = try cache().makeCopy(bytes: converted, originalName: name, quarantine: quarantine)
            try requireUnchangedSource(directory: directory, source: source)
            return .copy(try prepared.markHandedOff())
        }

        private func requireUnchangedSource(directory: Int32, source: Int32) throws {
            guard parent.matchesParent(of: url), parent.isSameObject(as: try FileStamp(directory)),
                  let visible = revision(at: directory, name: url.lastPathComponent),
                  visible.isRegular, file.matchesAfterReading(visible),
                  file.matchesAfterReading(try FileStamp(source)) else { throw FileError.sourceChanged }
        }

        /// A nil result means the source was confirmed unchanged and permissions prevented replacement.
        private func replace(
            with converted: Data, directory: Int32, source: Int32,
            confirmExcelAvailable: () throws -> Void, exchange: (Int32, String, String) -> Int32
        ) throws -> Original? {
            guard flock(source, LOCK_EX | LOCK_NB) == 0 else {
                throw FileError.system("Lock original CSV", errno)
            }
            let name = url.lastPathComponent
            let stagedName = ".open-csv-in-excel-\(UUID().uuidString)"
            let staged = openat(directory, stagedName, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard staged >= 0 else {
                let failure = errno
                if isWritePermissionError(failure) { return nil }
                throw FileError.system("Create adjacent CSV staging file", failure)
            }
            defer { close(staged) }
            let stageIdentity = try FileStamp(staged)
            var stageContainsReplacement = true
            defer {
                if stageContainsReplacement,
                   let current = revision(at: directory, name: stagedName),
                   current.device == stageIdentity.device, current.inode == stageIdentity.inode {
                    _ = unlinkat(directory, stagedName, 0)
                }
            }

            try writeBytes(converted, to: staged)
            guard lseek(staged, 0, SEEK_SET) == 0,
                  try readBytes(staged, limit: converted.count, limitError: .sourceChanged) == converted else {
                throw FileError.sourceChanged
            }
            let sourceMetadata = try FileMetadata(source)
            if fcopyfile(source, staged, nil, copyfile_flags_t(COPYFILE_METADATA)) != 0 {
                throw FileError.system("Preserve CSV metadata", errno)
            }
            // copyfile can normalize quarantine information. Restore the exact attribute bytes.
            let copiedAttributes = try extendedAttributes(on: staged)
            for (attribute, value) in sourceMetadata.attributes where copiedAttributes[attribute] != value {
                try setExtendedAttribute(attribute, value: value, on: staged)
            }
            try preserveTimestamps(file, on: staged)
            let stagedStamp = try FileStamp(staged)
            guard stagedStamp.mode == file.mode, stagedStamp.owner == file.owner,
                  stagedStamp.group == file.group, stagedStamp.flags == file.flags,
                  stagedStamp.birth == file.birth, stagedStamp.modified == file.modified,
                  stagedStamp.accessed == file.accessed,
                  try sourceMetadata == FileMetadata(staged) else {
                throw FileError.metadataMismatch
            }
            try synchronize(staged)
            try confirmExcelAvailable()
            try requireUnchangedSource(directory: directory, source: source)
            guard try canWrite(file, in: directory, at: name, mode: W_OK),
                  try canWrite(FileStamp(directory), in: directory, at: ".", mode: W_OK | X_OK) else { return nil }
            guard let currentStage = heldEntry(staged, in: directory, name: stagedName),
                  stagedStamp.matchesAfterReading(currentStage) else { throw FileError.sourceChanged }

            // The swap keeps the displaced inode until we confirm it was the original we inspected.
            // Darwin has no conditional rename by inode.
            guard exchange(directory, stagedName, name) == 0 else {
                let failure = errno
                try requireUnchangedSource(directory: directory, source: source)
                if isWritePermissionError(failure) { return nil }
                throw FileError.system("Atomically replace CSV", failure)
            }
            stageContainsReplacement = false

            let displaced = heldEntry(source, in: directory, name: stagedName)
            let published = heldEntry(staged, in: directory, name: name)
            do {
                guard let displaced, file.matchesAfterExchange(displaced),
                      let published, stagedStamp.matchesAfterExchange(published),
                      parent.matchesParent(of: url) else { throw FileError.sourceChanged }
                guard lseek(source, 0, SEEK_SET) == 0,
                      try readBytes(source, limit: bytes.count, limitError: .sourceChanged) == bytes,
                      try sourceMetadata == FileMetadata(source),
                      try sourceMetadata == FileMetadata(staged) else { throw FileError.sourceChanged }
                try synchronize(directory)
                guard parent.matchesParent(of: url),
                      let saved = heldEntry(source, in: directory, name: stagedName),
                      displaced.matchesAfterReading(saved),
                      let destination = heldEntry(staged, in: directory, name: name),
                      published.matchesAfterReading(destination) else { throw FileError.sourceChanged }
                guard unlinkat(directory, stagedName, 0) == 0 else {
                    throw FileError.system("Remove displaced CSV after verification", errno)
                }
                return Original(url: url, file: published, parent: parent, wasConverted: true)
            } catch {
                // A path observation alone cannot tell us which file was displaced. Require both held inodes.
                if displaced != nil,
                   let published, stagedStamp.matchesAfterExchange(published),
                   (try? FileMetadata(staged)) == sourceMetadata,
                   heldEntry(source, in: directory, name: stagedName) != nil,
                   let destination = heldEntry(staged, in: directory, name: name),
                   published.matchesAfterReading(destination),
                   exchangeFiles(directory, stagedName, name) == 0,
                   heldEntry(source, in: directory, name: name) != nil,
                   heldEntry(staged, in: directory, name: stagedName) != nil {
                    stageContainsReplacement = true
                    try? synchronize(directory)
                    throw error
                }
                if let verified = verifiedPath(to: source, matching: file) {
                    throw FileError.recoveryRequired(.verified(verified))
                }
                let candidate = unverifiedStagedPath(in: directory, matching: parent,
                                                     name: stagedName, excluding: stagedStamp)
                throw FileError.recoveryRequired(candidate.map(FileError.RecoveryLocation.unverified) ?? .unavailable)
            }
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

private func heldEntry(_ descriptor: Int32, in directory: Int32, name: String) -> FileStamp? {
    guard let held = try? FileStamp(descriptor), held.isRegular,
          let visible = revision(at: directory, name: name),
          held.matchesAfterReading(visible) else { return nil }
    return held
}

private func verifiedPath(to descriptor: Int32, matching original: FileStamp) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    guard let held = try? FileStamp(descriptor), held.links > 0,
          held.isSameObject(as: original),
          buffer.withUnsafeMutableBufferPointer({ open_csv_in_excel_descriptor_path(descriptor, $0.baseAddress) }) == 0,
          let path = String(validatingUTF8: buffer), path.hasPrefix("/"),
          let visible = revision(at: AT_FDCWD, name: path),
          held.matchesAfterReading(visible) else { return nil }
    return path
}

// Locate the possible recovery file without trusting it as the displaced original.
private func unverifiedStagedPath(
    in directory: Int32, matching parent: FileStamp, name: String, excluding replacement: FileStamp
) -> String? {
    guard let folder = verifiedPath(to: directory, matching: parent),
          let observed = revision(at: directory, name: name), observed.isRegular,
          observed.device != replacement.device || observed.inode != replacement.inode else { return nil }
    let path = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(name).path
    guard let visible = revision(at: AT_FDCWD, name: path),
          observed.matchesAfterReading(visible) else { return nil }
    return path
}

private struct FileMetadata: Equatable {
    let attributes: [String: Data]
    let acl: String?

    init(_ descriptor: Int32) throws {
        attributes = try extendedAttributes(on: descriptor)
        acl = try accessControlList(on: descriptor)
    }
}

private extension FileStamp {
    func matchesParent(of file: URL) -> Bool {
        guard let current = revision(at: AT_FDCWD, name: file.deletingLastPathComponent().path) else { return false }
        return current.mode & S_IFMT == S_IFDIR && isSameObject(as: current)
    }

    func matchesAfterExchange(_ other: Self) -> Bool {
        isSameObject(as: other) && size == other.size && modified == other.modified
            && owner == other.owner && group == other.group && mode == other.mode
            && flags == other.flags && links == other.links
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

private func exchangeFiles(_ directory: Int32, _ from: String, _ to: String) -> Int32 {
    renameatx_np(directory, from, directory, to, UInt32(RENAME_SWAP | RENAME_NOFOLLOW_ANY))
}

private func preserveTimestamps(_ original: FileStamp, on descriptor: Int32) throws {
    for (attribute, timestamp) in [(ATTR_CMN_CRTIME, original.birth),
                                   (ATTR_CMN_MODTIME, original.modified),
                                   (ATTR_CMN_ACCTIME, original.accessed)] {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = UInt32(attribute)
        var value = timestamp.value
        guard fsetattrlist(descriptor, &attributes, &value, MemoryLayout<timespec>.size, 0) == 0 else {
            throw FileError.system("Preserve CSV timestamps", errno)
        }
    }
}

let quarantineAttribute = "com.apple.quarantine"

func setExtendedAttribute(_ name: String, value: Data, on descriptor: Int32) throws {
    let result = value.withUnsafeBytes { Darwin.fsetxattr(descriptor, name, $0.baseAddress, $0.count, 0, 0) }
    guard result == 0 else { throw FileError.system("Write CSV extended attribute", errno) }
}

private func extendedAttribute(_ name: String, on descriptor: Int32) throws -> Data? {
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

private func extendedAttributes(on descriptor: Int32) throws -> [String: Data] {
    let length = flistxattr(descriptor, nil, 0, 0)
    guard length >= 0 else { throw FileError.system("List CSV extended attributes", errno) }
    var buffer = [CChar](repeating: 0, count: length)
    guard flistxattr(descriptor, &buffer, length, 0) == length else { throw FileError.sourceChanged }
    var attributes: [String: Data] = [:]
    for encoded in buffer.split(separator: 0) {
        guard let name = String(bytes: encoded.map(UInt8.init(bitPattern:)), encoding: .utf8),
              let value = try extendedAttribute(name, on: descriptor) else { throw FileError.sourceChanged }
        attributes[name] = value
    }
    return attributes
}

private func accessControlList(on descriptor: Int32) throws -> String? {
    guard let acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) else {
        if errno == ENOENT { return nil }
        throw FileError.system("Read CSV access control list", errno)
    }
    defer { acl_free(UnsafeMutableRawPointer(acl)) }
    guard let text = acl_to_text(acl, nil) else { throw FileError.system("Inspect CSV access control list", errno) }
    defer { acl_free(text) }
    return String(cString: text)
}
