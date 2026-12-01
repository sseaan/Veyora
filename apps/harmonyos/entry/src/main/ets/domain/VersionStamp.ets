/**
 * Field version stamps, identical in semantics to the Go and Swift model.
 *
 * Ordering: larger counter wins; on equal counters the lexicographically larger
 * device id wins. Equal counters from different devices are concurrent edits and
 * produce a conflict record for the losing value.
 */
export interface VersionStamp {
  deviceId: string;
  counter: number;
}

export function compareVersion(left: VersionStamp, right: VersionStamp): number {
  if (left.counter !== right.counter) {
    return left.counter < right.counter ? -1 : 1;
  }
  if (left.deviceId !== right.deviceId) {
    return left.deviceId < right.deviceId ? -1 : 1;
  }
  return 0;
}

export function isConcurrent(left: VersionStamp, right: VersionStamp): boolean {
  return left.counter === right.counter && left.deviceId !== right.deviceId;
}

export function isValidStamp(stamp: VersionStamp): boolean {
  return stamp.deviceId.length > 0 && stamp.counter >= 1;
}

export function maxCounter(versions: Record<string, VersionStamp>): number {
  let max: number = 0;
  const keys: string[] = Object.keys(versions);
  for (let i = 0; i < keys.length; i++) {
    const counter: number = versions[keys[i]].counter;
    if (counter > max) {
      max = counter;
    }
  }
  return max;
}

export function cloneVersions(versions: Record<string, VersionStamp>): Record<string, VersionStamp> {
  const result: Record<string, VersionStamp> = {};
  const keys: string[] = Object.keys(versions);
  for (let i = 0; i < keys.length; i++) {
    const key: string = keys[i];
    result[key] = { deviceId: versions[key].deviceId, counter: versions[key].counter };
  }
  return result;
}
