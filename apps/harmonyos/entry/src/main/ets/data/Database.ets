import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

const DATABASE_NAME: string = 'veyora.db';
const DATABASE_VERSION: number = 2;

/**
 * Single RDB entry point with ordered migrations. A database written by a newer
 * build is refused instead of being opened in an unknown state.
 */
export class Database {
  private static store: relationalStore.RdbStore | null = null;
  private static opening: Promise<relationalStore.RdbStore> | null = null;

  static async get(context: common.Context): Promise<relationalStore.RdbStore> {
    if (Database.store !== null) {
      return Database.store;
    }
    if (Database.opening === null) {
      Database.opening = Database.open(context);
    }
    Database.store = await Database.opening;
    return Database.store;
  }

  private static async open(context: common.Context): Promise<relationalStore.RdbStore> {
    const store: relationalStore.RdbStore = await relationalStore.getRdbStore(context, {
      name: DATABASE_NAME,
      securityLevel: relationalStore.SecurityLevel.S1
    });
    if (store.version > DATABASE_VERSION) {
      throw new Error(`数据库 schema 版本 ${store.version} 高于此版本 App 支持的 ${DATABASE_VERSION}，请升级 Veyora`);
    }
    if (store.version < 1) {
      await Database.migrateV1(store);
      store.version = 1;
    }
    if (store.version < 2) {
      await Database.migrateV2(store);
      store.version = 2;
    }
    return store;
  }

  private static async migrateV1(store: relationalStore.RdbStore): Promise<void> {
    await store.executeSql(`CREATE TABLE IF NOT EXISTS settings (
      key TEXT PRIMARY KEY,
      value TEXT NOT NULL
    )`);

    await store.executeSql(`CREATE TABLE IF NOT EXISTS devices (
      device_id TEXT PRIMARY KEY,
      display_name TEXT NOT NULL,
      platform TEXT NOT NULL,
      created_at TEXT NOT NULL
    )`);

    await store.executeSql(`CREATE TABLE IF NOT EXISTS games (
      id TEXT PRIMARY KEY,
      source TEXT NOT NULL,
      source_game_id TEXT,
      title TEXT NOT NULL,
      normalized_title TEXT NOT NULL,
      cover_url TEXT,
      platform_names TEXT NOT NULL,
      status TEXT NOT NULL,
      rating REAL,
      tags TEXT NOT NULL,
      genres TEXT NOT NULL,
      release_year INTEGER,
      started_at TEXT,
      completed_at TEXT,
      notes TEXT,
      imported_playtime_seconds INTEGER NOT NULL DEFAULT 0,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      deleted_at TEXT,
      field_versions TEXT NOT NULL,
      extra_fields TEXT NOT NULL DEFAULT '{}'
    )`);
    await store.executeSql('CREATE INDEX IF NOT EXISTS idx_games_updated ON games(updated_at)');
    await store.executeSql('CREATE INDEX IF NOT EXISTS idx_games_deleted ON games(deleted_at)');

    await store.executeSql(`CREATE TABLE IF NOT EXISTS play_sessions (
      id TEXT PRIMARY KEY,
      game_id TEXT NOT NULL,
      played_on TEXT NOT NULL,
      started_at TEXT,
      ended_at TEXT,
      duration_seconds INTEGER NOT NULL,
      platform_name TEXT,
      note TEXT,
      created_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      deleted_at TEXT,
      field_versions TEXT NOT NULL,
      extra_fields TEXT NOT NULL DEFAULT '{}'
    )`);
    await store.executeSql('CREATE INDEX IF NOT EXISTS idx_sessions_game ON play_sessions(game_id)');
    await store.executeSql('CREATE INDEX IF NOT EXISTS idx_sessions_played_on ON play_sessions(played_on)');

    await store.executeSql(`CREATE TABLE IF NOT EXISTS change_operations (
      op_id TEXT PRIMARY KEY,
      device_id TEXT NOT NULL,
      sequence INTEGER NOT NULL,
      entity_type TEXT NOT NULL,
      entity_id TEXT NOT NULL,
      operation TEXT NOT NULL,
      payload TEXT NOT NULL,
      field_versions TEXT NOT NULL,
      created_at TEXT NOT NULL,
      uploaded_at TEXT,
      reject_reason TEXT
    )`);
    await store.executeSql('CREATE UNIQUE INDEX IF NOT EXISTS idx_operations_sequence ON change_operations(device_id, sequence)');
    await store.executeSql('CREATE INDEX IF NOT EXISTS idx_operations_pending ON change_operations(uploaded_at, sequence)');

    await store.executeSql(`CREATE TABLE IF NOT EXISTS applied_operations (
      op_id TEXT PRIMARY KEY,
      applied_at TEXT NOT NULL
    )`);

    await store.executeSql(`CREATE TABLE IF NOT EXISTS conflicts (
      id TEXT PRIMARY KEY,
      entity_type TEXT NOT NULL,
      entity_id TEXT NOT NULL,
      field TEXT NOT NULL,
      local_value TEXT NOT NULL,
      remote_value TEXT NOT NULL,
      winner TEXT NOT NULL,
      local_version TEXT NOT NULL,
      remote_version TEXT NOT NULL,
      resolution TEXT NOT NULL,
      created_at TEXT NOT NULL
    )`);
    await store.executeSql('CREATE INDEX IF NOT EXISTS idx_conflicts_resolution ON conflicts(resolution)');
  }

  private static async migrateV2(store: relationalStore.RdbStore): Promise<void> {
    await store.executeSql('ALTER TABLE games ADD COLUMN cover_art_url TEXT');
    await store.executeSql('ALTER TABLE games ADD COLUMN hero_art_url TEXT');
    await store.executeSql('ALTER TABLE games ADD COLUMN artwork_attribution TEXT');
    await store.executeSql('ALTER TABLE games ADD COLUMN artwork_source_url TEXT');
    await store.executeSql('ALTER TABLE games ADD COLUMN steam_title_at_import TEXT');
    await store.executeSql('ALTER TABLE games ADD COLUMN steam_metadata_at TEXT');
  }

  static latestVersion(): number {
    return DATABASE_VERSION;
  }
}
