import Foundation
import Synchronization
import Testing
@testable import RexsideCore

@Suite struct LocalizationTests {
    @Test func systemFollowsTheFirstPreferredLanguage() {
        #expect(Localization.resolve(.system, preferred: ["zh-Hans-CN", "en-US"]) == .zhHans)
        #expect(Localization.resolve(.system, preferred: ["zh-Hant-TW"]) == .zhHans)
        #expect(Localization.resolve(.system, preferred: ["en-US", "zh-Hans"]) == .en)
        #expect(Localization.resolve(.system, preferred: ["ja-JP"]) == .en)
        #expect(Localization.resolve(.system, preferred: []) == .en)
        #expect(Localization.resolve(.chinese, preferred: ["en-US"]) == .zhHans)
        #expect(Localization.resolve(.english, preferred: ["zh-Hans"]) == .en)
    }

    @Test func overrideIsPerTask() {
        Localization.$override.withValue(.zhHans) { #expect(L("Close", zh: "关闭") == "关闭") }
        Localization.$override.withValue(.en) { #expect(L("Close", zh: "关闭") == "Close") }
    }

    @Test func languageChangesAreObservable() {
        let loc = Localization()
        let fired = Mutex(false)
        withObservationTracking { _ = loc.language } onChange: { fired.withLock { $0 = true } }
        loc.language = .en
        #expect(!fired.withLock { $0 })
        loc.language = .zhHans
        #expect(fired.withLock { $0 })
        #expect(loc.language == .zhHans)
    }

    @Test func settingsWithoutALanguageFollowTheSystem() throws {
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"panelSide":"left"}"#.utf8))
        #expect(old.language == .system)
        let bad = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"language":"fr"}"#.utf8))
        #expect(bad.language == .system)
        var s = AppSettings()
        s.language = .chinese
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        #expect(back.language == .chinese)
    }

    /// Every Chinese string literal in Sources is the `zh:` half of an `L` call, or marked `i18n-exempt`.
    @Test func chineseStringsInSourcesGoThroughL() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)!
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "Localization.swift" }
        #expect(!files.isEmpty)
        var offenders: [String] = []
        for file in files {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (i, line) in lines.enumerated() where !line.contains("i18n-exempt") {
                for literal in Self.chineseLiterals(in: line) where !literal.before.hasSuffix("zh:") {
                    offenders.append("\(file.lastPathComponent):\(i + 1): \(literal.text)")
                }
            }
        }
        #expect(offenders.isEmpty, "\(offenders.joined(separator: "\n"))")
    }

    static func chineseLiterals(in line: String) -> [(text: String, before: String)] {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("//") { return [] }
        let literal = /"(?:[^"\\]|\\.)*"/
        let matches = line.matches(of: literal)
        var cut = line.endIndex
        var searchFrom = line.startIndex
        while let r = line.range(of: "//", range: searchFrom..<line.endIndex) {
            if !matches.contains(where: { $0.range.contains(r.lowerBound) }) { cut = r.lowerBound; break }
            searchFrom = r.upperBound
        }
        return matches
            .filter { $0.range.upperBound <= cut }
            .filter { $0.output.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } }
            .map { m in
                (String(m.output), line[..<m.range.lowerBound].trimmingCharacters(in: .whitespaces))
            }
    }

    @Test func theScanSeesWhatItShould() {
        #expect(Self.chineseLiterals(in: #"Text(L("Close", zh: "关闭"))"#).map(\.before).allSatisfy { $0.hasSuffix("zh:") })
        #expect(Self.chineseLiterals(in: #"Text("关闭")"#).count == 1)
        #expect(Self.chineseLiterals(in: #"    // Text("关闭")"#).isEmpty)
        #expect(Self.chineseLiterals(in: #"let a = 1 // "关闭""#).isEmpty)
        #expect(Self.chineseLiterals(in: #"let url = "http://x" + "关闭""#).count == 1)
    }
}
