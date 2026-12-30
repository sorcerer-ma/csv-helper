import CoreFoundation
import Darwin
import Foundation

public enum CSVEncoding {
    public struct Candidate: Sendable {
        public let name: String
        public let text: String
    }

    public enum DetectionError: LocalizedError {
        case unsupportedBOM
        case invalidBOMContent(String)
        case unrecognized

        public var errorDescription: String? {
            switch self {
            case .unsupportedBOM:
                return "检测到不支持的 UTF-32 BOM。Unsupported UTF-32 byte-order mark."
            case let .invalidBOMContent(name):
                return "文件与其 \(name) BOM 不符，或含有二进制数据。The file is invalid \(name) text or contains binary data."
            case .unrecognized:
                return "文件编码不受支持、内容损坏或包含二进制数据。The file uses an unsupported encoding, is damaged, or contains binary data."
            }
        }
    }

    private static let utf8BOM: [UInt8] = [0xEF, 0xBB, 0xBF]

    public static func candidates(for bytes: Data) throws -> [Candidate] {
        if bytes.starts(with: [0x00, 0x00, 0xFE, 0xFF])
            || bytes.starts(with: [0xFF, 0xFE, 0x00, 0x00]) {
            throw DetectionError.unsupportedBOM
        }
        if bytes.starts(with: utf8BOM) {
            return try explicitCandidate("UTF-8 BOM", strictUTF8(bytes.dropFirst(3)))
        }
        if bytes.starts(with: [0xFF, 0xFE]) {
            return try explicitCandidate("UTF-16 LE", strictUTF16(bytes.dropFirst(2), littleEndian: true))
        }
        if bytes.starts(with: [0xFE, 0xFF]) {
            return try explicitCandidate("UTF-16 BE", strictUTF16(bytes.dropFirst(2), littleEndian: false))
        }

        if bytes.allSatisfy({ $0 < 0x80 }) {
            let text = String(decoding: bytes, as: UTF8.self)
            guard isText(text) else { throw DetectionError.unrecognized }
            return [Candidate(name: "UTF-8", text: text)]
        }

        var results: [Candidate] = []
        addCandidate("UTF-8", strictUTF8(bytes), to: &results)
        addCandidate("GB18030", gb18030Text(bytes), to: &results)
        addCandidate("GBK", legacyText(bytes, encoding: "GBK"), to: &results)
        addCandidate("Big5", legacyText(bytes, encoding: "BIG5"), to: &results)
        guard !results.isEmpty else { throw DetectionError.unrecognized }
        return results
    }

    public static func previews(for candidates: [Candidate]) -> [(name: String, text: String)] {
        let headLength = 1_000
        var differences = Set<Int>()
        for (index, candidate) in candidates.enumerated() {
            for other in candidates.dropFirst(index + 1) {
                var shared = 0
                for (left, right) in zip(candidate.text.unicodeScalars, other.text.unicodeScalars) {
                    guard left == right else { break }
                    shared += 1
                }
                if shared >= headLength {
                    differences.insert(shared)
                }
            }
        }
        let offsets = differences.sorted()
        return candidates.map { candidate in
            let scalars = candidate.text.unicodeScalars
            var preview = String(scalars.prefix(headLength))
            for offset in offsets {
                if offset >= scalars.count { continue }
                let start = max(headLength, offset - 80)
                preview += "\n…\n" + String(scalars.dropFirst(start).prefix(240))
            }
            if preview != candidate.text { preview += "\n…" }
            return (candidate.name, preview)
        }
    }

    public static func utf8WithBOM(_ text: String) -> Data {
        var bytes = Data(utf8BOM)
        bytes.append(contentsOf: text.utf8)
        return bytes
    }

    private static func explicitCandidate(_ name: String, _ text: String?) throws -> [Candidate] {
        guard let text, isText(text) else { throw DetectionError.invalidBOMContent(name) }
        return [Candidate(name: name, text: text)]
    }

    private static func addCandidate(_ name: String, _ text: String?, to results: inout [Candidate]) {
        guard let text, isText(text) else { return }
        if let index = results.firstIndex(where: { $0.text.utf8.elementsEqual(text.utf8) }) {
            results[index] = Candidate(name: results[index].name + " / " + name, text: text)
        } else {
            results.append(Candidate(name: name, text: text))
        }
    }

    private static func strictUTF8(_ bytes: Data) -> String? {
        let text = String(decoding: bytes, as: UTF8.self)
        return text.utf8.elementsEqual(bytes) ? text : nil
    }

    private static func strictUTF16(_ bytes: Data, littleEndian: Bool) -> String? {
        guard bytes.count.isMultiple(of: 2) else { return nil }
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count / 2)
        var input = bytes.makeIterator()
        while let first = input.next(), let second = input.next() {
            let high = UInt16(littleEndian ? second : first)
            let low = UInt16(littleEndian ? first : second)
            units.append(high << 8 | low)
        }
        let text = String(decoding: units, as: UTF16.self)
        return text.utf16.elementsEqual(units) ? text : nil
    }

    private static func gb18030Text(_ bytes: Data) -> String? {
        var input = bytes.makeIterator()
        while let first = input.next() {
            if first < 0x80 { continue }
            guard (0x81...0xFE).contains(first), let second = input.next() else { return nil }
            if (0x30...0x39).contains(second) {
                guard let third = input.next(), (0x81...0xFE).contains(third),
                      let fourth = input.next(), (0x30...0x39).contains(fourth) else { return nil }
            } else if !(0x40...0xFE).contains(second) || second == 0x7F {
                return nil
            }
        }

        // Core Foundation decodes supplementary GB18030 characters on macOS.
        let encoding = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        return String(data: bytes, encoding: String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(encoding)
        ))
    }

    private static func legacyText(_ bytes: Data, encoding: String) -> String? {
        // Darwin iconv rejects invalid or truncated sequences. Never request transliteration.
        let converter = iconv_open("UTF-8", encoding)
        guard converter != OpaquePointer(bitPattern: -1) else { return nil }
        defer { iconv_close(converter) }

        return bytes.withUnsafeBytes { rawInput -> String? in
            guard let input = rawInput.bindMemory(to: CChar.self).baseAddress else { return nil }
            var inputPointer: UnsafeMutablePointer<CChar>? = UnsafeMutablePointer(mutating: input)
            var remaining = rawInput.count
            var output = Data()
            var buffer = [CChar](repeating: 0, count: 16_384)
            while remaining > 0 {
                let priorRemaining = remaining
                let result = buffer.withUnsafeMutableBufferPointer { chunk in
                    var outputPointer = chunk.baseAddress
                    var available = chunk.count
                    let status = iconv(converter, &inputPointer, &remaining, &outputPointer, &available)
                    let failure = errno
                    let written = chunk.count - available
                    if let base = chunk.baseAddress {
                        output.append(UnsafeRawBufferPointer(start: base, count: written)
                            .bindMemory(to: UInt8.self))
                    }
                    return (status, failure)
                }
                if result.0 == 0, remaining == 0 { return strictUTF8(output) }
                guard result.0 == size_t(-1), result.1 == E2BIG, remaining < priorRemaining else {
                    return nil
                }
            }
            return nil
        }
    }

    private static func isText(_ text: String) -> Bool {
        // CSV can contain arbitrary printable text, CR, LF and tabs even before parsing.
        if text.hasPrefix("%PDF-") && text.contains("%%EOF") { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            switch scalar.value {
            case 0x09, 0x0A, 0x0D: return true
            case 0...0x1F, 0x7F...0x9F: return false
            default: return true
            }
        }
    }
}
