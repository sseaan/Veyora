import XCTest
@testable import VeyoraCore

final class MergeFixtureTests: XCTestCase {
    func testAllSharedSyncFixtures() throws {
        let syncDirectory = Fixtures.root.appending(path: "sync")
        let files = try FileManager.default.contentsOfDirectory(atPath: syncDirectory.path(percentEncoded: false))
            .filter { $0.hasSuffix(".json") }
            .sorted()
        XCTAssertFalse(files.isEmpty, "no sync fixtures found")

        for file in files {
            let scenario = try Fixtures.decode(FixtureScenario.self, "sync/\(file)")
            try runScenario(scenario, file: file)
        }
    }

    private func runScenario(_ scenario: FixtureScenario, file: String) throws {
        let deviceA = scenario.devices?["A"] ?? UUID().uuidString.lowercased()
        let orders = scenario.deliveryOrders ?? [Array(0..<scenario.operations.count)]
        var signatures: [String] = []

        for (orderIndex, order) in orders.enumerated() {
            let materializer = Materializer(deviceId: deviceA)
            var duplicates = 0
            for index in order {
                guard scenario.operations.indices.contains(index) else {
                    return XCTFail("\(file): delivery index \(index) out of range")
                }
                let outcome = try materializer.apply(scenario.operations[index])
                if outcome.duplicate { duplicates += 1 }
            }

            if let expected = scenario.expected.duplicates {
                XCTAssertEqual(duplicates, expected, "\(file) order \(orderIndex): duplicates")
            }
            try verifyCounts(materializer, scenario.expected, file: file)
            try verifyConflicts(materializer, scenario.expected, file: file)
            try verifyFields(materializer, scenario.expected, file: file)
            try verifyCursor(materializer, scenario.expected, file: file)
            signatures.append(signature(materializer))
        }

        for (index, signature) in signatures.enumerated().dropFirst() {
            XCTAssertEqual(signature, signatures[0], "\(file): delivery order \(index) diverged")
        }
    }

    private func verifyCounts(_ materializer: Materializer, _ expected: FixtureScenario.Expected, file: String) throws {
        if let games = expected.games {
            if let total = games.total { XCTAssertEqual(materializer.records(.game).count, total, "\(file): games total") }
            if let live = games.live {
                XCTAssertEqual(materializer.records(.game).filter { !$0.isDeleted }.count, live, "\(file): games live")
            }
        }
        if let sessions = expected.sessions {
            if let total = sessions.total {
                XCTAssertEqual(materializer.records(.playSession).count, total, "\(file): sessions total")
            }
            if let live = sessions.live {
                XCTAssertEqual(materializer.records(.playSession).filter { !$0.isDeleted }.count, live, "\(file): sessions live")
            }
        }
    }

    private func verifyConflicts(_ materializer: Materializer, _ expected: FixtureScenario.Expected, file: String) throws {
        if let count = expected.conflictCount {
            XCTAssertEqual(materializer.conflicts.count, count, "\(file): conflict count")
        }
        for conflict in expected.conflicts ?? [] {
            let matches = materializer.conflicts.filter {
                $0.entityId == conflict.entityId && $0.field == conflict.field
            }
            guard !matches.isEmpty else {
                XCTFail("\(file): missing conflict for \(conflict.entityId).\(conflict.field)")
                continue
            }
            let losingValues = matches.map { $0.winner == "local" ? $0.remoteValue : $0.localValue }
            XCTAssertTrue(
                losingValues.contains(conflict.losingValue),
                "\(file): losing value mismatch for \(conflict.field): \(losingValues)"
            )
        }
    }

    private func verifyFields(_ materializer: Materializer, _ expected: FixtureScenario.Expected, file: String) throws {
        for (entityId, fields) in expected.fields ?? [:] {
            guard let record = materializer.record(entityId) else {
                XCTFail("\(file): entity \(entityId) not found")
                continue
            }
            if let title = fields["title"]?.stringValue {
                XCTAssertEqual(try record.game().title, title, "\(file): \(entityId) title")
            }
            if let rating = fields["rating"]?.doubleValue {
                XCTAssertEqual(try record.game().rating, rating, "\(file): \(entityId) rating")
            }
            if let deleted = fields["deleted"]?.boolValue {
                XCTAssertEqual(record.isDeleted, deleted, "\(file): \(entityId) deleted")
            }
            if let duration = fields["durationSeconds"]?.intValue {
                XCTAssertEqual(try record.session().durationSeconds, duration, "\(file): \(entityId) duration")
            }
        }
    }

    private func verifyCursor(_ materializer: Materializer, _ expected: FixtureScenario.Expected, file: String) throws {
        for (device, sequence) in expected.cursor ?? [:] {
            XCTAssertEqual(materializer.cursor.sequence(for: device), sequence, "\(file): cursor[\(device)]")
        }
    }

    private func signature(_ materializer: Materializer) -> String {
        var lines: [String] = []
        for type in [EntityType.game, .playSession] {
            for record in materializer.records(type) {
                let fields = record.fields.keys.sorted().map { "\($0)=\(record.fields[$0]!.canonicalDescription)" }
                let versions = record.versions.keys.sorted().map {
                    "\($0)=\(record.versions[$0]!.deviceId):\(record.versions[$0]!.counter)"
                }
                lines.append([
                    type.rawValue,
                    record.id,
                    VeyoraJSON.format(record.createdAt),
                    VeyoraJSON.format(record.updatedAt),
                    fields.joined(separator: ","),
                    versions.joined(separator: ","),
                ].joined(separator: "|"))
            }
        }
        return lines.joined(separator: "\n")
    }
}
