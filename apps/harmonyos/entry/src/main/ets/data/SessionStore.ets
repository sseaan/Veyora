import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { ChangeOperation, PlaySession, SCHEMA_VERSION } from '../domain/Models';
import { ValidationError, validateSession } from '../domain/Validation';
import { encodeNullableString, encodeString } from '../domain/Json';
import { VersionStamp } from '../domain/VersionStamp';
import { extraFields } from '../domain/MergeEngine';
import { Database } from './Database';
import { DeviceIdentity } from './DeviceIdentity';
import { SyncStore } from './SyncStore';
import { loadSessionRecord, saveSession, sessionFromResult } from './Rows';
import { nowIso } from '../domain/Time';

export interface SessionDraft {
  gameId: string;
  playedOn: string;
  startedAt: string | null;
  endedAt: string | null;
  durationSeconds: number;
  platformName: string | null;
  note: string | null;
}

function withoutField(source: Record<string, string>, skip: string): Record<string, string> {
  const result: Record<string, string> = {};
  const keys: string[] = Object.keys(source);
  for (let i = 0; i < keys.length; i++) {
    if (keys[i] !== skip) {
      result[keys[i]] = source[keys[i]];
    }
  }
  return result;
}

export function emptySessionDraft(gameId: string, playedOn: string): SessionDraft {
  return {
    gameId: gameId,
    playedOn: playedOn,
    startedAt: null,
    endedAt: null,
    durationSeconds: 3600,
    platformName: null,
    note: null
  };
}

function cloneSession(session: PlaySession): PlaySession {
  return JSON.parse(JSON.stringify(session)) as PlaySession;
}

export function sessionPayloadText(session: PlaySession): Record<string, string> {
  const payload: Record<string, string> = {};
  payload['gameId'] = encodeString(session.gameId);
  payload['playedOn'] = encodeString(session.playedOn);
  payload['startedAt'] = encodeNullableString(session.startedAt);
  payload['endedAt'] = encodeNullableString(session.endedAt);
  payload['durationSeconds'] = JSON.stringify(session.durationSeconds);
  payload['platformName'] = encodeNullableString(session.platformName);
  payload['note'] = encodeNullableString(session.note);
  payload['deletedAt'] = encodeNullableString(session.deletedAt);
  return payload;
}

export class SessionStore {
  static async listByGame(
    context: common.Context,
    gameId: string,
    includeDeleted: boolean = false
  ): Promise<PlaySession[]> {
    const store: relationalStore.RdbStore = await Database.get(context);
    const predicates = new relationalStore.RdbPredicates('play_sessions');
    predicates.equalTo('game_id', gameId);
    if (!includeDeleted) {
      predicates.isNull('deleted_at');
    }
    predicates.orderByDesc('played_on');
    const result: relationalStore.ResultSet = await store.query(predicates);
    return SessionStore.consume(result);
  }

  static async listAll(context: common.Context, includeDeleted: boolean = false): Promise<PlaySession[]> {
    const store: relationalStore.RdbStore = await Database.get(context);
    const predicates = new relationalStore.RdbPredicates('play_sessions');
    if (!includeDeleted) {
      predicates.isNull('deleted_at');
    }
    predicates.orderByDesc('played_on');
    predicates.orderByDesc('created_at');
    const result: relationalStore.ResultSet = await store.query(predicates);
    return SessionStore.consume(result);
  }

  private static consume(result: relationalStore.ResultSet): PlaySession[] {
    const sessions: PlaySession[] = [];
    try {
      while (result.goToNextRow()) {
        sessions.push(sessionFromResult(result));
      }
    } finally {
      result.close();
    }
    return sessions;
  }

  static async get(context: common.Context, id: string): Promise<PlaySession | null> {
    const store: relationalStore.RdbStore = await Database.get(context);
    return SessionStore.getIn(store, id);
  }

  private static async getIn(store: relationalStore.RdbStore, id: string): Promise<PlaySession | null> {
    const predicates = new relationalStore.RdbPredicates('play_sessions');
    predicates.equalTo('id', id);
    const result: relationalStore.ResultSet = await store.query(predicates);
    try {
      if (!result.goToFirstRow()) {
        return null;
      }
      return sessionFromResult(result);
    } finally {
      result.close();
    }
  }

  static async create(context: common.Context, draft: SessionDraft): Promise<PlaySession> {
    const store: relationalStore.RdbStore = await Database.get(context);
    await store.beginTransaction();
    try {
      const now: string = nowIso();
      const session: PlaySession = {
        id: util.generateRandomUUID(true),
        gameId: draft.gameId,
        playedOn: draft.playedOn,
        startedAt: draft.startedAt,
        endedAt: draft.endedAt,
        durationSeconds: draft.durationSeconds,
        platformName: draft.platformName,
        note: draft.note,
        createdAt: now,
        updatedAt: now,
        deletedAt: null,
        fieldVersions: {}
      };
      const issues = validateSession(session);
      if (issues.length > 0) {
        throw new ValidationError(issues);
      }
      const payload: Record<string, string> = withoutField(sessionPayloadText(session), 'deletedAt');
      const sequence: number = await SyncStore.nextSequence(store, DeviceIdentity.deviceId());
      const stamp: VersionStamp = { deviceId: DeviceIdentity.deviceId(), counter: sequence };
      const payloadKeys: string[] = Object.keys(payload);
      for (let i = 0; i < payloadKeys.length; i++) {
        session.fieldVersions[payloadKeys[i]] = stamp;
      }
      await saveSession(store, session, {});
      const operation: ChangeOperation = {
        opId: util.generateRandomUUID(true),
        deviceId: DeviceIdentity.deviceId(),
        sequence: sequence,
        entityType: 'playSession',
        entityId: session.id,
        operation: 'create',
        payload: payload,
        fieldVersions: session.fieldVersions,
        createdAt: now,
        schemaVersion: SCHEMA_VERSION
      };
      await SyncStore.enqueue(store, operation);
      await store.commit();
      return session;
    } catch (error) {
      await store.rollBack();
      throw error as Error;
    }
  }

  static async update(
    context: common.Context,
    id: string,
    mutate: (session: PlaySession) => void
  ): Promise<PlaySession> {
    const store: relationalStore.RdbStore = await Database.get(context);
    await store.beginTransaction();
    try {
      const existing: PlaySession | null = await SessionStore.getIn(store, id);
      if (existing === null) {
        throw new ValidationError([{ field: 'id', message: '会话不存在' }]);
      }
      const before: PlaySession = cloneSession(existing);
      const after: PlaySession = cloneSession(existing);
      mutate(after);
      const issues = validateSession(after);
      if (issues.length > 0) {
        throw new ValidationError(issues);
      }
      const changed: Record<string, string> = SessionStore.changed(before, after);
      const changedKeys: string[] = Object.keys(changed);
      if (changedKeys.length === 0) {
        await store.commit();
        return after;
      }
      const sequence: number = await SyncStore.nextSequence(store, DeviceIdentity.deviceId());
      const stamp: VersionStamp = { deviceId: DeviceIdentity.deviceId(), counter: sequence };
      const versions: Record<string, VersionStamp> = {};
      for (let i = 0; i < changedKeys.length; i++) {
        after.fieldVersions[changedKeys[i]] = stamp;
        versions[changedKeys[i]] = stamp;
      }
      after.updatedAt = nowIso();
      const record = await loadSessionRecord(store, id);
      const extras: Record<string, string> = record === null ? {} : extraFields(record);
      await saveSession(store, after, extras);
      const operation: ChangeOperation = {
        opId: util.generateRandomUUID(true),
        deviceId: DeviceIdentity.deviceId(),
        sequence: sequence,
        entityType: 'playSession',
        entityId: id,
        operation: 'update',
        payload: changed,
        fieldVersions: versions,
        createdAt: after.updatedAt,
        schemaVersion: SCHEMA_VERSION
      };
      await SyncStore.enqueue(store, operation);
      await store.commit();
      return after;
    } catch (error) {
      await store.rollBack();
      throw error as Error;
    }
  }

  static async remove(context: common.Context, id: string): Promise<void> {
    const store: relationalStore.RdbStore = await Database.get(context);
    await store.beginTransaction();
    try {
      const existing: PlaySession | null = await SessionStore.getIn(store, id);
      if (existing === null || existing.deletedAt !== null) {
        await store.commit();
        return;
      }
      const sequence: number = await SyncStore.nextSequence(store, DeviceIdentity.deviceId());
      const stamp: VersionStamp = { deviceId: DeviceIdentity.deviceId(), counter: sequence };
      const now: string = nowIso();
      const session: PlaySession = cloneSession(existing);
      session.deletedAt = now;
      session.updatedAt = now;
      session.fieldVersions['deletedAt'] = stamp;
      const record = await loadSessionRecord(store, id);
      const extras: Record<string, string> = record === null ? {} : extraFields(record);
      await saveSession(store, session, extras);
      const operation: ChangeOperation = {
        opId: util.generateRandomUUID(true),
        deviceId: DeviceIdentity.deviceId(),
        sequence: sequence,
        entityType: 'playSession',
        entityId: id,
        operation: 'delete',
        payload: {},
        fieldVersions: {},
        createdAt: now,
        schemaVersion: SCHEMA_VERSION
      };
      await SyncStore.enqueue(store, operation);
      await store.commit();
    } catch (error) {
      await store.rollBack();
      throw error as Error;
    }
  }

  static async restore(context: common.Context, id: string): Promise<void> {
    await SessionStore.update(context, id, (session: PlaySession) => {
      session.deletedAt = null;
    });
  }

  private static changed(before: PlaySession, after: PlaySession): Record<string, string> {
    const oldPayload: Record<string, string> = sessionPayloadText(before);
    const newPayload: Record<string, string> = sessionPayloadText(after);
    const changed: Record<string, string> = {};
    const keys: string[] = Object.keys(newPayload);
    for (let i = 0; i < keys.length; i++) {
      const key: string = keys[i];
      if (oldPayload[key] !== newPayload[key]) {
        changed[key] = newPayload[key];
      }
    }
    return changed;
  }
}
