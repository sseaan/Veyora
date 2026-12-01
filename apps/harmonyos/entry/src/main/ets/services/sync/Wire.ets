import { ChangeOperation, WireOperation } from '../../domain/Models';

/**
 * The local outbox keeps payload values as canonical JSON text; the wire carries
 * real JSON values. These helpers convert without changing semantics.
 */
export function toWireOperation(operation: ChangeOperation): WireOperation {
  const payload: Record<string, Object> = {};
  const keys: string[] = Object.keys(operation.payload);
  for (let i = 0; i < keys.length; i++) {
    payload[keys[i]] = JSON.parse(operation.payload[keys[i]]) as Object;
  }
  return {
    opId: operation.opId,
    deviceId: operation.deviceId,
    sequence: operation.sequence,
    entityType: operation.entityType,
    entityId: operation.entityId,
    operation: operation.operation,
    payload: payload,
    fieldVersions: operation.fieldVersions,
    createdAt: operation.createdAt,
    schemaVersion: operation.schemaVersion
  };
}

export function fromWireOperation(operation: WireOperation): ChangeOperation {
  const payload: Record<string, string> = {};
  const keys: string[] = Object.keys(operation.payload);
  for (let i = 0; i < keys.length; i++) {
    payload[keys[i]] = JSON.stringify(operation.payload[keys[i]]);
  }
  return {
    opId: operation.opId,
    deviceId: operation.deviceId,
    sequence: operation.sequence,
    entityType: operation.entityType,
    entityId: operation.entityId,
    operation: operation.operation,
    payload: payload,
    fieldVersions: operation.fieldVersions,
    createdAt: operation.createdAt,
    schemaVersion: operation.schemaVersion
  };
}

export function mergeCursor(current: Record<string, number>, update: Record<string, number>): Record<string, number> {
  const result: Record<string, number> = {};
  const currentKeys: string[] = Object.keys(current);
  for (let i = 0; i < currentKeys.length; i++) {
    result[currentKeys[i]] = current[currentKeys[i]];
  }
  const updateKeys: string[] = Object.keys(update);
  for (let i = 0; i < updateKeys.length; i++) {
    const key: string = updateKeys[i];
    const value: number = update[key];
    const existing: number = result[key] === undefined ? 0 : result[key];
    if (value > existing) {
      result[key] = value;
    }
  }
  return result;
}
