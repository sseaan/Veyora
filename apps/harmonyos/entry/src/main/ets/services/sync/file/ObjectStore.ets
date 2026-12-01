import { SyncException } from '../HttpTransport';

/**
 * The subset of object-storage behaviour the encrypted file backend needs.
 * S3 and WebDAV differ only here; everything above (chunks, manifest, crypto)
 * is shared.
 */
export interface ObjectInfo {
  etag: string | null;
  size: number;
}

export interface StoredObject {
  data: Uint8Array;
  etag: string | null;
}

export const WRITE_NONE: string = 'none';
export const WRITE_IF_ABSENT: string = 'ifAbsent';
export const WRITE_IF_MATCH: string = 'ifMatch';

export interface WriteCondition {
  kind: string;
  etag: string;
}

export interface SyncObjectStore {
  head(path: string): Promise<ObjectInfo | null>;

  read(path: string): Promise<StoredObject | null>;

  /** Must fail with `precondition_failed` instead of overwriting silently. */
  write(path: string, data: Uint8Array, condition: WriteCondition): Promise<ObjectInfo>;
}

export function noCondition(): WriteCondition {
  return { kind: WRITE_NONE, etag: '' };
}

export function ifAbsent(): WriteCondition {
  return { kind: WRITE_IF_ABSENT, etag: '' };
}

export function ifMatch(etag: string): WriteCondition {
  return { kind: WRITE_IF_MATCH, etag: etag };
}

/**
 * Deterministic in-memory backend used by the HarmonyOS tests; mirrors the
 * Swift `InMemoryObjectStore` so both suites exercise the same semantics.
 */
export class MemoryObjectStore implements SyncObjectStore {
  private objects: Map<string, StoredObject> = new Map<string, StoredObject>();
  private counter: number = 0;
  writes: number = 0;
  reads: number = 0;

  async head(path: string): Promise<ObjectInfo | null> {
    const object: StoredObject | undefined = this.objects.get(path);
    if (object === undefined) {
      return null;
    }
    return { etag: object.etag, size: object.data.length };
  }

  async read(path: string): Promise<StoredObject | null> {
    this.reads += 1;
    const object: StoredObject | undefined = this.objects.get(path);
    return object === undefined ? null : object;
  }

  async write(path: string, data: Uint8Array, condition: WriteCondition): Promise<ObjectInfo> {
    const existing: StoredObject | undefined = this.objects.get(path);
    if (condition.kind === WRITE_IF_ABSENT && existing !== undefined) {
      throw new SyncException('precondition_failed', `对象已存在：${path}`);
    }
    if (condition.kind === WRITE_IF_MATCH) {
      if (existing === undefined || existing.etag !== condition.etag) {
        throw new SyncException('precondition_failed', `对象已被其他设备更新：${path}`);
      }
    }
    this.counter += 1;
    const etag: string = `etag-${this.counter}`;
    this.objects.set(path, { data: data, etag: etag });
    this.writes += 1;
    return { etag: etag, size: data.length };
  }

  // MARK: - Test helpers

  paths(): string[] {
    const result: string[] = [];
    this.objects.forEach((value: StoredObject, key: string) => {
      result.push(key);
    });
    result.sort();
    return result;
  }

  objectAt(path: string): Uint8Array | null {
    const object: StoredObject | undefined = this.objects.get(path);
    return object === undefined ? null : object.data;
  }

  remove(path: string): void {
    this.objects.delete(path);
  }

  corrupt(path: string): void {
    const object: StoredObject | undefined = this.objects.get(path);
    if (object === undefined || object.data.length === 0) {
      return;
    }
    const data: Uint8Array = object.data.slice();
    data[data.length - 1] = data[data.length - 1] ^ 0xFF;
    this.objects.set(path, { data: data, etag: object.etag });
  }
}
