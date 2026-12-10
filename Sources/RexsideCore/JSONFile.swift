import Foundation

/// Reads and writes one Codable value as a JSON file, atomically.
public struct JSONFile<Value: Codable & Sendable>: Sendable {
    public let url: URL
    public init(_ url: URL) { self.url = url }

    public func load() throws -> Value? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try d.decode(Value.self, from: data)
    }

    public func save(_ value: Value) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        try e.encode(value).write(to: url, options: .atomic)
    }
}
