import { Game, PlaySession, SCHEMA_VERSION } from '../../../domain/Models';
import { SyncCrypto, SYNC_FORMAT, utf8 } from './Crypto';

/**
 * The `sync-v1` manifest and snapshot formats.
 *
 * The checksum is taken over the canonical form defined in
 * `contracts/sync/sync-v1-file-format.md` §3.1: sorted keys, no whitespace, raw
 * UTF-8, only `"`, `\` and C0 controls escaped. Stock JSON encoders disagree
 * about `<`, `&`, `/` and key order, so the bytes are built explicitly.
 */
export interface ManifestDevice {
  deviceId: string;
  displayName: string;
  platform: string;
  lastSeenAt: string;
}

export interface ManifestChunk {
  deviceId: string;
  start: number;
  end: number;
  path: string;
  operationCount: number;
  maxSequence: number;
  sha256: string;
}

export interface ManifestSnapshotIndex {
  id: string;
  path: string;
  upTo: Record<string, number>;
  createdAt: string;
  sha256: string;
}

export interface FileManifest {
  schemaVersion: number;
  format: string;
  prefix: string;
  createdAt: string;
  updatedAt: string;
  revision: number;
  devices: ManifestDevice[];
  chunks: ManifestChunk[];
  snapshots: ManifestSnapshotIndex[];
  checksum: string;
  /** Fields written by a newer client, preserved on rewrite. */
  extra: Record<string, Object>;
}

export interface FileSnapshot {
  schemaVersion: number;
  format: string;
  snapshotId: string;
  createdAt: string;
  deviceId: string;
  cursor: Record<string, number>;
  games: Game[];
  sessions: PlaySession[];
}

interface KeyValue {
  key: string;
  value: string;
}

const KNOWN_MANIFEST_KEYS: string[] = [
  'schemaVersion', 'format', 'prefix', 'createdAt', 'updatedAt',
  'revision', 'devices', 'chunks', 'snapshots', 'checksum'
];

export class ManifestError extends Error {
  code: string;

  constructor(code: string, message: string) {
    super(message);
    this.code = code;
  }
}

/** Canonical JSON helpers. */
export class CanonicalJson {
  /**
   * Escapes a string for canonical output: only `"`, `\` and C0 controls.
   * Non-ASCII, `/`, `<`, `>` and `&` stay raw, which matches the Go and Swift
   * implementations byte for byte.
   */
  static quote(value: string): string {
    let out: string = '"';
    for (let i = 0; i < value.length; i++) {
      const code: number = value.charCodeAt(i);
      const ch: string = value.charAt(i);
      if (ch === '"') {
        out += '\\"';
      } else if (ch === '\\') {
        out += '\\\\';
      } else if (ch === '\n') {
        out += '\\n';
      } else if (ch === '\r') {
        out += '\\r';
      } else if (ch === '\t') {
        out += '\\t';
      } else if (code === 0x08) {
        out += '\\b';
      } else if (code === 0x0C) {
        out += '\\f';
      } else if (code < 0x20) {
        const hexValue: string = code.toString(16);
        out += `\\u00${hexValue.length === 1 ? '0' + hexValue : hexValue}`;
      } else {
        out += ch;
      }
    }
    return `${out}"`;
  }

  /** Serializes an unknown manifest field in canonical form. */
  static loose(value: Object | null): string {
    if (value === null) {
      return 'null';
    }
    if (Array.isArray(value)) {
      const items: Object[] = value as Object[];
      const parts: string[] = [];
      for (let i = 0; i < items.length; i++) {
        parts.push(CanonicalJson.loose(items[i]));
      }
      return `[${parts.join(',')}]`;
    }
    const kind: string = typeof value;
    if (kind === 'string') {
      return CanonicalJson.quote(value as string);
    }
    if (kind === 'number') {
      const numberValue: number = value as number;
      if (!Number.isInteger(numberValue) || numberValue < 0) {
        throw new ManifestError('schema_unsupported', 'manifest 中的数字必须是非负整数');
      }
      return numberValue.toString();
    }
    if (kind === 'boolean') {
      return (value as boolean) ? 'true' : 'false';
    }
    const record: Record<string, Object> = value as Record<string, Object>;
    const keys: string[] = Object.keys(record);
    keys.sort(CanonicalJson.compare);
    const parts: string[] = [];
    for (let i = 0; i < keys.length; i++) {
      parts.push(CanonicalJson.quote(keys[i]) + ':' + CanonicalJson.loose(record[keys[i]]));
    }
    return `{${parts.join(',')}}`;
  }

  static compare(left: string, right: string): number {
    if (left === right) {
      return 0;
    }
    return left < right ? -1 : 1;
  }
}

/** Paths inside a file backend. */
export class SyncPaths {
  static readonly MANIFEST: string = 'manifest.v1.enc';

  static pad(value: number): string {
    let text: string = value.toString();
    while (text.length < 10) {
      text = `0${text}`;
    }
    return text;
  }

  static chunk(deviceId: string, start: number, end: number): string {
    return `changes/${deviceId.toLowerCase()}/${SyncPaths.pad(start)}-${SyncPaths.pad(end)}.json.enc`;
  }

  static snapshot(id: string): string {
    return `snapshots/${id}.json.enc`;
  }

  static parseChunkPath(path: string): ManifestChunk | null {
    const parts: string[] = path.split('/');
    if (parts.length !== 3 || parts[0] !== 'changes') {
      return null;
    }
    const name: string = parts[2];
    if (!name.endsWith('.json.enc')) {
      return null;
    }
    const bounds: string[] = name.substring(0, name.length - '.json.enc'.length).split('-');
    if (bounds.length !== 2 || bounds[0].length !== 10 || bounds[1].length !== 10) {
      return null;
    }
    const start: number = Number(bounds[0]);
    const end: number = Number(bounds[1]);
    if (Number.isNaN(start) || Number.isNaN(end) || start <= 0 || end < start) {
      return null;
    }
    return {
      deviceId: parts[1].toLowerCase(),
      start: start,
      end: end,
      path: path,
      operationCount: 1,
      maxSequence: end,
      sha256: ''
    };
  }
}

export class FileManifestCodec {
  static fresh(prefix: string, now: string): FileManifest {
    return {
      schemaVersion: SCHEMA_VERSION,
      format: SYNC_FORMAT,
      prefix: prefix,
      createdAt: now,
      updatedAt: now,
      revision: 0,
      devices: [],
      chunks: [],
      snapshots: [],
      checksum: '',
      extra: {}
    };
  }

  static decode(text: string): FileManifest {
    const raw: Record<string, Object> = JSON.parse(text) as Record<string, Object>;
    const manifest: FileManifest = {
      schemaVersion: raw['schemaVersion'] as number,
      format: raw['format'] as string,
      prefix: raw['prefix'] as string,
      createdAt: raw['createdAt'] as string,
      updatedAt: raw['updatedAt'] as string,
      revision: raw['revision'] as number,
      devices: raw['devices'] as ManifestDevice[],
      chunks: raw['chunks'] as ManifestChunk[],
      snapshots: raw['snapshots'] as ManifestSnapshotIndex[],
      checksum: raw['checksum'] as string,
      extra: {}
    };
    const keys: string[] = Object.keys(raw);
    for (let i = 0; i < keys.length; i++) {
      if (KNOWN_MANIFEST_KEYS.indexOf(keys[i]) < 0) {
        manifest.extra[keys[i]] = raw[keys[i]];
      }
    }
    return manifest;
  }

  static sortedChunks(chunks: ManifestChunk[]): ManifestChunk[] {
    const copy: ManifestChunk[] = chunks.slice();
    copy.sort((left: ManifestChunk, right: ManifestChunk): number => {
      if (left.deviceId !== right.deviceId) {
        return CanonicalJson.compare(left.deviceId, right.deviceId);
      }
      return left.start - right.start;
    });
    return copy;
  }

  static sortedSnapshots(snapshots: ManifestSnapshotIndex[]): ManifestSnapshotIndex[] {
    const copy: ManifestSnapshotIndex[] = snapshots.slice();
    copy.sort((left: ManifestSnapshotIndex, right: ManifestSnapshotIndex): number => {
      if (left.createdAt !== right.createdAt) {
        return CanonicalJson.compare(left.createdAt, right.createdAt);
      }
      return CanonicalJson.compare(left.id, right.id);
    });
    return copy;
  }

  static sortedDevices(devices: ManifestDevice[]): ManifestDevice[] {
    const copy: ManifestDevice[] = devices.slice();
    copy.sort((left: ManifestDevice, right: ManifestDevice): number =>
      CanonicalJson.compare(left.deviceId, right.deviceId));
    return copy;
  }

  private static chunkJson(chunk: ManifestChunk): string {
    const pairFields: KeyValue[] = [
      { key: 'deviceId', value: CanonicalJson.quote(chunk.deviceId) },
      { key: 'end', value: chunk.end.toString() },
      { key: 'maxSequence', value: chunk.maxSequence.toString() },
      { key: 'operationCount', value: chunk.operationCount.toString() },
      { key: 'path', value: CanonicalJson.quote(chunk.path) },
      { key: 'sha256', value: CanonicalJson.quote(chunk.sha256) },
      { key: 'start', value: chunk.start.toString() }
    ];
    pairFields.sort((left: KeyValue, right: KeyValue): number => CanonicalJson.compare(left.key, right.key));
    return `{${pairFields.map((pair: KeyValue): string => `${CanonicalJson.quote(pair.key)}:${pair.value}`).join(',')}}`;
  }

  private static deviceJson(device: ManifestDevice): string {
    const pairFields: KeyValue[] = [
      { key: 'deviceId', value: CanonicalJson.quote(device.deviceId) },
      { key: 'displayName', value: CanonicalJson.quote(device.displayName) },
      { key: 'lastSeenAt', value: CanonicalJson.quote(device.lastSeenAt) },
      { key: 'platform', value: CanonicalJson.quote(device.platform) }
    ];
    pairFields.sort((left: KeyValue, right: KeyValue): number => CanonicalJson.compare(left.key, right.key));
    return `{${pairFields.map((pair: KeyValue): string => `${CanonicalJson.quote(pair.key)}:${pair.value}`).join(',')}}`;
  }

  private static snapshotJson(snapshot: ManifestSnapshotIndex): string {
    const upToKeys: string[] = Object.keys(snapshot.upTo);
    upToKeys.sort(CanonicalJson.compare);
    const upToParts: string[] = upToKeys.map((key: string): string =>
      `${CanonicalJson.quote(key)}:${snapshot.upTo[key].toString()}`);
    const pairFields: KeyValue[] = [
      { key: 'createdAt', value: CanonicalJson.quote(snapshot.createdAt) },
      { key: 'id', value: CanonicalJson.quote(snapshot.id) },
      { key: 'path', value: CanonicalJson.quote(snapshot.path) },
      { key: 'sha256', value: CanonicalJson.quote(snapshot.sha256) },
      { key: 'upTo', value: `{${upToParts.join(',')}}` }
    ];
    pairFields.sort((left: KeyValue, right: KeyValue): number => CanonicalJson.compare(left.key, right.key));
    return `{${pairFields.map((pair: KeyValue): string => `${CanonicalJson.quote(pair.key)}:${pair.value}`).join(',')}}`;
  }

  static canonical(manifest: FileManifest, includeChecksum: boolean): string {
    const chunkParts: string[] = FileManifestCodec.sortedChunks(manifest.chunks)
      .map((chunk: ManifestChunk): string => FileManifestCodec.chunkJson(chunk));
    const deviceParts: string[] = FileManifestCodec.sortedDevices(manifest.devices)
      .map((device: ManifestDevice): string => FileManifestCodec.deviceJson(device));
    const snapshotParts: string[] = FileManifestCodec.sortedSnapshots(manifest.snapshots)
      .map((snapshot: ManifestSnapshotIndex): string => FileManifestCodec.snapshotJson(snapshot));

    const pairFields: KeyValue[] = [
      { key: 'chunks', value: `[${chunkParts.join(',')}]` },
      { key: 'createdAt', value: CanonicalJson.quote(manifest.createdAt) },
      { key: 'devices', value: `[${deviceParts.join(',')}]` },
      { key: 'format', value: CanonicalJson.quote(manifest.format) },
      { key: 'prefix', value: CanonicalJson.quote(manifest.prefix) },
      { key: 'revision', value: manifest.revision.toString() },
      { key: 'schemaVersion', value: manifest.schemaVersion.toString() },
      { key: 'snapshots', value: `[${snapshotParts.join(',')}]` },
      { key: 'updatedAt', value: CanonicalJson.quote(manifest.updatedAt) }
    ];
    if (includeChecksum) {
      pairFields.push({ key: 'checksum', value: CanonicalJson.quote(manifest.checksum) });
    }
    const extraKeys: string[] = Object.keys(manifest.extra);
    for (let i = 0; i < extraKeys.length; i++) {
      if (KNOWN_MANIFEST_KEYS.indexOf(extraKeys[i]) < 0) {
        pairFields.push({ key: extraKeys[i], value: CanonicalJson.loose(manifest.extra[extraKeys[i]]) });
      }
    }
    pairFields.sort((left: KeyValue, right: KeyValue): number => CanonicalJson.compare(left.key, right.key));
    return `{${pairFields.map((pair: KeyValue): string => `${CanonicalJson.quote(pair.key)}:${pair.value}`).join(',')}}`;
  }

  static async checksum(manifest: FileManifest): Promise<string> {
    return SyncCrypto.sha256Hex(utf8(FileManifestCodec.canonical(manifest, false)));
  }

  static async seal(manifest: FileManifest): Promise<void> {
    manifest.checksum = await FileManifestCodec.checksum(manifest);
  }

  /** Object bytes written to the backend: canonical JSON including the checksum. */
  static encodedObject(manifest: FileManifest): string {
    return FileManifestCodec.canonical(manifest, true);
  }

  static async verify(manifest: FileManifest): Promise<void> {
    if (manifest.schemaVersion !== SCHEMA_VERSION) {
      throw new ManifestError('schema_unsupported', `schemaVersion ${manifest.schemaVersion}`);
    }
    if (manifest.format !== SYNC_FORMAT) {
      throw new ManifestError('schema_unsupported', `format ${manifest.format}`);
    }
    if (manifest.checksum.length === 0) {
      throw new ManifestError('integrity_failed', '缺少 checksum');
    }
    const expected: string = await FileManifestCodec.checksum(manifest);
    if (expected.toLowerCase() !== manifest.checksum.toLowerCase()) {
      throw new ManifestError('integrity_failed', 'checksum 不匹配');
    }
    for (let i = 0; i < manifest.chunks.length; i++) {
      const chunk: ManifestChunk = manifest.chunks[i];
      const parsed: ManifestChunk | null = SyncPaths.parseChunkPath(chunk.path);
      if (parsed === null || parsed.deviceId !== chunk.deviceId.toLowerCase() ||
        parsed.start !== chunk.start || parsed.end !== chunk.end) {
        throw new ManifestError('integrity_failed', `chunk 索引与路径不一致：${chunk.path}`);
      }
      if (chunk.start <= 0 || chunk.end < chunk.start || chunk.maxSequence !== chunk.end ||
        chunk.operationCount <= 0) {
        throw new ManifestError('integrity_failed', `chunk 区间非法：${chunk.path}`);
      }
    }
  }

  static cursor(manifest: FileManifest): Record<string, number> {
    const cursor: Record<string, number> = {};
    for (let i = 0; i < manifest.chunks.length; i++) {
      const chunk: ManifestChunk = manifest.chunks[i];
      const current: number = cursor[chunk.deviceId] === undefined ? 0 : cursor[chunk.deviceId];
      if (chunk.end > current) {
        cursor[chunk.deviceId] = chunk.end;
      }
    }
    return cursor;
  }

  static operationCount(manifest: FileManifest): number {
    let total: number = 0;
    for (let i = 0; i < manifest.chunks.length; i++) {
      total += manifest.chunks[i].operationCount;
    }
    return total;
  }

  static latestSnapshot(manifest: FileManifest): ManifestSnapshotIndex | null {
    let latest: ManifestSnapshotIndex | null = null;
    for (let i = 0; i < manifest.snapshots.length; i++) {
      const candidate: ManifestSnapshotIndex = manifest.snapshots[i];
      if (latest === null) {
        latest = candidate;
        continue;
      }
      if (candidate.createdAt > latest.createdAt ||
        (candidate.createdAt === latest.createdAt && candidate.id > latest.id)) {
        latest = candidate;
      }
    }
    return latest;
  }

  static chunksFor(manifest: FileManifest, deviceId: string): ManifestChunk[] {
    const result: ManifestChunk[] = [];
    for (let i = 0; i < manifest.chunks.length; i++) {
      if (manifest.chunks[i].deviceId === deviceId.toLowerCase()) {
        result.push(manifest.chunks[i]);
      }
    }
    result.sort((left: ManifestChunk, right: ManifestChunk): number => left.start - right.start);
    return result;
  }

  static upsertDevice(manifest: FileManifest, deviceId: string, displayName: string,
    platform: string, lastSeenAt: string): void {
    const entry: ManifestDevice = {
      deviceId: deviceId.toLowerCase(),
      displayName: displayName,
      platform: platform,
      lastSeenAt: lastSeenAt
    };
    for (let i = 0; i < manifest.devices.length; i++) {
      if (manifest.devices[i].deviceId === entry.deviceId) {
        manifest.devices[i] = entry;
        return;
      }
    }
    manifest.devices.push(entry);
  }

  static addChunks(manifest: FileManifest, chunks: ManifestChunk[], now: string): void {
    for (let i = 0; i < chunks.length; i++) {
      let exists: boolean = false;
      for (let j = 0; j < manifest.chunks.length; j++) {
        if (manifest.chunks[j].path === chunks[i].path) {
          exists = true;
          break;
        }
      }
      if (!exists) {
        manifest.chunks.push(chunks[i]);
      }
    }
    manifest.updatedAt = now;
  }

  static addSnapshot(manifest: FileManifest, snapshot: ManifestSnapshotIndex, retention: number,
    now: string): void {
    const kept: ManifestSnapshotIndex[] = [];
    for (let i = 0; i < manifest.snapshots.length; i++) {
      if (manifest.snapshots[i].id !== snapshot.id) {
        kept.push(manifest.snapshots[i]);
      }
    }
    kept.push(snapshot);
    const sorted: ManifestSnapshotIndex[] = FileManifestCodec.sortedSnapshots(kept);
    const limit: number = retention < 1 ? 1 : retention;
    manifest.snapshots = sorted.length > limit ? sorted.slice(sorted.length - limit) : sorted;
    manifest.updatedAt = now;
  }
}

export class SnapshotCodec {
  static encode(snapshot: FileSnapshot): string {
    return JSON.stringify(snapshot);
  }

  static decode(text: string): FileSnapshot {
    return JSON.parse(text) as FileSnapshot;
  }

  static maxCounter(snapshot: FileSnapshot): number {
    let highest: number = 0;
    for (let i = 0; i < snapshot.games.length; i++) {
      const versions: Record<string, Object> = snapshot.games[i].fieldVersions as Record<string, Object>;
      const keys: string[] = Object.keys(versions);
      for (let j = 0; j < keys.length; j++) {
        const stamp: Object = versions[keys[j]];
        const counter: number = (stamp as Record<string, number>)['counter'] as number;
        if (counter > highest) {
          highest = counter;
        }
      }
    }
    for (let i = 0; i < snapshot.sessions.length; i++) {
      const versions: Record<string, Object> = snapshot.sessions[i].fieldVersions as Record<string, Object>;
      const keys: string[] = Object.keys(versions);
      for (let j = 0; j < keys.length; j++) {
        const stamp: Object = versions[keys[j]];
        const counter: number = (stamp as Record<string, number>)['counter'] as number;
        if (counter > highest) {
          highest = counter;
        }
      }
    }
    const cursorKeys: string[] = Object.keys(snapshot.cursor);
    for (let i = 0; i < cursorKeys.length; i++) {
      const value: number = snapshot.cursor[cursorKeys[i]];
      if (value > highest) {
        highest = value;
      }
    }
    return highest;
  }
}
