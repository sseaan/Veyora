import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { Game } from '../domain/Models';
import { Database } from './Database';
import { gameFromResult } from './Rows';
import { Settings } from './Settings';
import { nowIso } from '../domain/Time';

/**
 * Steam-specific local columns. These are device-local bookkeeping: the title
 * marker protects user edits and the metadata timestamp drives the 7-day cache.
 */
export class SteamStore {
  static async gameBySteamId(context: common.Context, appId: string): Promise<Game | null> {
    const store: relationalStore.RdbStore = await Database.get(context);
    const predicates = new relationalStore.RdbPredicates('games');
    predicates.equalTo('source', 'steam');
    predicates.equalTo('source_game_id', appId);
    const result: relationalStore.ResultSet = await store.query(predicates);
    try {
      if (!result.goToFirstRow()) {
        return null;
      }
      return gameFromResult(result);
    } finally {
      result.close();
    }
  }

  static async titleAtImport(context: common.Context, gameId: string): Promise<string | null> {
    const store: relationalStore.RdbStore = await Database.get(context);
    const result: relationalStore.ResultSet = await store.querySql(
      'SELECT steam_title_at_import FROM games WHERE id = ?', [gameId]
    );
    try {
      if (!result.goToFirstRow()) {
        return null;
      }
      const index: number = result.getColumnIndex('steam_title_at_import');
      if (index < 0 || result.isColumnNull(index)) {
        return null;
      }
      return result.getString(index);
    } finally {
      result.close();
    }
  }

  static async setTitleAtImport(context: common.Context, gameId: string, title: string): Promise<void> {
    const store: relationalStore.RdbStore = await Database.get(context);
    await store.executeSql('UPDATE games SET steam_title_at_import = ? WHERE id = ?', [title, gameId]);
  }

  static async metadataAt(context: common.Context, gameId: string): Promise<string | null> {
    const store: relationalStore.RdbStore = await Database.get(context);
    const result: relationalStore.ResultSet = await store.querySql(
      'SELECT steam_metadata_at FROM games WHERE id = ?', [gameId]
    );
    try {
      if (!result.goToFirstRow()) {
        return null;
      }
      const index: number = result.getColumnIndex('steam_metadata_at');
      if (index < 0 || result.isColumnNull(index)) {
        return null;
      }
      return result.getString(index);
    } finally {
      result.close();
    }
  }

  static async markMetadataFetched(context: common.Context, gameId: string): Promise<void> {
    const store: relationalStore.RdbStore = await Database.get(context);
    await store.executeSql('UPDATE games SET steam_metadata_at = ? WHERE id = ?', [nowIso(), gameId]);
  }

  static async saveLastReport(context: common.Context, json: string): Promise<void> {
    await Settings.set(context, 'steam.lastReport', json);
  }

  static async lastReport(context: common.Context): Promise<string | null> {
    return Settings.get(context, 'steam.lastReport');
  }
}
