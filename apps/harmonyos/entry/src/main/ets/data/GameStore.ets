import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import {
  ChangeOperation, Game, SCHEMA_VERSION, dedupePlatforms, dedupeStrings, normalizeTitle
} from '../domain/Models';
import { ValidationError, validateGame } from '../domain/Validation';
import { VersionStamp } from '../domain/VersionStamp';
import { encodeNullableString, encodeNumber, encodeString } from '../domain/Json';
import { extraFields } from '../domain/MergeEngine';
import { Database } from './Database';
import { DeviceIdentity } from './DeviceIdentity';
import { SyncStore } from './SyncStore';
import { gameFromResult, loadGameRecord, saveGame } from './Rows';
import { nowIso } from '../domain/Time';

export interface GameDraft {
  title: string;
  source: string;
  sourceGameId: string | null;
  coverURL: string | null;
  coverArtURL: string | null;
  heroArtURL: string | null;
  artworkAttribution: string | null;
  artworkSourceURL: string | null;
  platformNames: string[];
  status: string;
  rating: number | null;
  tags: string[];
  genres: string[];
  releaseYear: number | null;
  startedAt: string | null;
  completedAt: string | null;
  notes: string | null;
  importedPlaytimeSeconds: number;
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

export function emptyGameDraft(title: string): GameDraft {
  return {
    title: title,
    source: 'local',
    sourceGameId: null,
    coverURL: null,
    coverArtURL: null,
    heroArtURL: null,
    artworkAttribution: null,
    artworkSourceURL: null,
    platformNames: ['Steam'],
    status: 'backlog',
    rating: null,
    tags: [],
    genres: [],
    releaseYear: null,
    startedAt: null,
    completedAt: null,
    notes: null,
    importedPlaytimeSeconds: 0
  };
}

function cloneGame(game: Game): Game {
  return JSON.parse(JSON.stringify(game)) as Game;
}

export function gamePayloadText(game: Game): Record<string, string> {
  const payload: Record<string, string> = {};
  payload['source'] = encodeString(game.source);
  payload['sourceGameId'] = encodeNullableString(game.sourceGameId);
  payload['title'] = encodeString(game.title);
  payload['normalizedTitle'] = encodeString(game.normalizedTitle);
  payload['coverURL'] = encodeNullableString(game.coverURL);
  payload['coverArtURL'] = encodeNullableString(game.coverArtURL);
  payload['heroArtURL'] = encodeNullableString(game.heroArtURL);
  payload['artworkAttribution'] = encodeNullableString(game.artworkAttribution);
  payload['artworkSourceURL'] = encodeNullableString(game.artworkSourceURL);
  payload['platformNames'] = JSON.stringify(game.platformNames);
  payload['status'] = encodeString(game.status);
  payload['rating'] = encodeNumber(game.rating);
  payload['tags'] = JSON.stringify(game.tags);
  payload['genres'] = JSON.stringify(game.genres);
  payload['releaseYear'] = encodeNumber(game.releaseYear);
  payload['startedAt'] = encodeNullableString(game.startedAt);
  payload['completedAt'] = encodeNullableString(game.completedAt);
  payload['notes'] = encodeNullableString(game.notes);
  payload['importedPlaytimeSeconds'] = JSON.stringify(game.importedPlaytimeSeconds);
  payload['deletedAt'] = encodeNullableString(game.deletedAt);
  return payload;
}

export class GameStore {
  static async list(context: common.Context, includeDeleted: boolean = false): Promise<Game[]> {
    const store: relationalStore.RdbStore = await Database.get(context);
    const predicates = new relationalStore.RdbPredicates('games');
    if (!includeDeleted) {
      predicates.isNull('deleted_at');
    }
    predicates.orderByDesc('updated_at');
    const result: relationalStore.ResultSet = await store.query(predicates);
    const games: Game[] = [];
    try {
      while (result.goToNextRow()) {
        games.push(gameFromResult(result));
      }
    } finally {
      result.close();
    }
    return games;
  }

  static async get(context: common.Context, id: string): Promise<Game | null> {
    const store: relationalStore.RdbStore = await Database.get(context);
    return GameStore.getIn(store, id);
  }

  private static async getIn(store: relationalStore.RdbStore, id: string): Promise<Game | null> {
    const predicates = new relationalStore.RdbPredicates('games');
    predicates.equalTo('id', id);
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

  static async create(context: common.Context, draft: GameDraft): Promise<Game> {
    const store: relationalStore.RdbStore = await Database.get(context);
    await store.beginTransaction();
    try {
      const now: string = nowIso();
      const game: Game = {
        id: util.generateRandomUUID(true),
        source: draft.source,
        sourceGameId: draft.sourceGameId,
        title: draft.title,
        normalizedTitle: normalizeTitle(draft.title),
        coverURL: draft.coverURL,
        coverArtURL: draft.coverArtURL,
        heroArtURL: draft.heroArtURL,
        artworkAttribution: draft.artworkAttribution,
        artworkSourceURL: draft.artworkSourceURL,
        platformNames: dedupePlatforms(draft.platformNames),
        status: draft.status,
        rating: draft.rating,
        tags: dedupeStrings(draft.tags),
        genres: dedupeStrings(draft.genres),
        releaseYear: draft.releaseYear,
        startedAt: draft.startedAt,
        completedAt: draft.completedAt,
        notes: draft.notes,
        importedPlaytimeSeconds: draft.importedPlaytimeSeconds,
        createdAt: now,
        updatedAt: now,
        deletedAt: null,
        fieldVersions: {}
      };
      if (game.platformNames.length === 0) {
        game.platformNames = ['Steam'];
      }
      const issues = validateGame(game);
      if (issues.length > 0) {
        throw new ValidationError(issues);
      }

      const payload: Record<string, string> = withoutField(gamePayloadText(game), 'deletedAt');
      const sequence: number = await SyncStore.nextSequence(store, DeviceIdentity.deviceId());
      const stamp: VersionStamp = { deviceId: DeviceIdentity.deviceId(), counter: sequence };
      const payloadKeys: string[] = Object.keys(payload);
      for (let i = 0; i < payloadKeys.length; i++) {
        game.fieldVersions[payloadKeys[i]] = stamp;
      }

      await saveGame(store, game, {});
      const operation: ChangeOperation = {
        opId: util.generateRandomUUID(true),
        deviceId: DeviceIdentity.deviceId(),
        sequence: sequence,
        entityType: 'game',
        entityId: game.id,
        operation: 'create',
        payload: payload,
        fieldVersions: game.fieldVersions,
        createdAt: now,
        schemaVersion: SCHEMA_VERSION
      };
      await SyncStore.enqueue(store, operation);
      await store.commit();
      return game;
    } catch (error) {
      await store.rollBack();
      throw error as Error;
    }
  }

  static async update(context: common.Context, id: string, mutate: (game: Game) => void): Promise<Game> {
    const store: relationalStore.RdbStore = await Database.get(context);
    await store.beginTransaction();
    try {
      const existing: Game | null = await GameStore.getIn(store, id);
      if (existing === null) {
        throw new ValidationError([{ field: 'id', message: '游戏不存在' }]);
      }
      const before: Game = cloneGame(existing);
      const after: Game = cloneGame(existing);
      mutate(after);
      after.normalizedTitle = normalizeTitle(after.title);
      after.platformNames = dedupePlatforms(after.platformNames);
      after.tags = dedupeStrings(after.tags);
      after.genres = dedupeStrings(after.genres);
      const issues = validateGame(after);
      if (issues.length > 0) {
        throw new ValidationError(issues);
      }

      const changed: Record<string, string> = GameStore.changed(before, after);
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

      const record = await loadGameRecord(store, id);
      const extras: Record<string, string> = record === null ? {} : extraFields(record);
      await saveGame(store, after, extras);
      const operation: ChangeOperation = {
        opId: util.generateRandomUUID(true),
        deviceId: DeviceIdentity.deviceId(),
        sequence: sequence,
        entityType: 'game',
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
      const existing: Game | null = await GameStore.getIn(store, id);
      if (existing === null || existing.deletedAt !== null) {
        await store.commit();
        return;
      }
      const sequence: number = await SyncStore.nextSequence(store, DeviceIdentity.deviceId());
      const stamp: VersionStamp = { deviceId: DeviceIdentity.deviceId(), counter: sequence };
      const now: string = nowIso();
      const game: Game = cloneGame(existing);
      game.deletedAt = now;
      game.updatedAt = now;
      game.fieldVersions['deletedAt'] = stamp;

      const record = await loadGameRecord(store, id);
      const extras: Record<string, string> = record === null ? {} : extraFields(record);
      await saveGame(store, game, extras);
      const operation: ChangeOperation = {
        opId: util.generateRandomUUID(true),
        deviceId: DeviceIdentity.deviceId(),
        sequence: sequence,
        entityType: 'game',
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
    await GameStore.update(context, id, (game: Game) => {
      game.deletedAt = null;
    });
  }

  private static changed(before: Game, after: Game): Record<string, string> {
    const oldPayload: Record<string, string> = gamePayloadText(before);
    const newPayload: Record<string, string> = gamePayloadText(after);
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

