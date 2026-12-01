import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  ChangeOperation, ConflictRecord, EntityRecord, Game, PlaySession, SCHEMA_VERSION,
  SESSION_FIELDS, GAME_FIELDS, normalizeTitle
} from './Models';
import {
  VersionStamp, cloneVersions, compareVersion, isConcurrent, isValidStamp
} from './VersionStamp';
import {
  decodeNullableString, decodeNumber, decodeString, decodeStringArray, encodeNullableString,
  encodeNumber, encodeString
} from './Json';
import {
  ValidationError, ValidationIssue, isKnownField, isUuid, validatePayloadField
} from './Validation';

function safeField<T>(text: string | undefined, label: string, fallback: T, parse: (value: string) => T): T {
  if (text === undefined) {
    return fallback;
  }
  try {
    return parse(text);
  } catch (error) {
    hilog.error(0x0000, 'Veyora', 'field parse failed %{public}s raw=%{public}s', label, text);
    return fallback;
  }
}

export interface MergeOutcome {
  record: EntityRecord;
  created: boolean;
  changedFields: string[];
  conflicts: ConflictRecord[];
}

export function defaultFields(type: string): Record<string, string> {
  const fields: Record<string, string> = {};
  if (type === 'playSession') {
    fields['gameId'] = '""';
    fields['playedOn'] = '"1970-01-01"';
    fields['startedAt'] = 'null';
    fields['endedAt'] = 'null';
    fields['durationSeconds'] = '0';
    fields['platformName'] = 'null';
    fields['note'] = 'null';
    fields['deletedAt'] = 'null';
    return fields;
  }
  fields['source'] = '"local"';
  fields['sourceGameId'] = 'null';
  fields['title'] = '""';
  fields['normalizedTitle'] = '""';
  fields['coverURL'] = 'null';
  fields['coverArtURL'] = 'null';
  fields['heroArtURL'] = 'null';
  fields['artworkAttribution'] = 'null';
  fields['artworkSourceURL'] = 'null';
  fields['platformNames'] = '[]';
  fields['status'] = '"backlog"';
  fields['rating'] = 'null';
  fields['tags'] = '[]';
  fields['genres'] = '[]';
  fields['releaseYear'] = 'null';
  fields['startedAt'] = 'null';
  fields['completedAt'] = 'null';
  fields['notes'] = 'null';
  fields['importedPlaytimeSeconds'] = '0';
  fields['deletedAt'] = 'null';
  return fields;
}

function cloneRecord(record: EntityRecord): EntityRecord {
  return JSON.parse(JSON.stringify(record)) as EntityRecord;
}

export class MergeEngine {
  static recordFromGame(game: Game): EntityRecord {
    const fields: Record<string, string> = {
      'source': encodeString(game.source),
      'sourceGameId': encodeNullableString(game.sourceGameId),
      'title': encodeString(game.title),
      'normalizedTitle': encodeString(normalizeTitle(game.title)),
      'coverURL': encodeNullableString(game.coverURL),
      'coverArtURL': encodeNullableString(game.coverArtURL),
      'heroArtURL': encodeNullableString(game.heroArtURL),
      'artworkAttribution': encodeNullableString(game.artworkAttribution),
      'artworkSourceURL': encodeNullableString(game.artworkSourceURL),
      'platformNames': JSON.stringify(game.platformNames),
      'status': encodeString(game.status),
      'rating': encodeNumber(game.rating),
      'tags': JSON.stringify(game.tags),
      'genres': JSON.stringify(game.genres),
      'releaseYear': encodeNumber(game.releaseYear),
      'startedAt': encodeNullableString(game.startedAt),
      'completedAt': encodeNullableString(game.completedAt),
      'notes': encodeNullableString(game.notes),
      'importedPlaytimeSeconds': JSON.stringify(game.importedPlaytimeSeconds),
      'deletedAt': encodeNullableString(game.deletedAt)
    };
    return {
      type: 'game',
      id: game.id,
      fields: fields,
      versions: cloneVersions(game.fieldVersions),
      createdAt: game.createdAt,
      updatedAt: game.updatedAt
    };
  }

  static recordFromSession(session: PlaySession): EntityRecord {
    const fields: Record<string, string> = {
      'gameId': encodeString(session.gameId),
      'playedOn': encodeString(session.playedOn),
      'startedAt': encodeNullableString(session.startedAt),
      'endedAt': encodeNullableString(session.endedAt),
      'durationSeconds': JSON.stringify(session.durationSeconds),
      'platformName': encodeNullableString(session.platformName),
      'note': encodeNullableString(session.note),
      'deletedAt': encodeNullableString(session.deletedAt)
    };
    return {
      type: 'playSession',
      id: session.id,
      fields: fields,
      versions: cloneVersions(session.fieldVersions),
      createdAt: session.createdAt,
      updatedAt: session.updatedAt
    };
  }

  static recordToGame(record: EntityRecord): Game {
    const fields: Record<string, string> = record.fields;
    const game: Game = {
      id: record.id,
      source: safeField<string>(fields['source'], 'source', 'local', (text: string) => decodeString(text, 'local')),
      sourceGameId: safeField<string | null>(fields['sourceGameId'], 'sourceGameId', null, (text: string) => decodeNullableString(text)),
      title: safeField<string>(fields['title'], 'title', '', (text: string) => decodeString(text, '')),
      normalizedTitle: safeField<string>(fields['normalizedTitle'], 'normalizedTitle', '', (text: string) => decodeString(text, '')),
      coverURL: safeField<string | null>(fields['coverURL'], 'coverURL', null, (text: string) => decodeNullableString(text)),
      coverArtURL: safeField<string | null>(fields['coverArtURL'], 'coverArtURL', null, (text: string) => decodeNullableString(text)),
      heroArtURL: safeField<string | null>(fields['heroArtURL'], 'heroArtURL', null, (text: string) => decodeNullableString(text)),
      artworkAttribution: safeField<string | null>(fields['artworkAttribution'], 'artworkAttribution', null,
        (text: string) => decodeNullableString(text)),
      artworkSourceURL: safeField<string | null>(fields['artworkSourceURL'], 'artworkSourceURL', null,
        (text: string) => decodeNullableString(text)),
      platformNames: safeField<string[]>(fields['platformNames'], 'platformNames', [], (text: string) => decodeStringArray(text)),
      status: safeField<string>(fields['status'], 'status', 'backlog', (text: string) => decodeString(text, 'backlog')),
      rating: safeField<number | null>(fields['rating'], 'rating', null, (text: string) => decodeNumber(text)),
      tags: safeField<string[]>(fields['tags'], 'tags', [], (text: string) => decodeStringArray(text)),
      genres: safeField<string[]>(fields['genres'], 'genres', [], (text: string) => decodeStringArray(text)),
      releaseYear: safeField<number | null>(fields['releaseYear'], 'releaseYear', null, (text: string) => decodeNumber(text)),
      startedAt: safeField<string | null>(fields['startedAt'], 'startedAt', null, (text: string) => decodeNullableString(text)),
      completedAt: safeField<string | null>(fields['completedAt'], 'completedAt', null, (text: string) => decodeNullableString(text)),
      notes: safeField<string | null>(fields['notes'], 'notes', null, (text: string) => decodeNullableString(text)),
      importedPlaytimeSeconds: safeField<number>(fields['importedPlaytimeSeconds'], 'importedPlaytimeSeconds', 0, (text: string) => {
        const value: number | null = decodeNumber(text);
        return value === null ? 0 : Math.floor(value);
      }),
      createdAt: record.createdAt,
      updatedAt: record.updatedAt,
      deletedAt: safeField<string | null>(fields['deletedAt'], 'deletedAt', null, (text: string) => decodeNullableString(text)),
      fieldVersions: record.versions
    };
    if (game.releaseYear !== null) {
      game.releaseYear = Math.floor(game.releaseYear);
    }
    game.normalizedTitle = normalizeTitle(game.title);
    return game;
  }

  static recordToSession(record: EntityRecord): PlaySession {
    const fields: Record<string, string> = record.fields;
    return {
      id: record.id,
      gameId: safeField<string>(fields['gameId'], 'gameId', '', (text: string) => decodeString(text, '')),
      playedOn: safeField<string>(fields['playedOn'], 'playedOn', '1970-01-01', (text: string) => decodeString(text, '1970-01-01')),
      startedAt: safeField<string | null>(fields['startedAt'], 'startedAt', null, (text: string) => decodeNullableString(text)),
      endedAt: safeField<string | null>(fields['endedAt'], 'endedAt', null, (text: string) => decodeNullableString(text)),
      durationSeconds: safeField<number>(fields['durationSeconds'], 'durationSeconds', 0, (text: string) => {
        const value: number | null = decodeNumber(text);
        return value === null ? 0 : Math.floor(value);
      }),
      platformName: safeField<string | null>(fields['platformName'], 'platformName', null, (text: string) => decodeNullableString(text)),
      note: safeField<string | null>(fields['note'], 'note', null, (text: string) => decodeNullableString(text)),
      createdAt: record.createdAt,
      updatedAt: record.updatedAt,
      deletedAt: safeField<string | null>(fields['deletedAt'], 'deletedAt', null, (text: string) => decodeNullableString(text)),
      fieldVersions: record.versions
    };
  }

  static validateOperation(operation: ChangeOperation): void {
    const issues: ValidationIssue[] = [];
    if (!isUuid(operation.opId)) {
      issues.push({ field: 'opId', message: '必须是规范 UUID' });
    }
    if (!isUuid(operation.deviceId)) {
      issues.push({ field: 'deviceId', message: '必须是规范 UUID' });
    }
    if (operation.sequence < 1) {
      issues.push({ field: 'sequence', message: '必须 >= 1' });
    }
    if (operation.entityType !== 'game' && operation.entityType !== 'playSession') {
      issues.push({ field: 'entityType', message: '未知实体类型' });
    }
    if (!isUuid(operation.entityId)) {
      issues.push({ field: 'entityId', message: '必须是规范 UUID' });
    }
    if (operation.operation !== 'create' && operation.operation !== 'update' && operation.operation !== 'delete') {
      issues.push({ field: 'operation', message: '未知操作类型' });
    }
    if (operation.schemaVersion !== SCHEMA_VERSION) {
      issues.push({ field: 'schemaVersion', message: `仅支持 ${SCHEMA_VERSION}` });
    }
    if (operation.createdAt.length === 0) {
      issues.push({ field: 'createdAt', message: '不能为空' });
    }
    if (operation.operation === 'delete') {
      if (Object.keys(operation.payload).length > 0) {
        issues.push({ field: 'payload', message: '删除操作不能携带 payload' });
      }
    } else {
      const keys: string[] = Object.keys(operation.payload);
      if (keys.length === 0) {
        issues.push({ field: 'payload', message: '至少需要一个字段' });
      }
      for (let i = 0; i < keys.length; i++) {
        const field: string = keys[i];
        const stamp: VersionStamp | undefined = operation.fieldVersions[field];
        if (stamp === undefined) {
          issues.push({ field: 'fieldVersions', message: `缺少字段 ${field} 的版本` });
          continue;
        }
        if (stamp.deviceId !== operation.deviceId) {
          issues.push({ field: `fieldVersions.${field}`, message: '作者必须是操作设备' });
        }
        if (stamp.counter > operation.sequence) {
          issues.push({ field: `fieldVersions.${field}`, message: 'counter 不能超过操作序号' });
        }
        if (isKnownField(operation.entityType, field)) {
          const message: string | null = validatePayloadField(operation.entityType, field, operation.payload[field]);
          if (message !== null) {
            issues.push({ field: field, message: message });
          }
        }
      }
      if (operation.operation === 'create') {
        if (operation.entityType === 'game') {
          const required: string[] = ['title', 'source', 'status', 'platformNames'];
          for (let i = 0; i < required.length; i++) {
            if (operation.payload[required[i]] === undefined) {
              issues.push({ field: `payload.${required[i]}`, message: '创建时必须提供' });
            }
          }
        } else {
          const required: string[] = ['gameId', 'playedOn', 'durationSeconds'];
          for (let i = 0; i < required.length; i++) {
            if (operation.payload[required[i]] === undefined) {
              issues.push({ field: `payload.${required[i]}`, message: '创建时必须提供' });
            }
          }
        }
      }
    }
    if (issues.length > 0) {
      throw new ValidationError(issues);
    }
  }

  static apply(operation: ChangeOperation, existing: EntityRecord | null): MergeOutcome {
    MergeEngine.validateOperation(operation);

    let payload: Record<string, string> = operation.payload;
    let versions: Record<string, VersionStamp> = operation.fieldVersions;
    if (operation.operation === 'delete') {
      const tombstone: Record<string, string> = {};
      tombstone['deletedAt'] = encodeString(operation.createdAt);
      payload = tombstone;
      const tombstoneVersion: Record<string, VersionStamp> = {};
      tombstoneVersion['deletedAt'] = { deviceId: operation.deviceId, counter: operation.sequence };
      versions = tombstoneVersion;
    }

    let record: EntityRecord;
    let created: boolean = false;
    if (existing !== null) {
      record = cloneRecord(existing);
      if (operation.createdAt < record.createdAt) {
        record.createdAt = operation.createdAt;
      }
    } else {
      record = {
        type: operation.entityType,
        id: operation.entityId,
        fields: defaultFields(operation.entityType),
        versions: {},
        createdAt: operation.createdAt,
        updatedAt: operation.createdAt
      };
      created = true;
    }

    const changed: string[] = [];
    const conflicts: ConflictRecord[] = [];
    const fields: string[] = Object.keys(payload).sort();

    for (let i = 0; i < fields.length; i++) {
      const field: string = fields[i];
      const incomingText: string = payload[field];
      const incoming: VersionStamp = versions[field];
      if (incoming === undefined || !isValidStamp(incoming)) {
        throw new ValidationError([{ field: 'fieldVersions', message: `缺少字段 ${field} 的版本` }]);
      }
      const existingText: string | undefined = record.fields[field];
      const existingStamp: VersionStamp | undefined = record.versions[field];

      if (existingText === undefined || existingStamp === undefined) {
        record.fields[field] = incomingText;
        record.versions[field] = incoming;
        changed.push(field);
        continue;
      }

      const comparison: number = compareVersion(incoming, existingStamp);
      const sameValue: boolean = existingText === incomingText;

      if (comparison > 0) {
        if (isConcurrent(incoming, existingStamp) && !sameValue) {
          conflicts.push(MergeEngine.makeConflict(operation, field, existingText, incomingText,
            existingStamp, incoming, 'remote'));
        }
        record.fields[field] = incomingText;
        record.versions[field] = incoming;
        changed.push(field);
      } else if (comparison < 0 && isConcurrent(incoming, existingStamp) && !sameValue) {
        conflicts.push(MergeEngine.makeConflict(operation, field, existingText, incomingText,
          existingStamp, incoming, 'local'));
      }
    }

    if (operation.createdAt > record.updatedAt) {
      record.updatedAt = operation.createdAt;
    }
    return { record: record, created: created, changedFields: changed, conflicts: conflicts };
  }

  private static makeConflict(
    operation: ChangeOperation,
    field: string,
    localValue: string,
    remoteValue: string,
    localStamp: VersionStamp,
    remoteStamp: VersionStamp,
    winner: string
  ): ConflictRecord {
    return {
      id: util.generateRandomUUID(true),
      entityType: operation.entityType,
      entityId: operation.entityId,
      field: field,
      localValue: localValue,
      remoteValue: remoteValue,
      winner: winner,
      localVersion: localStamp,
      remoteVersion: remoteStamp,
      resolution: 'unresolved',
      createdAt: operation.createdAt
    };
  }
}

export function extraFields(record: EntityRecord): Record<string, string> {
  const known: Record<string, string> = defaultFields(record.type);
  const result: Record<string, string> = {};
  const keys: string[] = Object.keys(record.fields);
  for (let i = 0; i < keys.length; i++) {
    const key: string = keys[i];
    if (known[key] === undefined) {
      result[key] = record.fields[key];
    }
  }
  return result;
}

export { GAME_FIELDS, SESSION_FIELDS };
