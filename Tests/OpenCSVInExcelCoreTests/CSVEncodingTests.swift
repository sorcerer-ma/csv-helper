import Foundation
import Testing
import OpenCSVInExcelCore

final class CSVEncodingTests {
    @Test func testASCIIAndBOMlessUTF8() throws {
        let ascii = "name,quantity\r\n\"sample, A\",2\nnext,1\r"
        let asciiCandidates = try CSVEncoding.candidates(for: Data(ascii.utf8))
        #expect(asciiCandidates.map(\.name) == ["UTF-8"])
        #expect(asciiCandidates.map(\.text) == [ascii])

        let text = "item,é"
        let candidates = try CSVEncoding.candidates(for: Data(text.utf8))
        #expect(candidates.first?.name == "UTF-8")
        #expect(candidates.first?.text == text)
        #expect(candidates.count > 1)
    }

    @Test func testUTF8BOMPreservesNewlinesNormalizationAndAnAdditionalLeadingBOM() throws {
        let text = "\u{FEFF}品目,数量\r\n\"e\u{0301}\n样例\",1\r"
        let bytes = CSVEncoding.utf8WithBOM(text)
        let results = try CSVEncoding.candidates(for: bytes)
        #expect(results.map(\.name) == ["UTF-8 BOM"])
        let decoded = try #require(results.first?.text)
        #expect(Array(decoded.utf8) == Array(text.utf8))
        #expect(CSVEncoding.utf8WithBOM(decoded) == bytes)
    }

    @Test func testBothUTF16ByteOrdersPreserveNonBMPAndLeadingScalar() throws {
        let text = "\u{FEFF}货号,样例𠀀\r\nA,1"
        for littleEndian in [true, false] {
            var bytes = Data(littleEndian ? [0xFF, 0xFE] : [0xFE, 0xFF])
            for unit in text.utf16 {
                let high = UInt8(unit >> 8)
                let low = UInt8(unit & 0x00FF)
                bytes.append(contentsOf: littleEndian ? [low, high] : [high, low])
            }
            let candidates = try CSVEncoding.candidates(for: bytes)
            #expect(candidates.map(\.name) == [littleEndian ? "UTF-16 LE" : "UTF-16 BE"])
            #expect(candidates.map(\.text) == [text])
        }
    }

    @Test func testGB18030FourByteSequence() throws {
        let fixture = Data([0x41, 0x2C, 0x95, 0x32, 0x82, 0x36, 0x0D, 0x0A])
        let candidates = try CSVEncoding.candidates(for: fixture)
        #expect(candidates.map(\.name) == ["GB18030"])
        #expect(candidates.map(\.text) == ["A,𠀀\r\n"])
    }

    @Test func testLegacyEncodingsKeepOnlyDistinctDecodings() throws {
        let gbk = Data([0xD6, 0xD0, 0xCE, 0xC4, 0x2C, 0x31, 0x0A])
        let gbCandidates = try CSVEncoding.candidates(for: gbk)
        #expect(gbCandidates.filter { $0.text == "中文,1\n" }.map(\.name) == ["GB18030 / GBK"])
        #expect(gbCandidates.contains { $0.name == "Big5" && $0.text != "中文,1\n" })

        let big5 = Data([0xC1, 0x63, 0xC5, 0xE9, 0xA4, 0xA4, 0xA4, 0xE5, 0x2C, 0x31])
        let big5Candidates = try CSVEncoding.candidates(for: big5)
        #expect(big5Candidates.contains { $0.name == "Big5" && $0.text == "繁體中文,1" })
    }

    @Test func testInvalidUnicodeBOMDoesNotFallBack() {
        for bytes: [UInt8] in [
            [0xEF, 0xBB, 0xBF, 0xD6, 0xD0],
            [0xEF, 0xBB, 0xBF, 0xED, 0xA0, 0x80],
            [0xEF, 0xBB, 0xBF, 0xC0, 0xAF],
            [0xFF, 0xFE, 0x41],
            [0xFE, 0xFF, 0xD8, 0x00, 0x00, 0x41],
            [0xFF, 0xFE, 0x00, 0xDC],
            [0x00, 0x00, 0xFE, 0xFF, 0x00, 0x00, 0x00, 0x41],
        ] {
            #expect(throws: (any Error).self, "\(bytes)") { _ = try CSVEncoding.candidates(for: Data(bytes)) }
        }
    }

    @Test func testRejectsTruncatedLegacyAndBinary() {
        for bytes: [UInt8] in [
            [0x41, 0x2C, 0x81],
            [0x81, 0x30, 0x81],
            [0x84, 0x31, 0xA5, 0x30],
            [0xE3, 0x32, 0x9A, 0x36],
            [0x41, 0x00, 0x2C, 0x00],
            [0x41, 0x1B, 0x2C, 0x42],
            [0x50, 0x4B, 0x03, 0x04],
            [0xEF, 0xBB, 0xBF, 0x00],
        ] {
            #expect(throws: (any Error).self, "\(bytes)") { _ = try CSVEncoding.candidates(for: Data(bytes)) }
        }
        #expect(throws: (any Error).self) { _ = try CSVEncoding.candidates(for: Data("%PDF-1.7\n%%EOF\n".utf8)) }
    }

    @Test func testPreviewIncludesDifferencesAfterLongSharedHeaders() throws {
        let text = String(repeating: "abc,123\n", count: 2 * 1_024 * 1_024) + "tail,é"
        let candidates = try CSVEncoding.candidates(for: Data(text.utf8))
        let previews = CSVEncoding.previews(for: candidates)
        #expect(previews.count > 1)
        #expect(previews.first?.text.contains(",é") == true)
        #expect(Set(previews.map(\.text)).count == candidates.count)
        #expect(previews.allSatisfy { $0.text.utf8.count < 4_096 })
    }

    @Test func testEmptyFilesAndLongLegacyFiles() throws {
        #expect(try CSVEncoding.candidates(for: Data()).first?.text == "")
        #expect(try CSVEncoding.candidates(for: Data([0xEF, 0xBB, 0xBF])).first?.text == "")

        let bytes = Data(repeating: 0x41, count: 16_383) + Data([0xD6, 0xD0, 0x2C, 0x31])
        let text = String(repeating: "A", count: 16_383) + "中,1"
        #expect(try CSVEncoding.candidates(for: bytes).contains { $0.text == text })
    }
}
