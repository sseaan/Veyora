import { relationalStore } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { EntityRecord, Game, PlaySession } from '../domain/Models';
import { MergeEngine, defaultFields } from '../domain/MergeEngine';
import { VersionStamp } from '../domain/VersionStamp';
import {
  decodeNullableString, decodeNumber, decodeString, decodeStringArray, encodeNullableString,
  encodeNumber, encodeString, parseObject
} from '../domain/Json';

const EMPTY_VERSIONS: string = '{}';

export function parseVersions(text: string | null): Record<string, VersionStamp> {
  if (text === null || text.length === 0) {
    return {};
  }
  return parseObject<Record<string, VersionStamp>>(text, {});
}

function parseArray(text: string | null, label: string): string[] {
  try {
    return decodeStringArray(text);
  } catch (error) {
    hilog.error(0x0000, 'Veyora', 'array parse failed %{public}s text=%{public}s', label, text === null ? 'null' : text);
    return [];
  }
}

function stringAt(result: relationalStore.ResultSet, column: string): string | null {
  const index: number = result.getColumnIndex(column);
  if (index < 0 || result.isColumnNull(index)) {
    return null;
  }
  return result.getString(index);
}

function numberAt(result: relationalStore.ResultSet, column: string): number | null {
  const index: number = result.getColumnIndex(column);
  if (index < 0 || result.isColumnNull(index)) {
    return null;
  }
  return result.getDouble(index);
}

function integerAt(result: relationalStore.ResultSet, column: string): number {
  const index: number = result.getColumnIndex(column);
  if (index < 0 || result.isColumnNull(index)) {
    return 0;
  }
  return result.getLong(index);
}

export function gameRecordFromResult(result: relationalStore.ResultSet): EntityRecord {
  const fields: Record<string, string> = defaultFields('game');
  fields['source'] = encodeString(stringAt(result, 'source') ?? 'local');
  fields['sourceGameId'] = encodeNullableString(stringAt(result, 'source_game_id'));
  fields['title'] = encodeString(stringAt(result, 'title') ?? '');
  fields['normalizedTitle'] = encodeString(stringAt(result, 'normalized_title') ?? '');
  fields['coverURL'] = encodeNullableString(stringAt(result, 'cover_url'));
  fields['coverArtURL'] = encodeNullableString(stringAt(result, 'cover_art_url'));
  fields['heroArtURL'] = encodeNullableString(stringAt(result, 'hero_art_url'));
  fields['artworkAttribution'] = encodeNullableString(stringAt(result, 'artwork_attribution'));
  fields['artworkSourceURL'] = encodeNullableString(stringAt(result, 'artwork_source_url'));
  fields['platformNames'] = JSON.stringify(parseArray(stringAt(result, 'platform_names'), 'platformNames'));
  fields['status'] = encodeString(stringAt(result, 'status') ?? 'backlog');
  fields['rating'] = encodeNumber(numberAt(result, 'rating'));
  fields['tags'] = JSON.stringify(parseArray(stringAt(result, 'tags'), 'tags'));
  fields['genres'] = JSON.stringify(parseArray(stringAt(result, 'genres'), 'genres'));
  const releaseYear: number | null = numberAt(result, 'release_year');
  fields['releaseYear'] = releaseYear === null ? 'null' : JSON.stringify(Math.floor(releaseYear));
  fields['startedAt'] = encodeNullableString(stringAt(result, 'started_at'));
  fields['completedAt'] = encodeNullableString(stringAt(result, 'completed_at'));
  fields['notes'] = encodeNullableString(stringAt(result, 'notes'));
  fields['importedPlaytimeSeconds'] = JSON.stringify(integerAt(result, 'imported_playtime_seconds'));
  fields['deletedAt'] = encodeNullableString(stringAt(result, 'deleted_at'));

  const extras: Record<string, string> = parseObject<Record<string, string>>(stringAt(result, 'extra_fields') ?? '{}', {});
  const extraKeys: string[] = Object.keys(extras);
  for (let i = 0; i < extraKeys.length; i++) {
    fields[extraKeys[i]] = extras[extraKeys[i]];
  }

  const versions: Record<string, VersionStamp> = parseVersions(stringAt(result, 'field_versions'));
  return {
    type: 'game',
    id: stringAt(result, 'id') ?? '',
    fields: fields,
    versions: versions,
    createdAt: stringAt(result, 'created_at') ?? '',
    updatedAt: stringAt(result, 'updated_at') ?? ''
  };
}

export function sessionRecordFromResult(result: relationalStore.ResultSet): EntityRecord {
  const fields: Record<string, string> = defaultFields('playSession');
  fields['gameId'] = encodeString(stringAt(result, 'game_id') ?? '');
  fields['playedOn'] = encodeString(stringAt(result, 'played_on') ?? '1970-01-01');
  fields['startedAt'] = encodeNullableString(stringAt(result, 'started_at'));
  fields['endedAt'] = encodeNullableString(stringAt(result, 'ended_at'));
  fields['durationSeconds'] = JSON.stringify(integerAt(result, 'duration_seconds'));
  fields['platformName'] = encodeNullableString(stringAt(result, 'platform_name'));
  fields['note'] = encodeNullableString(stringAt(result, 'note'));
  fields['deletedAt'] = encodeNullableString(stringAt(result, 'deleted_at'));

  const extras: Record<string, string> = parseObject<Record<string, string>>(stringAt(result, 'extra_fields') ?? '{}', {});
  const extraKeys: string[] = Object.keys(extras);
  for (let i = 0; i < extraKeys.length; i++) {
    fields[extraKeys[i]] = extras[extraKeys[i]];
  }

  return {
    type: 'playSession',
    id: stringAt(result, 'id') ?? '',
    fields: fields,
    versions: parseVersions(stringAt(result, 'field_versions')),
    createdAt: stringAt(result, 'created_at') ?? '',
    updatedAt: stringAt(result, 'updated_at') ?? ''
  };
}

export function gameFromResult(result: relationalStore.ResultSet): Game {
  return MergeEngine.recordToGame(gameRecordFromResult(result));
}

export function sessionFromResult(result: relationalStore.ResultSet): PlaySession {
  return MergeEngine.recordToSession(sessionRecordFromResult(result));
}

export async function saveGame(
  store: relationalStore.RdbStore,
  game: Game,
  extras: Record<string, string>
): Promise<number> {
  const platformNames: string = JSON.stringify(game.platformNames);
  const tags: string = game.tags.length === 0 ? '[]' : JSON.stringify(game.tags);
  const genres: string = game.genres.length === 0 ? '[]' : JSON.stringify(game.genres);
  const values: relationalStore.ValuesBucket = {
    'id': game.id,
    'source': game.source,
    'source_game_id': game.sourceGameId,
    'title': game.title,
    'normalized_title': game.normalizedTitle,
    'cover_url': game.coverURL,
    'cover_art_url': game.coverArtURL,
    'hero_art_url': game.heroArtURL,
    'artwork_attribution': game.artworkAttribution,
    'artwork_source_url': game.artworkSourceURL,
    'platform_names': platformNames,
    'status': game.status,
    'rating': game.rating,
    'tags': tags,
    'genres': genres,
    'release_year': game.releaseYear,
    'started_at': game.startedAt,
    'completed_at': game.completedAt,
    'notes': game.notes,
    'imported_playtime_seconds': game.importedPlaytimeSeconds,
    'created_at': game.createdAt,
    'updated_at': game.updatedAt,
    'deleted_at': game.deletedAt,
    'field_versions': JSON.stringify(game.fieldVersions),
    'extra_fields': JSON.stringify(extras)
  };
  return await store.insert('games', values, relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
}

export async function saveSession(
  store: relationalStore.RdbStore,
  session: PlaySession,
  extras: Record<string, string>
): Promise<void> {
  const values: relationalStore.ValuesBucket = {
    'id': session.id,
    'game_id': session.gameId,
    'played_on': session.playedOn,
    'started_at': session.startedAt,
    'ended_at': session.endedAt,
    'duration_seconds': session.durationSeconds,
    'platform_name': session.platformName,
    'note': session.note,
    'created_at': session.createdAt,
    'updated_at': session.updatedAt,
    'deleted_at': session.deletedAt,
    'field_versions': JSON.stringify(session.fieldVersions),
    'extra_fields': JSON.stringify(extras)
  };
  await store.insert('play_sessions', values, relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
}

export async function loadGameRecord(
  store: relationalStore.RdbStore,
  id: string
): Promise<EntityRecord | null> {
  const predicates = new relationalStore.RdbPredicates('games');
  predicates.equalTo('id', id);
  const result: relationalStore.ResultSet = await store.query(predicates);
  try {
    if (!result.goToFirstRow()) {
      return null;
    }
    return gameRecordFromResult(result);
  } finally {
    result.close();
  }
}

export async function loadSessionRecord(
  store: relationalStore.RdbStore,
  id: string
): Promise<EntityRecord | null> {
  const predicates = new relationalStore.RdbPredicates('play_sessions');
  predicates.equalTo('id', id);
  const result: relationalStore.ResultSet = await store.query(predicates);
  try {
    if (!result.goToFirstRow()) {
      return null;
    }
    return sessionRecordFromResult(result);
  } finally {
    result.close();
  }
}

export { EMPTY_VERSIONS, decodeNumber, decodeStringArray, decodeString };
