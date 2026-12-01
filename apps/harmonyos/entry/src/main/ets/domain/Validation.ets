import { Game, PlaySession, GAME_FIELDS, SESSION_FIELDS } from './Models';
import { decodeBoolean, decodeNumber, decodeString, decodeStringArray, decodeNullableString } from './Json';
import { CivilDate } from './CivilDate';

export interface ValidationIssue {
  field: string;
  message: string;
}

export class ValidationError extends Error {
  issues: ValidationIssue[];

  constructor(issues: ValidationIssue[]) {
    super(issues.length > 0 ? `${issues[0].field}: ${issues[0].message}` : '校验失败');
    this.issues = issues;
  }
}

const UUID_HEX: string = '0123456789abcdef';

export function isUuid(value: string): boolean {
  if (value.length !== 36) {
    return false;
  }
  for (let i = 0; i < value.length; i++) {
    const ch: string = value.charAt(i);
    if (i === 8 || i === 13 || i === 18 || i === 23) {
      if (ch !== '-') {
        return false;
      }
    } else if (UUID_HEX.indexOf(ch) < 0) {
      return false;
    }
  }
  return value.charAt(14) === '4' && '89ab'.indexOf(value.charAt(19)) >= 0;
}

function hasControlCharacters(text: string): boolean {
  for (let i = 0; i < text.length; i++) {
    const code: number = text.charCodeAt(i);
    if (code < 32 && code !== 9 && code !== 10) {
      return true;
    }
    if (code === 127) {
      return true;
    }
  }
  return false;
}

function isHalfStep(rating: number): boolean {
  return Math.abs(rating * 2 - Math.round(rating * 2)) < 0.000000001;
}

function validateList(field: string, values: string[], limit: number, issues: ValidationIssue[]): void {
  if (values.length > limit) {
    issues.push({ field: field, message: `最多 ${limit} 项` });
  }
  for (let i = 0; i < values.length; i++) {
    const value: string = values[i];
    if (value.trim().length === 0) {
      issues.push({ field: field, message: '条目不能为空白' });
    }
    if (value.length > 64) {
      issues.push({ field: field, message: '条目最多 64 个字符' });
    }
  }
}

export function validateGame(game: Game): ValidationIssue[] {
  const issues: ValidationIssue[] = [];
  if (!isUuid(game.id)) {
    issues.push({ field: 'id', message: '必须是规范的小写 UUID' });
  }
  if (game.source === 'steam') {
    if (game.sourceGameId === null || game.sourceGameId.trim().length === 0) {
      issues.push({ field: 'sourceGameId', message: 'Steam 游戏必须带平台 ID' });
    }
  } else if (game.sourceGameId !== null && game.sourceGameId.length > 0) {
    issues.push({ field: 'sourceGameId', message: '本地游戏不能带平台 ID' });
  }
  const title: string = game.title.trim();
  if (title.length === 0) {
    issues.push({ field: 'title', message: '标题不能为空' });
  }
  if (title.length > 300) {
    issues.push({ field: 'title', message: '标题最多 300 个字符' });
  }
  if (hasControlCharacters(title)) {
    issues.push({ field: 'title', message: '标题不能包含控制字符' });
  }
  if (game.normalizedTitle.length === 0 && title.length > 0) {
    issues.push({ field: 'normalizedTitle', message: '必须等于标题的规范化形式' });
  }
  if (game.rating !== null) {
    if (!Number.isFinite(game.rating) || game.rating < 0 || game.rating > 10) {
      issues.push({ field: 'rating', message: '必须在 0 到 10 之间' });
    } else if (!isHalfStep(game.rating)) {
      issues.push({ field: 'rating', message: '必须是 0.5 的倍数' });
    }
  }
  if (game.platformNames.length === 0) {
    issues.push({ field: 'platformNames', message: '至少需要一个平台' });
  }
  validateList('platformNames', game.platformNames, 16, issues);
  validateList('tags', game.tags, 64, issues);
  validateList('genres', game.genres, 64, issues);
  if (game.releaseYear !== null && (game.releaseYear < 1950 || game.releaseYear > 2200)) {
    issues.push({ field: 'releaseYear', message: '发行年份必须在 1950 到 2200 之间' });
  }
  if (game.startedAt !== null && !CivilDate.isValid(game.startedAt)) {
    issues.push({ field: 'startedAt', message: '日期无效' });
  }
  if (game.completedAt !== null && !CivilDate.isValid(game.completedAt)) {
    issues.push({ field: 'completedAt', message: '日期无效' });
  }
  if (game.startedAt !== null && game.completedAt !== null && game.completedAt < game.startedAt) {
    issues.push({ field: 'completedAt', message: '不能早于开始日期' });
  }
  if (game.status === 'completed' && game.completedAt === null) {
    issues.push({ field: 'completedAt', message: '标记为已完成时必须填写完成日期' });
  }
  if (game.notes !== null) {
    if (game.notes.length > 5000) {
      issues.push({ field: 'notes', message: '备注最多 5000 个字符' });
    }
    if (hasControlCharacters(game.notes)) {
      issues.push({ field: 'notes', message: '备注不能包含控制字符' });
    }
  }
  if (game.importedPlaytimeSeconds < 0) {
    issues.push({ field: 'importedPlaytimeSeconds', message: '不能为负数' });
  }
  if (game.importedPlaytimeSeconds > 0 && game.source !== 'steam') {
    issues.push({ field: 'importedPlaytimeSeconds', message: '只有平台导入的游戏才能带导入时长' });
  }
  if (game.createdAt.length === 0) {
    issues.push({ field: 'createdAt', message: '创建时间不能为空' });
  }
  if (game.updatedAt < game.createdAt) {
    issues.push({ field: 'updatedAt', message: '不能早于创建时间' });
  }
  return issues;
}

export function validateSession(session: PlaySession): ValidationIssue[] {
  const issues: ValidationIssue[] = [];
  if (!isUuid(session.id)) {
    issues.push({ field: 'id', message: '必须是规范的小写 UUID' });
  }
  if (!isUuid(session.gameId)) {
    issues.push({ field: 'gameId', message: '必须是规范的小写 UUID' });
  }
  if (!CivilDate.isValid(session.playedOn)) {
    issues.push({ field: 'playedOn', message: '必须是有效日期' });
  }
  if (session.durationSeconds <= 0) {
    issues.push({ field: 'durationSeconds', message: '必须大于 0' });
  }
  if (session.durationSeconds > 604800) {
    issues.push({ field: 'durationSeconds', message: '单次会话最多 7 天' });
  }
  if (session.startedAt !== null && session.endedAt !== null && session.endedAt <= session.startedAt) {
    issues.push({ field: 'endedAt', message: '必须晚于开始时间' });
  }
  if (session.endedAt !== null && session.startedAt === null) {
    issues.push({ field: 'startedAt', message: '填写结束时间时必须填写开始时间' });
  }
  if (session.platformName !== null) {
    if (session.platformName.trim().length === 0) {
      issues.push({ field: 'platformName', message: '不能为空白' });
    }
    if (session.platformName.length > 64) {
      issues.push({ field: 'platformName', message: '最多 64 个字符' });
    }
  }
  if (session.note !== null) {
    if (session.note.length > 2000) {
      issues.push({ field: 'note', message: '备注最多 2000 个字符' });
    }
    if (hasControlCharacters(session.note)) {
      issues.push({ field: 'note', message: '备注不能包含控制字符' });
    }
  }
  if (session.createdAt.length === 0) {
    issues.push({ field: 'createdAt', message: '创建时间不能为空' });
  }
  if (session.updatedAt < session.createdAt) {
    issues.push({ field: 'updatedAt', message: '不能早于创建时间' });
  }
  return issues;
}

/**
 * Validates one payload field in isolation. Unknown fields are accepted on
 * purpose so a newer client's data is preserved instead of rejected.
 */
export function validatePayloadField(entityType: string, field: string, text: string): string | null {
  if (entityType === 'playSession') {
    return validateSessionField(field, text);
  }
  return validateGameField(field, text);
}

function validateGameField(field: string, text: string): string | null {
  if (field === 'title') {
    const value: string | null = decodeNullableString(text);
    if (value === null) {
      return '必须是字符串';
    }
    if (value.trim().length === 0) {
      return '不能为空';
    }
    if (value.length > 300) {
      return '最多 300 个字符';
    }
    if (hasControlCharacters(value)) {
      return '不能包含控制字符';
    }
    return null;
  }
  if (field === 'status') {
    const value: string | null = decodeNullableString(text);
    return value !== null && GAME_STATUS_LABELS.indexOf(value) >= 0 ? null : '未知状态';
  }
  if (field === 'source') {
    const value: string | null = decodeNullableString(text);
    return value === 'local' || value === 'steam' ? null : '未知来源';
  }
  if (field === 'platformNames' || field === 'tags' || field === 'genres') {
    const values: string[] = decodeStringArray(text);
    const limit: number = field === 'platformNames' ? 16 : 64;
    if (values.length > limit) {
      return `最多 ${limit} 项`;
    }
    for (let i = 0; i < values.length; i++) {
      if (values[i].trim().length === 0) {
        return '条目不能为空白';
      }
      if (values[i].length > 64) {
        return '条目最多 64 个字符';
      }
    }
    return null;
  }
  if (field === 'rating') {
    if (text === 'null') {
      return null;
    }
    const value: number | null = decodeNumber(text);
    if (value === null) {
      return '必须是数字或 null';
    }
    if (value < 0 || value > 10 || !isHalfStep(value)) {
      return '必须是 0 到 10 之间的 0.5 倍数';
    }
    return null;
  }
  if (field === 'releaseYear') {
    if (text === 'null') {
      return null;
    }
    const value: number | null = decodeNumber(text);
    if (value === null || value < 1950 || value > 2200) {
      return '必须在 1950 到 2200 之间';
    }
    return null;
  }
  if (field === 'startedAt' || field === 'completedAt') {
    if (text === 'null') {
      return null;
    }
    const value: string | null = decodeNullableString(text);
    return value !== null && CivilDate.isValid(value) ? null : '必须是 YYYY-MM-DD';
  }
  if (field === 'importedPlaytimeSeconds') {
    const value: number | null = decodeNumber(text);
    return value !== null && value >= 0 ? null : '必须是非负整数';
  }
  if (field === 'coverURL' || field === 'coverArtURL' || field === 'heroArtURL' ||
    field === 'artworkSourceURL') {
    if (text === 'null') {
      return null;
    }
    const value: string | null = decodeNullableString(text);
    if (value === null) {
      return '必须是字符串或 null';
    }
    if (value.length > 2048) {
      return '过长';
    }
    return value.startsWith('https://') || value.startsWith('http://') ? null : '必须是 http(s) URL';
  }
  if (field === 'artworkAttribution') {
    if (text === 'null') {
      return null;
    }
    const value: string | null = decodeNullableString(text);
    if (value === null) {
      return '必须是字符串或 null';
    }
    return value.length <= 200 ? null : '最多 200 个字符';
  }
  if (field === 'notes') {
    if (text === 'null') {
      return null;
    }
    const value: string | null = decodeNullableString(text);
    if (value === null) {
      return '必须是字符串或 null';
    }
    return value.length <= 5000 ? null : '最多 5000 个字符';
  }
  if (field === 'deletedAt') {
    return text === 'null' || decodeNullableString(text) !== null ? null : '必须是时间或 null';
  }
  return null;
}

const GAME_STATUS_LABELS: string[] = ['backlog', 'playing', 'completed', 'paused', 'dropped'];

function validateSessionField(field: string, text: string): string | null {
  if (field === 'gameId') {
    const value: string | null = decodeNullableString(text);
    return value !== null && isUuid(value) ? null : '必须是规范 UUID';
  }
  if (field === 'playedOn') {
    const value: string | null = decodeNullableString(text);
    return value !== null && CivilDate.isValid(value) ? null : '必须是 YYYY-MM-DD';
  }
  if (field === 'durationSeconds') {
    const value: number | null = decodeNumber(text);
    if (value === null || value <= 0) {
      return '必须大于 0';
    }
    return value <= 604800 ? null : '单次会话最多 7 天';
  }
  if (field === 'platformName') {
    if (text === 'null') {
      return null;
    }
    const value: string | null = decodeNullableString(text);
    if (value === null) {
      return '必须是字符串或 null';
    }
    if (value.trim().length === 0) {
      return '不能为空白';
    }
    return value.length <= 64 ? null : '最多 64 个字符';
  }
  if (field === 'note') {
    if (text === 'null') {
      return null;
    }
    const value: string | null = decodeNullableString(text);
    return value !== null && value.length <= 2000 ? null : '最多 2000 个字符';
  }
  if (field === 'startedAt' || field === 'endedAt' || field === 'deletedAt') {
    return text === 'null' || decodeNullableString(text) !== null ? null : '必须是时间或 null';
  }
  return null;
}

export function isKnownField(entityType: string, field: string): boolean {
  const fields: string[] = entityType === 'playSession' ? SESSION_FIELDS : GAME_FIELDS;
  return fields.indexOf(field) >= 0;
}

export { decodeBoolean, decodeString };
