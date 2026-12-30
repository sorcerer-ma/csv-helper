import Darwin
import Foundation

public enum CSVFiles {
    public static func read(_ file: URL) throws -> Data {
        guard file.isFileURL, isCSVName(file.lastPathComponent) else {
            throw FileError.notCSV
        }

        let descriptor = file.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.open($0, readFlags) } ?? -1
        }
        guard descriptor >= 0 else { throw FileError.system("Open source", errno) }
        defer { close(descriptor) }

        let initial = try FileStamp(descriptor)
        guard initial.isRegular else { throw FileError.notRegular }
        let bytes = try readBytes(descriptor)
        guard initial.matchesAfterReading(try FileStamp(descriptor)),
              initial.size == Int64(bytes.count) else {
            throw FileError.sourceChanged
        }
        return bytes
    }
}

public final class CSVCache: Sendable {
    private static let pendingName = ".pending.json"
    private static let stagedName = ".prepared"
    private static let retention: TimeInterval = 7 * 24 * 60 * 60

    private let root: URL
    private let directory: Int32
    private let rootStamp: FileStamp

    public static func applicationCache() throws -> CSVCache {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        return try CSVCache(root: base.appendingPathComponent("CSV Helper Copies", isDirectory: true))
    }

    public init(root: URL) throws {
        self.root = root
        let (descriptor, stamp) = try root.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw FileError.unsafeCache }
            guard mkdir(path, 0o700) == 0 || errno == EEXIST else {
                throw FileError.system("Create cache directory", errno)
            }
            let descriptor = Darwin.open(path, directoryFlags)
            guard descriptor >= 0 else { throw FileError.system("Open cache directory", errno) }
            do {
                let stamp = try FileStamp(descriptor)
                guard stamp.isPrivateDirectory else { throw FileError.unsafeCache }
                return (descriptor, stamp)
            } catch {
                close(descriptor)
                throw error
            }
        }
        directory = descriptor
        rootStamp = stamp
    }

    deinit { close(directory) }

    public func makeCopy(text: String, originalName: String) throws -> PreparedCopy {
        try makeCopy(bytes: CSVEncoding.utf8WithBOM(text), originalName: originalName)
    }

    func makeCopy(bytes: Data, originalName: String, quarantine: Data? = nil) throws -> PreparedCopy {
        guard isCSVName(originalName) else { throw FileError.notCSV }
        guard rootStamp.matchesDirectory(at: root) else { throw FileError.unsafeCache }

        let entry = UUID().uuidString
        guard mkdirat(directory, entry, 0o700) == 0 else {
            throw FileError.system("Create unique cache directory", errno)
        }
        let folder = openat(directory, entry, directoryFlags)
        guard folder >= 0 else { throw FileError.system("Open unique cache directory", errno) }
        var prepared = false
        defer { if !prepared { close(folder) } }

        let marker = openat(folder, Self.pendingName, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard marker >= 0 else { throw FileError.system("Create cache marker", errno) }
        defer { close(marker) }

        let file = openat(folder, Self.stagedName, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw FileError.system("Create cache copy", errno) }
        defer { close(file) }

        guard flock(folder, LOCK_EX | LOCK_NB) == 0 else {
            throw FileError.system("Lock cache directory", errno)
        }
        try writeBytes(bytes, to: file)
        if let quarantine {
            try setExtendedAttribute(quarantineAttribute, value: quarantine, on: file)
            guard try extendedAttribute(quarantineAttribute, on: file) == quarantine else {
                throw FileError.metadataMismatch
            }
        }
        try synchronize(file)
        let record = PendingCopy(file: try FileStamp(file))
        try writeBytes(JSONEncoder().encode(record), to: marker)
        try synchronize(marker)
        try synchronize(folder)

        let entryURL = root.appendingPathComponent(entry, isDirectory: true)
        let folderStamp = try FileStamp(folder)
        guard rootStamp.matchesDirectory(at: root),
              folderStamp.matchesDirectory(at: entryURL) else { throw FileError.unsafeCache }
        prepared = true
        let url = entryURL.appendingPathComponent(originalName, isDirectory: false)
        return PreparedCopy(url: url, directory: folder, rootStamp: rootStamp,
                            folderStamp: folderStamp, stamp: record.file)
    }

    public final class PreparedCopy: Sendable {
        public let url: URL
        private let directory: Int32
        private let rootStamp: FileStamp
        private let folderStamp: FileStamp
        private let stamp: FileStamp

        fileprivate init(url: URL, directory: Int32, rootStamp: FileStamp, folderStamp: FileStamp, stamp: FileStamp) {
            self.url = url
            self.directory = directory
            self.rootStamp = rootStamp
            self.folderStamp = folderStamp
            self.stamp = stamp
        }

        deinit { close(directory) }

        /// Call before sending any open request, including requests that may fail.
        @discardableResult
        public func markHandedOff() throws -> Handoff {
            try validateCacheDirectories(for: url, root: rootStamp, entry: folderStamp)
            guard revision(at: directory, name: CSVCache.stagedName) == stamp else {
                throw FileError.unsafeCache
            }
            guard unlinkat(directory, CSVCache.pendingName, 0) == 0 else {
                throw FileError.system("Remove cache marker before opening Excel", errno)
            }
            try synchronize(directory)
            // Create the visible CSV name only after the copy becomes ineligible for cleanup.
            let name = url.lastPathComponent
            guard linkat(directory, CSVCache.stagedName, directory, name, 0) == 0 else {
                throw FileError.system("Publish cache copy", errno)
            }
            guard unlinkat(directory, CSVCache.stagedName, 0) == 0 else {
                throw FileError.system("Finish publishing cache copy", errno)
            }
            try synchronize(directory)
            guard let published = revision(at: directory, name: name), published.isPrivateFile,
                  published.isSameObject(as: stamp),
                  published.size == stamp.size, published.modified == stamp.modified else {
                throw FileError.unsafeCache
            }
            let handoff = Handoff(url: url, root: rootStamp, entry: folderStamp, file: published)
            _ = try handoff.validatedURL()
            return handoff
        }
    }

    public struct Handoff: Sendable {
        fileprivate let url: URL
        fileprivate let root: FileStamp
        fileprivate let entry: FileStamp
        fileprivate let file: FileStamp

        /// Recheck the visible URL after other files in the batch have been published.
        public func validatedURL() throws -> URL {
            try validateCacheDirectories(for: url, root: root, entry: entry)
            guard let visible = revision(at: AT_FDCWD, name: url.path),
                  visible.isPrivateFile, file.matchesAfterReading(visible) else {
                throw FileError.unsafeCache
            }
            return url
        }
    }

    @discardableResult
    public func removeExpiredCopies(now: Date = Date()) -> Int {
        guard rootStamp.matchesDirectory(at: root),
              let entries = try? directoryNames(directory) else {
            return 0
        }
        let cutoff = now.timeIntervalSince1970 - Self.retention
        return entries.reduce(into: 0) { removed, entry in
            guard UUID(uuidString: entry)?.uuidString == entry else { return }
            if removeExpiredCopy(entry, cutoff: cutoff) { removed += 1 }
        }
    }

    private func removeExpiredCopy(_ entry: String, cutoff: TimeInterval) -> Bool {
        let folder = openat(directory, entry, directoryFlags)
        guard folder >= 0 else { return false }
        defer { close(folder) }

        var volume = statfs()
        guard fstatfs(folder, &volume) == 0,
              volume.f_flags & UInt32(MNT_LOCAL) != 0,
              volume.f_flags & UInt32(MNT_NOATIME) == 0,
              flock(folder, LOCK_EX | LOCK_NB) == 0,
              let folderStamp = try? FileStamp(folder),
              folderStamp.isPrivateDirectory else { return false }

        let marker = openat(folder, Self.pendingName, readFlags)
        guard marker >= 0 else { return false }
        defer { close(marker) }

        guard let markerStamp = try? FileStamp(marker),
              markerStamp.isPrivateFile,
              markerStamp.size <= 4096,
              let data = try? readBytes(marker, limit: 4096),
              let pending = try? JSONDecoder().decode(PendingCopy.self, from: data),
              pending.file.isPrivateFile,
              pending.file.birth.secondsSinceEpoch < cutoff,
              pending.file.modified.secondsSinceEpoch < cutoff,
              pending.file.changed.secondsSinceEpoch < cutoff,
              pending.file.accessed.secondsSinceEpoch < cutoff,
              let entries = try? directoryNames(folder),
              Set(entries) == [Self.pendingName, Self.stagedName],
              revision(at: folder, name: Self.stagedName) == pending.file else { return false }

        // An exact match includes identity, link count, owner, timestamps, size and flags.
        // Items passed to Excel never have a pending marker, even if opening later fails.
        guard unlinkat(folder, Self.stagedName, 0) == 0 else { return false }
        if unlinkat(folder, Self.pendingName, 0) == 0,
           let currentFolder = revision(at: directory, name: entry),
           currentFolder.isSameObject(as: folderStamp) {
            _ = unlinkat(directory, entry, AT_REMOVEDIR)
        }
        return true
    }
}

private struct PendingCopy: Codable {
    let file: FileStamp
}

struct FileStamp: Codable, Equatable, Sendable {
    struct Timestamp: Codable, Equatable, Sendable {
        let seconds: Int
        let nanoseconds: Int

        init(_ value: timespec) {
            seconds = value.tv_sec
            nanoseconds = value.tv_nsec
        }

        var secondsSinceEpoch: TimeInterval { Double(seconds) + Double(nanoseconds) / 1e9 }
    }

    let device: Int32
    let inode: UInt64
    let owner: UInt32
    let group: UInt32
    let mode: UInt16
    let links: UInt16
    let flags: UInt32
    let size: Int64
    let birth: Timestamp
    let accessed: Timestamp
    let modified: Timestamp
    let changed: Timestamp

    init(_ descriptor: Int32) throws {
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { throw FileError.system("Inspect file", errno) }
        self.init(status)
    }

    init(_ status: stat) {
        device = status.st_dev
        inode = status.st_ino
        owner = status.st_uid
        group = status.st_gid
        mode = status.st_mode
        links = status.st_nlink
        flags = status.st_flags
        size = status.st_size
        birth = Timestamp(status.st_birthtimespec)
        accessed = Timestamp(status.st_atimespec)
        modified = Timestamp(status.st_mtimespec)
        changed = Timestamp(status.st_ctimespec)
    }

    var isRegular: Bool { mode & S_IFMT == S_IFREG }

    var isPrivateFile: Bool {
        isRegular && owner == geteuid() && mode & 0o7777 == 0o600 && links == 1
    }

    var isPrivateDirectory: Bool {
        mode & S_IFMT == S_IFDIR && owner == geteuid() && mode & 0o7777 == 0o700
    }

    func isSameObject(as other: Self) -> Bool {
        device == other.device && inode == other.inode && birth == other.birth
    }

    func matchesDirectory(at url: URL) -> Bool {
        guard let current = revision(at: AT_FDCWD, name: url.path) else { return false }
        return current.isPrivateDirectory && isSameObject(as: current)
    }

    func matchesAfterReading(_ other: Self) -> Bool {
        isSameObject(as: other) && size == other.size && modified == other.modified && changed == other.changed
    }
}

enum FileError: LocalizedError {
    enum RecoveryLocation {
        case verified(String), unavailable
    }

    case notCSV, notRegular, sourceChanged, unsafeCache, linkedSource, invalidSelection, metadataMismatch
    case unsafeBackup, writeRestored(String), recoveryRequired(RecoveryLocation)
    case system(String, Int32)

    var errorDescription: String? {
        switch self {
        case .notCSV:
            return "请选择扩展名为 .csv 的本地文件。Choose a local file with a .csv extension."
        case .notRegular:
            return "所选项目不是普通文件。The selected item is not a regular file."
        case .sourceChanged:
            return "处理期间文件或目录发生变化，请重试。The file or folder changed while it was being processed. Try again."
        case .unsafeCache:
            return "副本或其目录的状态异常。The copy or its directory is in an unexpected state."
        case .linkedSource:
            return "文件还有其他硬链接，无法安全转换。The file has other hard links and cannot be safely converted."
        case .invalidSelection:
            return "无法识别所选编码。The selected encoding is invalid."
        case .metadataMismatch:
            return "无法保留文件权限或元数据。Could not preserve the file permissions or metadata."
        case .unsafeBackup:
            return "无法安全创建或核实 CSV 备份。Could not safely create or verify a CSV backup."
        case let .writeRestored(reason):
            return "CSV 写入失败，已核实原始内容仍在原路径。Writing the CSV failed. The original contents were verified at the original path.\n\n\(reason)"
        case let .recoveryRequired(location):
            let warning = "无法安全恢复原内容。原路径的内容可能已改变，请先不要继续保存该文件。The original contents could not be safely restored. The original path may have changed. Do not save the file again until you have checked it."
            switch location {
            case let .verified(path):
                return warning + "\n\n已核实的原始内容备份。Verified backup of the original contents.\n\(path)"
            case .unavailable:
                return warning + "\n\n无法核实备份位置。The backup location could not be verified."
            }
        case let .system(operation, code):
            return "\(operation): \(NSError(domain: NSPOSIXErrorDomain, code: Int(code)).localizedDescription)"
        }
    }
}

let readFlags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

func isCSVName(_ name: String) -> Bool {
    let path = name as NSString
    return !name.contains("/") && !name.contains("\0") && path.pathExtension.lowercased() == "csv"
}

func readBytes(_ descriptor: Int32, limit: Int? = nil, limitError: FileError = .unsafeCache) throws -> Data {
    var bytes = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
        let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
        if count == 0 { return bytes }
        if count > 0 {
            if let limit, bytes.count + count > limit { throw limitError }
            bytes.append(contentsOf: buffer.prefix(count))
        } else if errno != EINTR {
            throw FileError.system("Read file", errno)
        }
    }
}

func writeBytes(_ bytes: Data, to descriptor: Int32) throws {
    try bytes.withUnsafeBytes { buffer in
        guard let start = buffer.baseAddress else { return }
        var offset = 0
        while offset < buffer.count {
            let written = Darwin.write(descriptor, start + offset, buffer.count - offset)
            if written > 0 {
                offset += written
            } else if written == 0 || errno != EINTR {
                throw FileError.system("Write CSV", written == 0 ? EIO : errno)
            }
        }
    }
}

func synchronize(_ descriptor: Int32) throws {
    while fsync(descriptor) != 0 {
        if errno != EINTR { throw FileError.system("Synchronize CSV", errno) }
    }
}

private func validateCacheDirectories(for url: URL, root: FileStamp, entry: FileStamp) throws {
    let folder = url.deletingLastPathComponent()
    guard root.matchesDirectory(at: folder.deletingLastPathComponent()),
          entry.matchesDirectory(at: folder) else { throw FileError.unsafeCache }
}

func revision(at directory: Int32, name: String) -> FileStamp? {
    var status = stat()
    guard fstatat(directory, name, &status, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
    return FileStamp(status)
}

private func directoryNames(_ directory: Int32) throws -> [String] {
    let listing = openat(directory, ".", directoryFlags)
    guard listing >= 0 else { throw FileError.system("Read cache directory", errno) }
    guard let stream = fdopendir(listing) else {
        let failure = errno
        close(listing)
        throw FileError.system("Read cache directory", failure)
    }
    defer { closedir(stream) }
    var names: [String] = []
    while true {
        errno = 0
        guard let item = readdir(stream) else {
            if errno != 0 { throw FileError.system("Read cache directory", errno) }
            return names
        }
        let count = Int(item.pointee.d_namlen)
        let name = withUnsafeBytes(of: &item.pointee.d_name) {
            String(bytes: $0.prefix(count), encoding: .utf8)
        }
        guard let name else { throw FileError.unsafeCache }
        if name != "." && name != ".." { names.append(name) }
    }
}
