import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { SyncException } from '../HttpTransport';
import {
  ObjectInfo, StoredObject, SyncObjectStore, WRITE_IF_ABSENT, WRITE_IF_MATCH, WriteCondition, noCondition
} from './ObjectStore';
import { RawResponse, mapStatus, sendRaw } from './Http';
import { normalizePrefix } from './S3Store';

/** WebDAV connection settings; the password lives in the secure store. */
export interface WebDavConfiguration {
  baseURL: string;
  prefix: string;
  username: string;
}

export function defaultWebDavConfiguration(): WebDavConfiguration {
  return { baseURL: '', prefix: 'veyora-sync', username: '' };
}

export function validateWebDavConfiguration(configuration: WebDavConfiguration): WebDavConfiguration {
  const baseURL: string = configuration.baseURL.trim();
  const username: string = configuration.username.trim();
  if (baseURL.length === 0) {
    throw new SyncException('invalid_configuration', '请填写 WebDAV 目录地址', false);
  }
  if (!baseURL.startsWith('https://') && !baseURL.startsWith('http://')) {
    throw new SyncException('invalid_configuration', 'WebDAV 地址必须以 http:// 或 https:// 开头', false);
  }
  if (baseURL.startsWith('http://')) {
    const host: string = baseURL.substring(7).split('/')[0];
    const local: boolean = host.startsWith('localhost') || host.startsWith('127.0.0.1') ||
      host.startsWith('192.168.') || host.startsWith('10.') || host.startsWith('172.');
    if (!local) {
      throw new SyncException('invalid_configuration', '远程 WebDAV 必须使用 HTTPS', false);
    }
  }
  if (username.length === 0) {
    throw new SyncException('invalid_configuration', '请填写 WebDAV 用户名', false);
  }
  return { baseURL: baseURL, prefix: normalizePrefix(configuration.prefix), username: username };
}

function encodeSegment(value: string): string {
  return encodeURIComponent(value);
}

/**
 * WebDAV object store: Basic auth, conditional PUT, binary objects.
 *
 * Servers that ignore `If-Match`/`If-None-Match` cannot corrupt data: the file
 * transport re-reads the manifest revision after writing.
 */
export class WebDavObjectStore implements SyncObjectStore {
  private configuration: WebDavConfiguration;
  private password: string;
  private authorization: string;

  constructor(configuration: WebDavConfiguration, password: string) {
    this.configuration = validateWebDavConfiguration(configuration);
    this.password = password;
    const raw: string = `${this.configuration.username}:${password}`;
    this.authorization = `Basic ${new util.Base64Helper().encodeToStringSync(new util.TextEncoder().encodeInto(raw))}`;
  }

  objectURL(path: string): string {
    let base: string = this.configuration.baseURL;
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    const key: string = [this.configuration.prefix, path]
      .filter((value: string): boolean => value.length > 0)
      .join('/');
    const encoded: string = key.split('/').map((segment: string): string => encodeSegment(segment)).join('/');
    return `${base}/${encoded}`;
  }

  private headers(condition: WriteCondition): Record<string, string> {
    const headers: Record<string, string> = {
      'Authorization': this.authorization,
      'Content-Type': 'application/octet-stream',
      'User-Agent': 'Veyora/1.0'
    };
    if (condition.kind === WRITE_IF_ABSENT) {
      headers['If-None-Match'] = '*';
    } else if (condition.kind === WRITE_IF_MATCH) {
      headers['If-Match'] = condition.etag.startsWith('"') ? condition.etag : `"${condition.etag}"`;
    }
    return headers;
  }

  async head(path: string): Promise<ObjectInfo | null> {
    const url: string = this.objectURL(path);
    const response: RawResponse = await sendRaw(url, http.RequestMethod.HEAD, this.headers(noCondition()), null);
    if (response.status === 404) {
      return null;
    }
    if (response.status === 405 || response.status === 501) {
      const fallback: RawResponse = await sendRaw(url, http.RequestMethod.GET, this.headers(noCondition()), null);
      if (fallback.status === 404) {
        return null;
      }
      if (fallback.status < 200 || fallback.status >= 300) {
        throw mapStatus(fallback.status, fallback.data, 'webdav_error');
      }
      return { etag: fallback.etag, size: fallback.data.length };
    }
    if (response.status < 200 || response.status >= 300) {
      throw mapStatus(response.status, response.data, 'webdav_error');
    }
    return {
      etag: response.etag,
      size: response.contentLength === null ? 0 : response.contentLength
    };
  }

  async read(path: string): Promise<StoredObject | null> {
    const response: RawResponse = await sendRaw(
      this.objectURL(path),
      http.RequestMethod.GET,
      this.headers(noCondition()),
      null
    );
    if (response.status === 404) {
      return null;
    }
    if (response.status < 200 || response.status >= 300) {
      throw mapStatus(response.status, response.data, 'webdav_error');
    }
    return { data: response.data, etag: response.etag };
  }

  async write(path: string, data: Uint8Array, condition: WriteCondition): Promise<ObjectInfo> {
    const url: string = this.objectURL(path);
    const response: RawResponse = await sendRaw(url, http.RequestMethod.PUT, this.headers(condition), data);
    if (response.status === 412) {
      throw new SyncException('precondition_failed', `WebDAV 条件写入失败：${path}`, true);
    }
    if (response.status === 400 || response.status === 501) {
      // Server refuses conditional headers; `.ifAbsent` has a safe fallback.
      if (condition.kind === WRITE_IF_ABSENT) {
        const existing: ObjectInfo | null = await this.head(path);
        if (existing !== null) {
          throw new SyncException('precondition_failed', `对象已存在：${path}`, true);
        }
        const retry: RawResponse = await sendRaw(url, http.RequestMethod.PUT, this.headers(noCondition()), data);
        if (retry.status < 200 || retry.status >= 300) {
          throw mapStatus(retry.status, retry.data, 'webdav_error');
        }
        return { etag: retry.etag, size: data.length };
      }
      throw new SyncException('precondition_failed', `服务器不支持条件写入：${path}`, true);
    }
    if (response.status < 200 || response.status >= 300) {
      throw mapStatus(response.status, response.data, 'webdav_error');
    }
    return { etag: response.etag, size: data.length };
  }
}
