import Foundation

/// Title normalization shared with the Go reference implementation: trim,
/// Unicode lowercase, collapse every whitespace run to one ASCII space.
/// Diacritics are preserved; fuzzy search happens at query time.
public enum NormalizeTitle {
    public static func apply(_ title: String) -> String {
        let lowered = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var result = ""
        result.reserveCapacity(lowered.count)
        var pendingSpace = false
        for character in lowered {
            if character.isWhitespace {
                pendingSpace = true
                continue
            }
            if pendingSpace && !result.isEmpty {
                result.append(" ")
            }
            pendingSpace = false
            result.append(character)
        }
        return result
    }
}

// MARK: - Shared scalar checks

public enum Validators {
    public static func isCanonicalUUID(_ value: String) -> Bool {
        guard value == value.lowercased(), let uuid = UUID(uuidString: value) else { return false }
        return uuid.uuidString.lowercased() == value
    }

    public static func isCanonicalDeviceId(_ value: String) -> Bool { isCanonicalUUID(value) }

    public static func isHalfStep(_ rating: Double) -> Bool {
        abs(rating * 2 - (rating * 2).rounded()) < 1e-9
    }

    public static func hasControlCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            guard CharacterSet.controlCharacters.contains(scalar) else { return false }
            return scalar != "\n" && scalar != "\t"
        }
    }

    public static func characterCount(_ text: String) -> Int { text.count }

    public static func trimmed(_ text: String?) -> String? {
        guard let text else { return nil }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    public static func dedupeStrings(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for value in values {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if seen.insert(trimmed).inserted { result.append(trimmed) }
        }
        return result
    }

    public static func dedupePlatformNames(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for value in values {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if seen.insert(trimmed.lowercased()).inserted { result.append(trimmed) }
        }
        return result
    }
}

// MARK: - Game validation

public enum GameValidator {
    public static func validate(_ game: Game) -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        func fail(_ field: String, _ message: String) { issues.append(.init(field: field, message: message)) }

        if !Validators.isCanonicalUUID(game.id) { fail("id", "必须是规范的小写 UUID") }

        if game.source == .steam {
            if Validators.trimmed(game.sourceGameId) == nil { fail("sourceGameId", "Steam 游戏必须带平台 ID") }
        } else if let sourceGameId = game.sourceGameId, !sourceGameId.isEmpty {
            fail("sourceGameId", "本地游戏不能带平台 ID")
        }

        let trimmedTitle = game.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedTitle.isEmpty { fail("title", "标题不能为空") }
        if validatorsCount(trimmedTitle) > 300 { fail("title", "标题最多 300 个字符") }
        if Validators.hasControlCharacters(trimmedTitle) { fail("title", "标题不能包含控制字符") }
        if game.normalizedTitle != NormalizeTitle.apply(game.title) {
            fail("normalizedTitle", "必须等于标题的规范化形式")
        }

        if let rating = game.rating {
            if !rating.isFinite { fail("rating", "必须是有限数字") }
            if rating < 0 || rating > 10 { fail("rating", "必须在 0 到 10 之间") }
            if !Validators.isHalfStep(rating) { fail("rating", "必须是 0.5 的倍数") }
        }

        if game.platformNames.isEmpty { fail("platformNames", "至少需要一个平台") }
        for platform in game.platformNames where platform.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fail("platformNames", "平台名不能为空白")
        }
        if game.platformNames.count > 16 { fail("platformNames", "最多 16 个平台") }

        validateStringList("tags", game.tags, limit: 64, &issues)
        validateStringList("genres", game.genres, limit: 64, &issues)

        for (field, url) in [
            ("coverURL", game.coverURL),
            ("coverArtURL", game.coverArtURL),
            ("heroArtURL", game.heroArtURL),
            ("artworkSourceURL", game.artworkSourceURL),
        ] {
            guard let url else { continue }
            if url.count > 2048 { fail(field, "URL 最多 2048 个字符") }
            if !url.hasPrefix("https://") && !url.hasPrefix("http://") { fail(field, "必须是 http(s) URL") }
        }
        if let attribution = game.artworkAttribution, attribution.count > 200 {
            fail("artworkAttribution", "最多 200 个字符")
        }

        if let year = game.releaseYear, year < 1950 || year > 2200 {
            fail("releaseYear", "发行年份必须在 1950 到 2200 之间")
        }
        if let started = game.startedAt, !started.isValid() { fail("startedAt", "日期无效") }
        if let completed = game.completedAt, !completed.isValid() { fail("completedAt", "日期无效") }
        if let started = game.startedAt, let completed = game.completedAt, completed < started {
            fail("completedAt", "不能早于开始日期")
        }
        if game.status == .completed && game.completedAt == nil {
            fail("completedAt", "标记为已完成时必须填写完成日期")
        }

        if let notes = game.notes {
            if notes.count > 5000 { fail("notes", "备注最多 5000 个字符") }
            if Validators.hasControlCharacters(notes) { fail("notes", "备注不能包含控制字符") }
        }

        if game.importedPlaytimeSeconds < 0 { fail("importedPlaytimeSeconds", "不能为负数") }
        if game.importedPlaytimeSeconds > 0 && game.source != .steam {
            fail("importedPlaytimeSeconds", "只有平台导入的游戏才能带导入时长")
        }

        if game.createdAt.timeIntervalSince1970 == 0 { fail("createdAt", "创建时间不能为空") }
        if game.updatedAt < game.createdAt { fail("updatedAt", "不能早于创建时间") }

        validateFieldVersions(game.fieldVersions, allowed: Game.fieldNames, &issues)
        return issues
    }

    private static func validatorsCount(_ text: String) -> Int { text.count }

    static func validateStringList(_ field: String, _ values: [String], limit: Int, _ issues: inout [ValidationIssue]) {
        if values.count > limit {
            issues.append(.init(field: field, message: "最多 \(limit) 项"))
        }
        for value in values {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { issues.append(.init(field: field, message: "条目不能为空白")) }
            if value.count > 64 { issues.append(.init(field: field, message: "条目最多 64 个字符")) }
        }
    }

    static func validateFieldVersions(_ versions: [String: VersionStamp], allowed: [String], _ issues: inout [ValidationIssue]) {
        for (field, stamp) in versions {
            // Unknown field names belong to a newer schema and are preserved
            // verbatim, so they are not an error here.
            _ = allowed
            if stamp.counter == 0 {
                issues.append(.init(field: "fieldVersions.\(field)", message: "counter 必须 >= 1"))
            }
            if !Validators.isCanonicalDeviceId(stamp.deviceId) {
                issues.append(.init(field: "fieldVersions.\(field)", message: "deviceId 无效"))
            }
        }
    }
}

// MARK: - Session validation

public enum SessionValidator {
    public static func validate(_ session: PlaySession) -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        func fail(_ field: String, _ message: String) { issues.append(.init(field: field, message: message)) }

        if !Validators.isCanonicalUUID(session.id) { fail("id", "必须是规范的小写 UUID") }
        if !Validators.isCanonicalUUID(session.gameId) { fail("gameId", "必须是规范的小写 UUID") }
        if !session.playedOn.isValid() { fail("playedOn", "必须是有效日期") }
        if session.durationSeconds <= 0 { fail("durationSeconds", "必须大于 0") }
        if session.durationSeconds > PlaySession.maxDurationSeconds {
            fail("durationSeconds", "单次会话最多 7 天")
        }
        if let started = session.startedAt, let ended = session.endedAt {
            if ended <= started { fail("endedAt", "必须晚于开始时间") }
        }
        if session.endedAt != nil && session.startedAt == nil {
            fail("startedAt", "填写结束时间时必须填写开始时间")
        }
        if let started = session.startedAt {
            if started.timeIntervalSince1970 == 0 { fail("startedAt", "时间无效") }
            if started > Date().addingTimeInterval(48 * 3600) { fail("startedAt", "不能是未来时间") }
        }
        if let platform = session.platformName {
            let trimmed = platform.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { fail("platformName", "不能为空白") }
            if platform.count > 64 { fail("platformName", "最多 64 个字符") }
        }
        if let note = session.note {
            if note.count > 2000 { fail("note", "备注最多 2000 个字符") }
            if Validators.hasControlCharacters(note) { fail("note", "备注不能包含控制字符") }
        }
        if session.createdAt.timeIntervalSince1970 == 0 { fail("createdAt", "创建时间不能为空") }
        if session.updatedAt < session.createdAt { fail("updatedAt", "不能早于创建时间") }

        GameValidator.validateFieldVersions(session.fieldVersions, allowed: PlaySession.fieldNames, &issues)
        return issues
    }
}

// MARK: - Payload validation

/// Validates a single payload field in isolation, matching the Go server.
/// Unknown fields are accepted so a newer client's data is never rejected by an
/// older one; known fields must satisfy their type and range contract.
public enum PayloadValidator {
    public static func validate(entityType: EntityType, payload: [String: JSONValue]) -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        for (field, value) in payload {
            guard let message = validateField(entityType: entityType, field: field, value: value) else { continue }
            issues.append(.init(field: field, message: message))
        }
        return issues
    }

    /// Returns an error message, or nil when the field is acceptable.
    public static func validateField(entityType: EntityType, field: String, value: JSONValue) -> String? {
        switch entityType {
        case .game: return validateGameField(field, value)
        case .playSession: return validateSessionField(field, value)
        }
    }

    private static func validateGameField(_ field: String, _ value: JSONValue) -> String? {
        switch field {
        case "title":
            guard let title = value.stringValue else { return "必须是字符串" }
            if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "不能为空" }
            if title.count > 300 { return "最多 300 个字符" }
            if Validators.hasControlCharacters(title) { return "不能包含控制字符" }
            return nil
        case "normalizedTitle":
            guard let normalized = value.stringValue else { return "必须是字符串" }
            if normalized != NormalizeTitle.apply(normalized) { return "必须已规范化" }
            return nil
        case "status":
            guard let raw = value.stringValue, GameStatus(rawValue: raw) != nil else { return "未知状态" }
            return nil
        case "source":
            guard let raw = value.stringValue, GameSource(rawValue: raw) != nil else { return "未知来源" }
            return nil
        case "sourceGameId", "note", "notes", "platformName":
            if value.isNull { return nil }
            if value.stringValue == nil { return "必须是字符串或 null" }
            if case .string(let text) = value, text.count > (field == "notes" ? 5000 : 2048) {
                return "内容过长"
            }
            return nil
        case "coverURL", "coverArtURL", "heroArtURL", "artworkSourceURL":
            if value.isNull { return nil }
            guard let url = value.stringValue else { return "必须是字符串或 null" }
            if url.count > 2048 { return "过长" }
            if !url.hasPrefix("https://") && !url.hasPrefix("http://") { return "必须是 http(s) URL" }
            return nil
        case "artworkAttribution":
            if value.isNull { return nil }
            guard let text = value.stringValue else { return "必须是字符串或 null" }
            if text.count > 200 { return "最多 200 个字符" }
            return nil
        case "platformNames", "tags", "genres":
            if value.isNull { return "不能为 null" }
            guard let values = value.arrayValue else { return "必须是字符串数组" }
            let limit = field == "platformNames" ? 16 : 64
            if values.count > limit { return "最多 \(limit) 项" }
            for item in values {
                guard let text = item.stringValue else { return "条目必须是字符串" }
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "条目不能为空白" }
                if text.count > 64 { return "条目最多 64 个字符" }
            }
            return nil
        case "rating":
            if value.isNull { return nil }
            guard let rating = value.doubleValue else { return "必须是数字或 null" }
            if rating < 0 || rating > 10 { return "必须在 0 到 10 之间" }
            if !Validators.isHalfStep(rating) { return "必须是 0.5 的倍数" }
            return nil
        case "releaseYear":
            if value.isNull { return nil }
            guard let year = value.intValue else { return "必须是整数或 null" }
            if year < 1950 || year > 2200 { return "必须在 1950 到 2200 之间" }
            return nil
        case "startedAt", "completedAt":
            if value.isNull { return nil }
            guard let raw = value.stringValue, CivilDate(raw) != nil else { return "必须是 YYYY-MM-DD" }
            return nil
        case "importedPlaytimeSeconds":
            guard let seconds = value.intValue else { return "必须是整数" }
            if seconds < 0 { return "不能为负数" }
            return nil
        case "deletedAt":
            if value.isNull { return nil }
            guard let raw = value.stringValue, VeyoraJSON.parse(raw) != nil else { return "必须是 RFC 3339 时间或 null" }
            return nil
        default:
            return nil // Unknown fields are preserved for forward compatibility.
        }
    }

    private static func validateSessionField(_ field: String, _ value: JSONValue) -> String? {
        switch field {
        case "gameId":
            guard let id = value.stringValue, Validators.isCanonicalUUID(id) else { return "必须是规范 UUID" }
            return nil
        case "playedOn":
            guard let raw = value.stringValue, CivilDate(raw) != nil else { return "必须是 YYYY-MM-DD" }
            return nil
        case "startedAt", "endedAt", "deletedAt":
            if value.isNull { return nil }
            guard let raw = value.stringValue, VeyoraJSON.parse(raw) != nil else { return "必须是 RFC 3339 时间或 null" }
            return nil
        case "durationSeconds":
            guard let seconds = value.intValue else { return "必须是整数" }
            if seconds <= 0 { return "必须大于 0" }
            if seconds > PlaySession.maxDurationSeconds { return "单次会话最多 7 天" }
            return nil
        case "platformName":
            if value.isNull { return nil }
            guard let text = value.stringValue else { return "必须是字符串或 null" }
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "不能为空白" }
            if text.count > 64 { return "最多 64 个字符" }
            return nil
        case "note":
            if value.isNull { return nil }
            guard let text = value.stringValue else { return "必须是字符串或 null" }
            if text.count > 2000 { return "最多 2000 个字符" }
            if Validators.hasControlCharacters(text) { return "不能包含控制字符" }
            return nil
        default:
            return nil
        }
    }
}
