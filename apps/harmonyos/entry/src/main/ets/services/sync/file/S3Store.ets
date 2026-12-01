import { http } from '@kit.NetworkKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { SyncException } from '../HttpTransport';
import {
  ObjectInfo, StoredObject, SyncObjectStore, WRITE_IF_ABSENT, WRITE_IF_MATCH, WriteCondition, noCondition
} from './ObjectStore';
import { RawResponse, mapStatus, sendRaw } from './Http';
import { bytesToHex, utf8 } from './Crypto';

/** S3 connection settings; the secret access key lives in the secure store. */
export interface S3Configuration {
  endpoint: string;
  bucket: string;
  region: string;
  prefix: string;
  accessKeyId: string;
  pathStyle: boolean;
}

export function defaultS3Configuration(): S3Configuration {
  return {
    endpoint: '',
    bucket: '',
    region: 'us-east-1',
    prefix: 'veyora-sync',
    accessKeyId: '',
    pathStyle: true
  };
}

export function normalizePrefix(raw: string): string {
  let text: string = raw.trim();
  while (text.startsWith('/')) {
    text = text.substring(1);
  }
  while (text.endsWith('/')) {
    text = text.substring(0, text.length - 1);
  }
  while (text.indexOf('//') >= 0) {
    text = text.replace('//', '/');
  }
  return text;
}

export function validateS3Configuration(configuration: S3Configuration): S3Configuration {
  const endpoint: string = configuration.endpoint.trim();
  const bucket: string = configuration.bucket.trim();
  const accessKeyId: string = configuration.accessKeyId.trim();
  if (endpoint.length === 0) {
    throw new SyncException('invalid_configuration', '请填写 S3 Endpoint', false);
  }
  if (!endpoint.startsWith('https://') && !endpoint.startsWith('http://')) {
    throw new SyncException('invalid_configuration', 'S3 Endpoint 必须以 http:// 或 https:// 开头', false);
  }
  if (endpoint.startsWith('http://')) {
    const host: string = endpoint.substring(7).split('/')[0];
    const local: boolean = host.startsWith('localhost') || host.startsWith('127.0.0.1') ||
      host.startsWith('192.168.') || host.startsWith('10.') || host.startsWith('172.');
    if (!local) {
      throw new SyncException('invalid_configuration', '远程 Endpoint 必须使用 HTTPS', false);
    }
  }
  if (bucket.length === 0) {
    throw new SyncException('invalid_configuration', '请填写 S3 Bucket', false);
  }
  if (accessKeyId.length === 0) {
    throw new SyncException('invalid_configuration', '请填写 S3 Access Key ID', false);
  }
  let region: string = configuration.region.trim();
  if (region.length === 0) {
    region = 'us-east-1';
  }
  return {
    endpoint: endpoint,
    bucket: bucket,
    region: region,
    prefix: normalizePrefix(configuration.prefix),
    accessKeyId: accessKeyId,
    pathStyle: configuration.pathStyle
  };
}

interface EndpointParts {
  scheme: string;
  host: string;
  port: number;
  basePath: string;
}

function parseEndpoint(endpoint: string): EndpointParts {
  const schemeEnd: number = endpoint.indexOf('://');
  const scheme: string = schemeEnd < 0 ? 'https' : endpoint.substring(0, schemeEnd);
  const remainder: string = schemeEnd < 0 ? endpoint : endpoint.substring(schemeEnd + 3);
  const slash: number = remainder.indexOf('/');
  const authority: string = slash < 0 ? remainder : remainder.substring(0, slash);
  let basePath: string = slash < 0 ? '' : remainder.substring(slash);
  while (basePath.endsWith('/')) {
    basePath = basePath.substring(0, basePath.length - 1);
  }
  const colon: number = authority.indexOf(':');
  const host: string = colon < 0 ? authority : authority.substring(0, colon);
  const port: number = colon < 0 ? (scheme === 'http' ? 80 : 443) : Number(authority.substring(colon + 1));
  return { scheme: scheme, host: host, port: port, basePath: basePath };
}

function formatDate(date: Date): string {
  const pad = (value: number): string => value < 10 ? `0${value}` : `${value}`;
  const year: string = `${date.getUTCFullYear()}`;
  const month: string = pad(date.getUTCMonth() + 1);
  const day: string = pad(date.getUTCDate());
  const hours: string = pad(date.getUTCHours());
  const minutes: string = pad(date.getUTCMinutes());
  const seconds: string = pad(date.getUTCSeconds());
  return `${year}${month}${day}T${hours}${minutes}${seconds}Z`;
}

function formatDateStamp(date: Date): string {
  return formatDate(date).substring(0, 8);
}

async function hmacSha256(key: Uint8Array, message: string): Promise<Uint8Array> {
  const generator: cryptoFramework.SymKeyGenerator = cryptoFramework.createSymKeyGenerator('HMAC');
  const symKey: cryptoFramework.SymKey = await generator.convertKey({ data: key });
  const mac: cryptoFramework.Mac = cryptoFramework.createMac('SHA256');
  await mac.init(symKey);
  await mac.update({ data: utf8(message) });
  const result: cryptoFramework.DataBlob = await mac.doFinal();
  return result.data;
}

async function sha256Hex(bytes: Uint8Array): Promise<string> {
  const md: cryptoFramework.Md = cryptoFramework.createMd('SHA256');
  await md.update({ data: bytes });
  const digest: cryptoFramework.DataBlob = await md.digest();
  return bytesToHex(digest.data);
}

async function signingKey(secret: string, dateStamp: string, region: string, service: string): Promise<Uint8Array> {
  let key: Uint8Array = await hmacSha256(utf8(`AWS4${secret}`), dateStamp);
  key = await hmacSha256(key, region);
  key = await hmacSha256(key, service);
  return hmacSha256(key, 'aws4_request');
}

/**
 * S3-compatible object store: SigV4, conditional writes, binary objects.
 * Mirrors `S3ObjectStore.swift`; keys are restricted to characters that need no
 * extra escaping.
 */
export class S3ObjectStore implements SyncObjectStore {
  private configuration: S3Configuration;
  private secretAccessKey: string;

  constructor(configuration: S3Configuration, secretAccessKey: string) {
    this.configuration = validateS3Configuration(configuration);
    this.secretAccessKey = secretAccessKey;
  }

  objectURL(path: string): string {
    const parts: EndpointParts = parseEndpoint(this.configuration.endpoint);
    const key: string = [this.configuration.prefix, path]
      .filter((value: string): boolean => value.length > 0)
      .join('/');
    const authority: string = parts.port === (parts.scheme === 'http' ? 80 : 443)
      ? parts.host
      : `${parts.host}:${parts.port}`;
    const virtualHost: boolean = !this.configuration.pathStyle && parts.host.indexOf('amazonaws.com') >= 0;
    if (virtualHost) {
      return `${parts.scheme}://${this.configuration.bucket}.${authority}${parts.basePath}/${key}`;
    }
    return `${parts.scheme}://${authority}${parts.basePath}/${this.configuration.bucket}/${key}`;
  }

  hostHeader(): string {
    const parts: EndpointParts = parseEndpoint(this.configuration.endpoint);
    return parts.port === (parts.scheme === 'http' ? 80 : 443) ? parts.host : `${parts.host}:${parts.port}`;
  }

  private async signedHeaders(method: string, url: string, payloadHash: string): Promise<Record<string, string>> {
    const date: Date = new Date();
    const amzDate: string = formatDate(date);
    const dateStamp: string = formatDateStamp(date);
    const host: string = this.hostHeader();
    const pathStart: number = url.indexOf('/', url.indexOf('://') + 3);
    const canonicalURI: string = pathStart < 0 ? '/' : url.substring(pathStart);
    const canonicalHeaders: string =
      `host:${host}\nx-amz-content-sha256:${payloadHash}\nx-amz-date:${amzDate}\n`;
    const signedHeaders: string = 'host;x-amz-content-sha256;x-amz-date';
    const canonicalRequest: string = `${method}\n${canonicalURI}\n\n${canonicalHeaders}\n${signedHeaders}\n${payloadHash}`;
    const scope: string = `${dateStamp}/${this.configuration.region}/s3/aws4_request`;
    const stringToSign: string =
      `AWS4-HMAC-SHA256\n${amzDate}\n${scope}\n${await sha256Hex(utf8(canonicalRequest))}`;
    const key: Uint8Array = await signingKey(
      this.secretAccessKey,
      dateStamp,
      this.configuration.region,
      's3'
    );
    const signature: string = bytesToHex(await hmacSha256(key, stringToSign));
    return {
      'x-amz-date': amzDate,
      'x-amz-content-sha256': payloadHash,
      'Authorization': `AWS4-HMAC-SHA256 Credential=${this.configuration.accessKeyId}/${scope}, ` +
        `SignedHeaders=${signedHeaders}, Signature=${signature}`
    };
  }

  private async send(
    method: http.RequestMethod,
    path: string,
    body: Uint8Array | null,
    condition: WriteCondition
  ): Promise<RawResponse> {
    const url: string = this.objectURL(path);
    const payload: Uint8Array = body === null ? new Uint8Array(0) : body;
    const payloadHash: string = await sha256Hex(payload);
    const headers: Record<string, string> = await this.signedHeaders(method === http.RequestMethod.GET
      ? 'GET' : method === http.RequestMethod.HEAD ? 'HEAD' : 'PUT', url, payloadHash);
    headers['Content-Type'] = 'application/octet-stream';
    if (condition.kind === WRITE_IF_ABSENT) {
      headers['If-None-Match'] = '*';
    } else if (condition.kind === WRITE_IF_MATCH) {
      headers['If-Match'] = condition.etag.startsWith('"') ? condition.etag : `"${condition.etag}"`;
    }
    return sendRaw(url, method, headers, body);
  }

  async head(path: string): Promise<ObjectInfo | null> {
    const response: RawResponse = await this.send(http.RequestMethod.HEAD, path, null, noCondition());
    if (response.status === 404) {
      return null;
    }
    if (response.status < 200 || response.status >= 300) {
      throw mapStatus(response.status, response.data, 's3_error');
    }
    return { etag: response.etag, size: response.contentLength === null ? 0 : response.contentLength };
  }

  async read(path: string): Promise<StoredObject | null> {
    const response: RawResponse = await this.send(http.RequestMethod.GET, path, null, noCondition());
    if (response.status === 404) {
      return null;
    }
    if (response.status < 200 || response.status >= 300) {
      throw mapStatus(response.status, response.data, 's3_error');
    }
    return { data: response.data, etag: response.etag };
  }

  async write(path: string, data: Uint8Array, condition: WriteCondition): Promise<ObjectInfo> {
    const response: RawResponse = await this.send(http.RequestMethod.PUT, path, data, condition);
    if (response.status === 412) {
      throw new SyncException('precondition_failed', `S3 条件写入失败：${path}`, true);
    }
    if (response.status < 200 || response.status >= 300) {
      throw mapStatus(response.status, response.data, 's3_error');
    }
    return { etag: response.etag, size: data.length };
  }

}
