import { VersionStamp } from './VersionStamp';

export const SCHEMA_VERSION: number = 1;
export const PLATFORM_HARMONYOS: string = 'harmonyos';
export const PLATFORM_MACOS: string = 'macos';

export const GAME_STATUSES: string[] = ['backlog', 'playing', 'completed', 'paused', 'dropped'];

export const GAME_FIELDS: string[] = [
  'source', 'sourceGameId', 'title', 'normalizedTitle', 'coverURL',
  'coverArtURL', 'heroArtURL', 'artworkAttribution', 'artworkSourceURL',
  'platformNames', 'status', 'rating', 'tags', 'genres', 'releaseYear',
  'startedAt', 'completedAt', 'notes', 'importedPlaytimeSeconds', 'deletedAt'
];

export const SESSION_FIELDS: string[] = [
  'gameId', 'playedOn', 'startedAt', 'endedAt', 'durationSeconds',
  'platformName', 'note', 'deletedAt'
];

export const MAX_SESSION_SECONDS: number = 7 * 24 * 60 * 60;

export interface Game {
  id: string;
  source: string;
  sourceGameId: string | null;
  title: string;
  normalizedTitle: string;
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
  createdAt: string;
  updatedAt: string;
  deletedAt: string | null;
  fieldVersions: Record<string, VersionStamp>;
}

export interface PlaySession {
  id: string;
  gameId: string;
  playedOn: string;
  startedAt: string | null;
  endedAt: string | null;
  durationSeconds: number;
  platformName: string | null;
  note: string | null;
  createdAt: string;
  updatedAt: string;
  deletedAt: string | null;
  fieldVersions: Record<string, VersionStamp>;
}

export interface Device {
  deviceId: string;
  displayName: string;
  platform: string;
  lastSeenAt: string;
}

/** Payload values are canonical JSON text, keyed by field name. */
export interface ChangeOperation {
  opId: string;
  deviceId: string;
  sequence: number;
  entityType: string;
  entityId: string;
  operation: string;
  payload: Record<string, string>;
  fieldVersions: Record<string, VersionStamp>;
  createdAt: string;
  schemaVersion: number;
}

export interface ConflictRecord {
  id: string;
  entityType: string;
  entityId: string;
  field: string;
  localValue: string;
  remoteValue: string;
  winner: string;
  localVersion: VersionStamp;
  remoteVersion: VersionStamp;
  resolution: string;
  createdAt: string;
}

export interface EntityRecord {
  type: string;
  id: string;
  fields: Record<string, string>;
  versions: Record<string, VersionStamp>;
  createdAt: string;
  updatedAt: string;
}

// MARK: - Wire envelopes

export interface PushRequestWire {
  schemaVersion: number;
  deviceId: string;
  operations: WireOperation[];
  device: Device;
}

export interface WireOperation {
  opId: string;
  deviceId: string;
  sequence: number;
  entityType: string;
  entityId: string;
  operation: string;
  // Wire payloads carry real JSON values; the local store keeps canonical text.
  payload: Record<string, Object>;
  fieldVersions: Record<string, VersionStamp>;
  createdAt: string;
  schemaVersion: number;
}

export interface PullRequestWire {
  schemaVersion: number;
  deviceId: string;
  cursor: Record<string, number>;
  resume?: string;
  limit?: number;
  includeOwn: boolean;
}

export interface PushResponseWire {
  accepted: AcceptedOperation[];
  duplicates: string[];
  rejected: RejectedOperation[];
  cursor: Record<string, number>;
}

export interface AcceptedOperation {
  opId: string;
  sequence: number;
}

export interface RejectedOperation {
  opId: string;
  code: string;
  message: string;
}

export interface PullResponseWire {
  operations: WireOperation[];
  cursor: Record<string, number>;
  resume: string;
  hasMore: boolean;
  devices: Device[];
}

export interface HealthWire {
  status: string;
  schemaVersion: number;
  serverTime?: string;
}

export function statusLabel(status: string): string {
  switch (status) {
    case 'backlog': return '待玩';
    case 'playing': return '在玩';
    case 'completed': return '已完成';
    case 'paused': return '暂停';
    case 'dropped': return '放弃';
    default: return status;
  }
}

export function normalizeTitle(title: string): string {
  const lowered: string = title.trim().toLowerCase();
  let result: string = '';
  let pendingSpace: boolean = false;
  for (let i = 0; i < lowered.length; i++) {
    const ch: string = lowered.charAt(i);
    if (ch === ' ' || ch === '\t' || ch === '\n' || ch === '\r' || ch === '\u3000') {
      pendingSpace = true;
      continue;
    }
    if (pendingSpace && result.length > 0) {
      result += ' ';
    }
    pendingSpace = false;
    result += ch;
  }
  return result;
}

export function dedupeStrings(values: string[]): string[] {
  const seen: Set<string> = new Set<string>();
  const result: string[] = [];
  for (let i = 0; i < values.length; i++) {
    const trimmed: string = values[i].trim();
    if (trimmed.length === 0 || seen.has(trimmed)) {
      continue;
    }
    seen.add(trimmed);
    result.push(trimmed);
  }
  return result;
}

export function dedupePlatforms(values: string[]): string[] {
  const seen: Set<string> = new Set<string>();
  const result: string[] = [];
  for (let i = 0; i < values.length; i++) {
    const trimmed: string = values[i].trim();
    if (trimmed.length === 0) {
      continue;
    }
    const key: string = trimmed.toLowerCase();
    if (seen.has(key)) {
      continue;
    }
    seen.add(key);
    result.push(trimmed);
  }
  return result;
}

const STEAM_CDN: string = 'https://cdn.cloudflare.steamstatic.com/steam/apps';

function idAfter(url: string, marker: string): string | null {
  const index: number = url.indexOf(marker);
  if (index < 0) {
    return null;
  }
  let cursor: number = index + marker.length;
  let id: string = '';
  while (cursor < url.length) {
    const ch: string = url.charAt(cursor);
    if (ch < '0' || ch > '9') {
      break;
    }
    id += ch;
    cursor += 1;
  }
  return id.length === 0 ? null : id;
}

/** Extracts a Steam app id from a store or artwork URL. */
export function steamAppID(url: string | null): string | null {
  if (url === null || url.length === 0) {
    return null;
  }
  const fromApps: string | null = idAfter(url, '/steam/apps/');
  if (fromApps !== null) {
    return fromApps;
  }
  return idAfter(url, '/images/apps/');
}

/** Portrait poster for cards and list thumbnails. */
export function portraitCoverURL(game: Game): string | null {
  if (game.coverArtURL !== null && game.coverArtURL.length > 0) {
    return game.coverArtURL;
  }
  if (game.coverURL === null || game.coverURL.length === 0) {
    return null;
  }
  const id: string | null = steamAppID(game.coverURL);
  if (id === null) {
    return game.coverURL;
  }
  return `${STEAM_CDN}/${id}/library_600x900.jpg`;
}

/** Wide hero art for the detail header and list backdrop. */
export function heroCoverURL(game: Game): string | null {
  if (game.heroArtURL !== null && game.heroArtURL.length > 0) {
    return game.heroArtURL;
  }
  if (game.coverURL === null || game.coverURL.length === 0) {
    return null;
  }
  const id: string | null = steamAppID(game.coverURL);
  if (id === null) {
    return game.coverURL;
  }
  return `${STEAM_CDN}/${id}/library_hero.jpg`;
}
