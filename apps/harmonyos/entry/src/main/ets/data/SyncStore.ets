import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { ChangeOperation, ConflictRecord, EntityRecord, Game, PlaySession, SCHEMA_VERSION } from '../domain/Models';
import { MergeEngine, MergeOutcome, extraFields } from '../domain/MergeEngine';
import { VersionStamp, maxCounter } from '../domain/VersionStamp';
import { FileSnapshot } from '../services/sync/file/Manifest';
import { SnapshotCodec } from '../services/sync/file/Manifest';
import { Database } from './Database';
import { Settings } from './Settings';
import { nowIso } from '../domain/Time';
import {
  loadGameRecord, loadSessionRecord, parseVersions, saveGame, saveSession, gameFromResult, sessionFromResult
} from './Rows';

/** Outbox, applied-operation log, conflicts and the sync cursor. */
export class SyncStore {
  static async nextSequence(store: relationalStore.RdbStore, deviceId: string): Promise<number> {
    const clock: number = await Settings.localClock(store);
    const result: relationalStore.ResultSet = await store.querySql(
      'SELECT MAX(sequence) AS seq FROM change_operations WHERE device_id = ?', [deviceId]
    );
    let max: number = 0;
    try {
      if (result.goToFirstRow()) {
        const index: number = result.getColumnIndex('seq');
        if (!result.isColumnNull(index)) {
          max = result.getLong(index);
        }
      }
    } finally {
      result.close();
    }
    const next: number = Math.max(clock, max) + 1;
    await Settings.setLocalClock(store, next);
    return next;
  }

  static async enqueue(store: relationalStore.RdbStore, operation: ChangeOperation): Promise<void> {
    const values: relationalStore.ValuesBucket = {
      'op_id': operation.opId,
      'device_id': operation.deviceId,
      'sequence': operation.sequence,
      'entity_type': operation.entityType,
      'entity_id': operation.entityId,
      'operation': operation.operation,
      'payload': JSON.stringify(operation.payload),
      'field_versions': JSON.stringify(operation.fieldVersions),
      'created_at': operation.createdAt,
      'uploaded_at': null,
      'reject_reason': null
    };
    await store.insert('change_operations', values);
  }

  static async pendingOperations(context: common.Context, limit: number): Promise<ChangeOperation[]> {
    const store: relationalStore.RdbStore = await Database.get(context);
    const predicates = new relationalStore.RdbPredicates('change_operations');
    predicates.isNull('uploaded_at');
    predicates.orderByAsc('sequence');
    predicates.limitAs(limit);
    const result: relationalStore.ResultSet = await store.query(predicates);
    const operations: ChangeOperation[] = [];
    try {
      while (result.goToNextRow()) {
        operations.push(SyncStore.operationFromRow(result));
      }
    } finally {
      result.close();
    }
    return operations;
  }

  static operationFromRow(result: relationalStore.ResultSet): ChangeOperation {
    const payloadText: string = result.getString(result.getColumnIndex('payload'));
    const versionsText: string = result.getString(result.getColumnIndex('field_versions'));
    return {
      opId: result.getString(result.getColumnIndex('op_id')),
      deviceId: result.getString(result.getColumnIndex('device_id')),
      sequence: result.getLong(result.getColumnIndex('sequence')),
      entityType: result.getString(result.getColumnIndex('entity_type')),
      entityId: result.getString(result.getColumnIndex('entity_id')),
      operation: result.getString(result.getColumnIndex('operation')),
      payload: JSON.parse(payloadText) as Record<string, string>,
      fieldVersions: parseVersions(versionsText),
      createdAt: result.getString(result.getColumnIndex('created_at')),
      schemaVersion: SCHEMA_VERSION
    };
  }

  static async pendingCount(context: common.Context): Promise<number> {
    const store: relationalStore.RdbStore = await Database.get(context);
    return SyncStore.count(store, 'SELECT COUNT(1) AS count FROM change_operations WHERE uploaded_at IS NULL');
  }

  static async rejectedCount(context: common.Context): Promise<number> {
    const store: relationalStore.RdbStore = await Database.get(context);
    return SyncStore.count(store, 'SELECT COUNT(1) AS count FROM change_operations WHERE reject_reason IS NOT NULL');
  }

  private static async count(store: relationalStore.RdbStore, sql: string): Promise<number> {
    const result: relationalStore.ResultSet = await store.querySql(sql);
    try {
      if (result.goToFirstRow()) {
        return result.getLong(result.getColumnIndex('count'));
      }
      return 0;
    } finally {
      result.close();
    }
  }

  static async markUploaded(
    context: common.Context,
    opIds: string[],
    rejections: Record<string, string>
  ): Promise<void> {
    if (opIds.length === 0) {
      return;
    }
    const store: relationalStore.RdbStore = await Database.get(context);
    await store.beginTransaction();
    try {
      const now: string = nowIso();
      for (let i = 0; i < opIds.length; i++) {
        const opId: string = opIds[i];
        const reason: string | undefined = rejections[opId];
        const values: relationalStore.ValuesBucket = {
          'uploaded_at': now,
          'reject_reason': reason === undefined ? null : reason
        };
        const predicates = new relationalStore.RdbPredicates('change_operations');
        predicates.equalTo('op_id', opId);
        await store.update(values, predicates);
      }
      await store.commit();
    } catch (error) {
      await store.rollBack();
      throw error as Error;
    }
  }

  /** Applies one pulled operation; returns null when it had already been applied. */
  static async applyRemote(context: common.Context, operation: ChangeOperation): Promise<MergeOutcome | null> {
    const store: relationalStore.RdbStore = await Database.get(context);
    await store.beginTransaction();
    try {
      if (await SyncStore.wasApplied(store, operation.opId)) {
        await store.rollBack();
        return null;
      }
      const existing: EntityRecord | null = operation.entityType === 'game'
        ? await loadGameRecord(store, operation.entityId)
        : await loadSessionRecord(store, operation.entityId);

      const outcome: MergeOutcome = MergeEngine.apply(operation, existing);
      const extras: Record<string, string> = extraFields(outcome.record);
      if (operation.entityType === 'game') {
        await saveGame(store, MergeEngine.recordToGame(outcome.record), extras);
      } else {
        await saveSession(store, MergeEngine.recordToSession(outcome.record), extras);
      }

      for (let i = 0; i < outcome.conflicts.length; i++) {
        await SyncStore.insertConflict(store, outcome.conflicts[i]);
      }

      const applied: relationalStore.ValuesBucket = { 'op_id': operation.opId, 'applied_at': nowIso() };
      await store.insert('applied_operations', applied, relationalStore.ConflictResolution.ON_CONFLICT_IGNORE);

      const cursor: Record<string, number> = await SyncStore.cursorIn(store);
      const current: number = cursor[operation.deviceId] === undefined ? 0 : cursor[operation.deviceId];
      if (operation.sequence > current) {
        cursor[operation.deviceId] = operation.sequence;
      }
      await Settings.setIn(store, 'sync.cursor', JSON.stringify(cursor));

      const observed: number = Math.max(operation.sequence, maxCounter(operation.fieldVersions));
      const clock: number = await Settings.localClock(store);
      if (observed > clock) {
        await Settings.setLocalClock(store, observed);
      }

      await store.commit();
      return outcome;
    } catch (error) {
      await store.rollBack();
      throw error as Error;
    }
  }

  private static async wasApplied(store: relationalStore.RdbStore, opId: string): Promise<boolean> {
    const predicates = new relationalStore.RdbPredicates('applied_operations');
    predicates.equalTo('op_id', opId);
    const result: relationalStore.ResultSet = await store.query(predicates, ['op_id']);
    try {
      return result.goToFirstRow();
    } finally {
      result.close();
    }
  }

  static async insertConflict(store: relationalStore.RdbStore, conflict: ConflictRecord): Promise<void> {
    const values: relationalStore.ValuesBucket = {
      'id': conflict.id,
      'entity_type': conflict.entityType,
      'entity_id': conflict.entityId,
      'field': conflict.field,
      'local_value': conflict.localValue,
      'remote_value': conflict.remoteValue,
      'winner': conflict.winner,
      'local_version': JSON.stringify(conflict.localVersion),
      'remote_version': JSON.stringify(conflict.remoteVersion),
      'resolution': conflict.resolution,
      'created_at': conflict.createdAt
    };
    await store.insert('conflicts', values, relationalStore.ConflictResolution.ON_CONFLICT_IGNORE);
  }

  static async conflicts(context: common.Context, unresolvedOnly: boolean): Promise<ConflictRecord[]> {
    const store: relationalStore.RdbStore = await Database.get(context);
    const predicates = new relationalStore.RdbPredicates('conflicts');
    if (unresolvedOnly) {
      predicates.equalTo('resolution', 'unresolved');
    }
    predicates.orderByAsc('created_at');
    const result: relationalStore.ResultSet = await store.query(predicates);
    const conflicts: ConflictRecord[] = [];
    try {
      while (result.goToNextRow()) {
        conflicts.push({
          id: result.getString(result.getColumnIndex('id')),
          entityType: result.getString(result.getColumnIndex('entity_type')),
          entityId: result.getString(result.getColumnIndex('entity_id')),
          field: result.getString(result.getColumnIndex('field')),
          localValue: result.getString(result.getColumnIndex('local_value')),
          remoteValue: result.getString(result.getColumnIndex('remote_value')),
          winner: result.getString(result.getColumnIndex('winner')),
          localVersion: JSON.parse(result.getString(result.getColumnIndex('local_version'))) as VersionStamp,
          remoteVersion: JSON.parse(result.getString(result.getColumnIndex('remote_version'))) as VersionStamp,
          resolution: result.getString(result.getColumnIndex('resolution')),
          createdAt: result.getString(result.getColumnIndex('created_at'))
        });
      }
    } finally {
      result.close();
    }
    return conflicts;
  }

  static async markResolved(context: common.Context, id: string, resolution: string): Promise<void> {
    const store: relationalStore.RdbStore = await Database.get(context);
    const values: relationalStore.ValuesBucket = { 'resolution': resolution };
    const predicates = new relationalStore.RdbPredicates('conflicts');
    predicates.equalTo('id', id);
    await store.update(values, predicates);
  }

  static async unresolvedConflictCount(context: common.Context): Promise<number> {
    const store: relationalStore.RdbStore = await Database.get(context);
    return SyncStore.count(store, "SELECT COUNT(1) AS count FROM conflicts WHERE resolution = 'unresolved'");
  }

  // MARK: - Sync state

  static async cursorIn(store: relationalStore.RdbStore): Promise<Record<string, number>> {
    const text: string | null = await Settings.getFrom(store, 'sync.cursor');
    if (text === null || text.length === 0) {
      return {};
    }
    try {
      return JSON.parse(text) as Record<string, number>;
    } catch (error) {
      return {};
    }
  }

  static async cursor(context: common.Context): Promise<Record<string, number>> {
    const store: relationalStore.RdbStore = await Database.get(context);
    return SyncStore.cursorIn(store);
  }

  static async setCursor(context: common.Context, cursor: Record<string, number>): Promise<void> {
    await Settings.set(context, 'sync.cursor', JSON.stringify(cursor));
  }

  static async resumeToken(context: common.Context): Promise<string> {
    return Settings.getOr(context, 'sync.resume', '');
  }

  static async setResumeToken(context: common.Context, token: string): Promise<void> {
    await Settings.set(context, 'sync.resume', token.length === 0 ? null : token);
  }

  static async lastSyncAt(context: common.Context): Promise<string | null> {
    return Settings.get(context, 'sync.lastSyncAt');
  }

  static async recordSuccess(context: common.Context): Promise<void> {
    await Settings.set(context, 'sync.lastSyncAt', nowIso());
    await Settings.set(context, 'sync.lastError', null);
  }

  static async recordFailure(context: common.Context, message: string): Promise<void> {
    await Settings.set(context, 'sync.lastError', message);
  }

  static async lastError(context: common.Context): Promise<string | null> {
    return Settings.get(context, 'sync.lastError');
  }

  static async isRegistered(context: common.Context): Promise<boolean> {
    return (await Settings.getOr(context, 'sync.deviceRegistered', '0')) === '1';
  }

  static async setRegistered(context: common.Context, registered: boolean): Promise<void> {
    await Settings.set(context, 'sync.deviceRegistered', registered ? '1' : null);
  }

  static async gameCount(context: common.Context): Promise<number> {
    const store: relationalStore.RdbStore = await Database.get(context);
    return SyncStore.count(store, 'SELECT COUNT(1) AS count FROM games WHERE deleted_at IS NULL');
  }

  // MARK: - Snapshot bootstrap (S3 / WebDAV)

  /** True only when this install never held data; snapshots may only replace that. */
  static async isEmptyForBootstrap(context: common.Context): Promise<boolean> {
    const store: relationalStore.RdbStore = await Database.get(context);
    const tables: string[] = ['games', 'play_sessions', 'change_operations', 'applied_operations'];
    for (let i = 0; i < tables.length; i++) {
      const count: number = await SyncStore.count(store, `SELECT COUNT(1) AS count FROM ${tables[i]}`);
      if (count > 0) {
        return false;
      }
    }
    return true;
  }

  /** Materialized state used when this device writes a snapshot. */
  static async localSnapshot(context: common.Context): Promise<LocalSnapshot> {
    const store: relationalStore.RdbStore = await Database.get(context);
    const cursor: Record<string, number> = await SyncStore.cursorIn(store);
    const games: Game[] = [];
    const gameRows: relationalStore.ResultSet = await store.querySql('SELECT * FROM games ORDER BY updated_at DESC');
    try {
      while (gameRows.goToNextRow()) {
        games.push(gameFromResult(gameRows));
      }
    } finally {
      gameRows.close();
    }
    const sessions: PlaySession[] = [];
    const sessionRows: relationalStore.ResultSet = await store.querySql(
      'SELECT * FROM play_sessions ORDER BY played_on DESC, created_at DESC'
    );
    try {
      while (sessionRows.goToNextRow()) {
        sessions.push(sessionFromResult(sessionRows));
      }
    } finally {
      sessionRows.close();
    }
    return { cursor: cursor, games: games, sessions: sessions };
  }

  /** Imports a bootstrap snapshot without generating local change operations. */
  static async importSnapshot(context: common.Context, snapshot: FileSnapshot): Promise<void> {
    const store: relationalStore.RdbStore = await Database.get(context);
    await store.beginTransaction();
    try {
      for (let i = 0; i < snapshot.games.length; i++) {
        await saveGame(store, snapshot.games[i], {});
      }
      for (let i = 0; i < snapshot.sessions.length; i++) {
        await saveSession(store, snapshot.sessions[i], {});
      }
      const cursor: Record<string, number> = await SyncStore.cursorIn(store);
      const keys: string[] = Object.keys(snapshot.cursor);
      for (let i = 0; i < keys.length; i++) {
        const value: number = snapshot.cursor[keys[i]];
        const current: number = cursor[keys[i]] === undefined ? 0 : cursor[keys[i]];
        if (value > current) {
          cursor[keys[i]] = value;
        }
      }
      await Settings.setIn(store, 'sync.cursor', JSON.stringify(cursor));
      const observed: number = SnapshotCodec.maxCounter(snapshot);
      const clock: number = await Settings.localClock(store);
      if (observed > clock) {
        await Settings.setLocalClock(store, observed);
      }
      await Settings.setIn(store, 'sync.snapshotImportedAt', nowIso());
      await store.commit();
    } catch (error) {
      await store.rollBack();
      throw error as Error;
    }
  }

  static async serverURL(context: common.Context): Promise<string> {
    return Settings.getOr(context, 'sync.serverURL', '');
  }

  static async setServerURL(context: common.Context, url: string | null): Promise<void> {
    await Settings.set(context, 'sync.serverURL', url);
  }
}

export { gameFromResult, sessionFromResult };

/** Materialized state handed to a file backend when it writes a snapshot. */
export interface LocalSnapshot {
  cursor: Record<string, number>;
  games: Game[];
  sessions: PlaySession[];
}
