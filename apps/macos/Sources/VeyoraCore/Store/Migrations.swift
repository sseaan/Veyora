import Foundation

/// Versioned schema migrations. Each entry is applied in its own transaction and
/// `PRAGMA user_version` records the result, mirroring the server.
///
/// A database written by a newer client is refused instead of being opened in an
/// unknown state; the user is told to update the app. Downgrades never mutate
/// data they do not understand.
public enum Migrations {
    public static let all: [[String]] = [
        // v1
        [
            """
            CREATE TABLE IF NOT EXISTS settings (
                key   TEXT PRIMARY KEY,
                value TEXT NOT NULL
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS devices (
                device_id    TEXT PRIMARY KEY,
                display_name TEXT NOT NULL,
                platform     TEXT NOT NULL,
                created_at   TEXT NOT NULL
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS games (
                id                        TEXT PRIMARY KEY,
                source                    TEXT NOT NULL,
                source_game_id            TEXT,
                title                     TEXT NOT NULL,
                normalized_title          TEXT NOT NULL,
                cover_url                 TEXT,
                platform_names            TEXT NOT NULL,
                status                    TEXT NOT NULL,
                rating                    REAL,
                tags                      TEXT NOT NULL,
                genres                    TEXT NOT NULL,
                release_year              INTEGER,
                started_at                TEXT,
                completed_at              TEXT,
                notes                     TEXT,
                imported_playtime_seconds INTEGER NOT NULL DEFAULT 0,
                created_at                TEXT NOT NULL,
                updated_at                TEXT NOT NULL,
                deleted_at                TEXT,
                field_versions            TEXT NOT NULL,
                extra_fields              TEXT NOT NULL DEFAULT '{}'
            )
            """,
            "CREATE INDEX IF NOT EXISTS idx_games_updated ON games(updated_at)",
            "CREATE INDEX IF NOT EXISTS idx_games_deleted ON games(deleted_at)",
            "CREATE INDEX IF NOT EXISTS idx_games_normalized_title ON games(normalized_title)",
            """
            CREATE TABLE IF NOT EXISTS play_sessions (
                id              TEXT PRIMARY KEY,
                game_id         TEXT NOT NULL,
                played_on       TEXT NOT NULL,
                started_at      TEXT,
                ended_at        TEXT,
                duration_seconds INTEGER NOT NULL,
                platform_name   TEXT,
                note            TEXT,
                created_at      TEXT NOT NULL,
                updated_at      TEXT NOT NULL,
                deleted_at      TEXT,
                field_versions  TEXT NOT NULL,
                extra_fields    TEXT NOT NULL DEFAULT '{}'
            )
            """,
            "CREATE INDEX IF NOT EXISTS idx_sessions_game ON play_sessions(game_id)",
            "CREATE INDEX IF NOT EXISTS idx_sessions_played_on ON play_sessions(played_on)",
            "CREATE INDEX IF NOT EXISTS idx_sessions_deleted ON play_sessions(deleted_at)",
            """
            CREATE TABLE IF NOT EXISTS change_operations (
                op_id          TEXT PRIMARY KEY,
                device_id      TEXT NOT NULL,
                sequence       INTEGER NOT NULL,
                entity_type    TEXT NOT NULL,
                entity_id      TEXT NOT NULL,
                operation      TEXT NOT NULL,
                payload        TEXT NOT NULL,
                field_versions TEXT NOT NULL,
                created_at     TEXT NOT NULL,
                uploaded_at    TEXT,
                reject_reason  TEXT
            )
            """,
            "CREATE UNIQUE INDEX IF NOT EXISTS idx_operations_sequence ON change_operations(device_id, sequence)",
            "CREATE INDEX IF NOT EXISTS idx_operations_pending ON change_operations(uploaded_at, sequence)",
            """
            CREATE TABLE IF NOT EXISTS applied_operations (
                op_id      TEXT PRIMARY KEY,
                applied_at TEXT NOT NULL
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS conflicts (
                id             TEXT PRIMARY KEY,
                entity_type    TEXT NOT NULL,
                entity_id      TEXT NOT NULL,
                field          TEXT NOT NULL,
                local_value    TEXT NOT NULL,
                remote_value   TEXT NOT NULL,
                winner         TEXT NOT NULL,
                local_version  TEXT NOT NULL,
                remote_version TEXT NOT NULL,
                resolution     TEXT NOT NULL,
                created_at     TEXT NOT NULL
            )
            """,
            "CREATE INDEX IF NOT EXISTS idx_conflicts_resolution ON conflicts(resolution)",
            "CREATE INDEX IF NOT EXISTS idx_conflicts_entity ON conflicts(entity_type, entity_id)",
        ],
        // v2: user-selected artwork (synced) and Steam import bookkeeping (local)
        [
            "ALTER TABLE games ADD COLUMN cover_art_url TEXT",
            "ALTER TABLE games ADD COLUMN hero_art_url TEXT",
            "ALTER TABLE games ADD COLUMN artwork_attribution TEXT",
            "ALTER TABLE games ADD COLUMN artwork_source_url TEXT",
            "ALTER TABLE games ADD COLUMN steam_title_at_import TEXT",
            "ALTER TABLE games ADD COLUMN steam_metadata_at TEXT",
        ],
    ]

    public static func migrate(_ database: SQLiteDatabase) throws {
        let current = try Int(database.userVersion)
        guard current <= all.count else {
            throw SQLiteError(
                code: 1,
                message: "数据库 schema 版本 \(current) 高于此版本 App 支持的 \(all.count)，请升级 Veyora"
            )
        }
        guard current < all.count else { return }
        for version in current..<all.count {
            try database.transaction {
                for statement in all[version] {
                    try database.execute(statement)
                }
                try database.setUserVersion(Int32(version + 1))
            }
        }
    }

    public static var latestVersion: Int { all.count }
}
