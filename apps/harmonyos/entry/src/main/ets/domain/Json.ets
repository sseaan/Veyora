/**
 * Canonical JSON text helpers.
 *
 * Field values travel as canonical JSON text, mirroring Go's json.RawMessage and
 * the Swift JSONValue store: the merge engine compares text, and unknown fields
 * can be preserved without a typed model.
 */

export function encodeValue(value: Object | null): string {
  return JSON.stringify(value);
}

export function encodeString(value: string): string {
  return JSON.stringify(value);
}

export function encodeNullableString(value: string | null): string {
  return value === null ? 'null' : JSON.stringify(value);
}

export function encodeNumber(value: number | null): string {
  return value === null ? 'null' : JSON.stringify(value);
}

export function decodeNullableString(text: string | null): string | null {
  if (text === null || text.length === 0) {
    return null;
  }
  const value: Object | null = JSON.parse(text) as Object | null;
  if (typeof value === 'string') {
    return value as string;
  }
  return null;
}

export function decodeString(text: string | null, fallback: string): string {
  const value: string | null = decodeNullableString(text);
  return value === null ? fallback : value;
}

export function decodeNumber(text: string | null): number | null {
  if (text === null || text.length === 0) {
    return null;
  }
  const value: Object | null = JSON.parse(text) as Object | null;
  if (typeof value === 'number') {
    return value as number;
  }
  return null;
}

export function decodeBoolean(text: string | null): boolean | null {
  if (text === null || text.length === 0) {
    return null;
  }
  const value: Object | null = JSON.parse(text) as Object | null;
  if (typeof value === 'boolean') {
    return value as boolean;
  }
  return null;
}

export function decodeStringArray(text: string | null): string[] {
  if (text === null || text.length === 0) {
    return [];
  }
  const value: Object | null = JSON.parse(text) as Object | null;
  if (!Array.isArray(value)) {
    return [];
  }
  const items: Object[] = value as Object[];
  const result: string[] = [];
  for (let i = 0; i < items.length; i++) {
    const item: Object = items[i];
    if (typeof item === 'string') {
      result.push(item as string);
    }
  }
  return result;
}

export function encodeStringArray(values: string[]): string {
  return JSON.stringify(values);
}

export function isNull(text: string | null): boolean {
  return text === null || text === 'null' || text.length === 0;
}

export function parseObject<T>(text: string, fallback: T): T {
  try {
    const value: T = JSON.parse(text) as T;
    return value;
  } catch (error) {
    return fallback;
  }
}

export function cloneObject<T>(value: T): T {
  return JSON.parse(JSON.stringify(value)) as T;
}
