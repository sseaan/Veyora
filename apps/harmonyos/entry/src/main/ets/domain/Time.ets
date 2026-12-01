/** ISO 8601 helpers. Timestamps are UTC instants without fractional seconds. */

export function isoOfDate(date: Date): string {
  const iso: string = date.toISOString();
  const dot: number = iso.indexOf('.');
  if (dot > 0) {
    return iso.substring(0, dot) + 'Z';
  }
  return iso;
}

export function nowIso(): string {
  const iso: string = new Date().toISOString();
  const dot: number = iso.indexOf('.');
  if (dot > 0) {
    return iso.substring(0, dot) + 'Z';
  }
  return iso;
}

export function isoToMillis(text: string | null): number {
  if (text === null || text.length === 0) {
    return 0;
  }
  const millis: number = Date.parse(text);
  return Number.isNaN(millis) ? 0 : millis;
}

export function formatTimestamp(text: string | null): string {
  const millis: number = isoToMillis(text);
  if (millis === 0) {
    return '—';
  }
  const date: Date = new Date(millis);
  const pad = (value: number): string => value < 10 ? '0' + value.toString() : value.toString();
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

export function formatTimeOfDay(millis: number): string {
  const date: Date = new Date(millis);
  const pad = (value: number): string => value < 10 ? '0' + value.toString() : value.toString();
  return `${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

export function formatPlaytime(seconds: number): string {
  if (seconds <= 0) {
    return '0 分钟';
  }
  const minutes: number = Math.round(seconds / 60);
  if (minutes < 60) {
    return `${minutes} 分钟`;
  }
  const hours: number = Math.floor(minutes / 60);
  const rest: number = minutes % 60;
  return rest === 0 ? `${hours} 小时` : `${hours} 小时 ${rest} 分`;
}

export function formatCompactPlaytime(seconds: number): string {
  if (seconds <= 0) {
    return '—';
  }
  const hours: number = seconds / 3600;
  if (hours >= 10) {
    return `${Math.round(hours)} h`;
  }
  if (hours >= 1) {
    return `${hours.toFixed(1)} h`;
  }
  return `${Math.max(1, Math.round(seconds / 60))} min`;
}

export function formatRating(rating: number | null): string {
  if (rating === null) {
    return '未评分';
  }
  return rating === Math.round(rating) ? rating.toFixed(0) : rating.toFixed(1);
}
