import Foundation
import VeyoraCore

/// Locates `/tests/fixtures` from the test source path so the suite reads the
/// exact same bytes as the Go tests.
enum Fixtures {
    static var root: URL {
        // .../apps/macos/Tests/VeyoraCoreTests/Fixtures.swift
        URL(filePath: #filePath)
            .deletingLastPathComponent() // VeyoraCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // macos
            .deletingLastPathComponent() // apps
            .deletingLastPathComponent() // repo root
            .appending(path: "tests/fixtures")
    }

    static func data(_ relativePath: String) throws -> Data {
        try Data(contentsOf: root.appending(path: relativePath))
    }

    static func decode<T: Decodable>(_ type: T.Type, _ relativePath: String) throws -> T {
        try VeyoraJSON.decoder().decode(type, from: data(relativePath))
    }
}

struct FixtureScenario: Decodable {
    struct Counts: Decodable {
        let total: Int?
        let live: Int?
    }

    struct ConflictExpectation: Decodable {
        let entityId: String
        let field: String
        let losingValue: JSONValue
    }

    struct Expected: Decodable {
        let games: Counts?
        let sessions: Counts?
        let conflictCount: Int?
        let duplicates: Int?
        let conflicts: [ConflictExpectation]?
        let fields: [String: [String: JSONValue]]?
        let cursor: [String: UInt64]?
    }

    let name: String
    let description: String?
    let devices: [String: String]?
    let operations: [ChangeOperation]
    let deliveryOrders: [[Int]]?
    let expected: Expected
}
