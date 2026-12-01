import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { Database } from './Database';

/**
 * Key/value settings and sync state. Stored in SQLite rather than Preferences so
 * the cursor, logical clock and outbox live in one transactionally consistent
 * database.
 */
export class Settings {
  static async get(context: common.Context, key: string): Promise<string | null> {
    const store: relationalStore.RdbStore = await Database.get(context);
    return Settings.getFrom(store, key);
  }

  static async getOr(context: common.Context, key: string, fallback: string): Promise<string> {
    const value: string | null = await Settings.get(context, key);
    return value === null ? fallback : value;
  }

  static async set(context: common.Context, key: string, value: string | null): Promise<void> {
    const store: relationalStore.RdbStore = await Database.get(context);
    await Settings.setIn(store, key, value);
  }

  static async ensure(context: common.Context, key: string, factory: () => string): Promise<string> {
    const existing: string | null = await Settings.get(context, key);
    if (existing !== null && existing.length > 0) {
      return existing;
    }
    const value: string = factory();
    await Settings.set(context, key, value);
    return value;
  }

  static async getNumber(context: common.Context, key: string, fallback: number): Promise<number> {
    const value: string | null = await Settings.get(context, key);
    if (value === null) {
      return fallback;
    }
    const parsed: number = Number(value);
    return Number.isNaN(parsed) ? fallback : parsed;
  }

  static async setNumber(context: common.Context, key: string, value: number): Promise<void> {
    await Settings.set(context, key, value.toString());
  }

  // MARK: - Transaction-scoped helpers

  static async getFrom(store: relationalStore.RdbStore, key: string): Promise<string | null> {
    const predicates = new relationalStore.RdbPredicates('settings');
    predicates.equalTo('key', key);
    const result: relationalStore.ResultSet = await store.query(predicates, ['value']);
    try {
      if (result.goToFirstRow()) {
        return result.getString(result.getColumnIndex('value'));
      }
      return null;
    } finally {
      result.close();
    }
  }

  static async setIn(store: relationalStore.RdbStore, key: string, value: string | null): Promise<void> {
    if (value === null) {
      const predicates = new relationalStore.RdbPredicates('settings');
      predicates.equalTo('key', key);
      await store.delete(predicates);
      return;
    }
    const bucket: relationalStore.ValuesBucket = { 'key': key, 'value': value };
    await store.insert('settings', bucket, relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
  }

  static async numberIn(store: relationalStore.RdbStore, key: string, fallback: number): Promise<number> {
    const value: string | null = await Settings.getFrom(store, key);
    if (value === null) {
      return fallback;
    }
    const parsed: number = Number(value);
    return Number.isNaN(parsed) ? fallback : parsed;
  }

  static async localClock(store: relationalStore.RdbStore): Promise<number> {
    return Settings.numberIn(store, 'local.clock', 0);
  }

  static async setLocalClock(store: relationalStore.RdbStore, value: number): Promise<void> {
    await Settings.setIn(store, 'local.clock', value.toString());
  }
}
