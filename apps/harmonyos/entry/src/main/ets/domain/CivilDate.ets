/**
 * Civil date helpers, matching the Go and Swift implementations.
 *
 * Play dates are `YYYY-MM-DD` civil dates: an instant would move sessions
 * across day boundaries when devices disagree about time zones, which would
 * corrupt streaks and the heatmap.
 */
const DAY_MS: number = 86400000;

function pad(value: number, width: number): string {
  let text: string = value.toString();
  while (text.length < width) {
    text = '0' + text;
  }
  return text;
}

export class CivilDate {
  static isValid(value: string): boolean {
    if (value.length !== 10 || value.charAt(4) !== '-' || value.charAt(7) !== '-') {
      return false;
    }
    const yearText: string = value.substring(0, 4);
    const monthText: string = value.substring(5, 7);
    const dayText: string = value.substring(8, 10);
    if (!CivilDate.isDigits(yearText) || !CivilDate.isDigits(monthText) || !CivilDate.isDigits(dayText)) {
      return false;
    }
    const year: number = Number(yearText);
    const month: number = Number(monthText);
    const day: number = Number(dayText);
    if (year < 1 || year > 9999 || month < 1 || month > 12 || day < 1 || day > 31) {
      return false;
    }
    const date: Date = new Date(Date.UTC(year, month - 1, day));
    return date.getUTCFullYear() === year && date.getUTCMonth() === month - 1 && date.getUTCDate() === day;
  }

  private static isDigits(text: string): boolean {
    for (let i = 0; i < text.length; i++) {
      const code: number = text.charCodeAt(i);
      if (code < 48 || code > 57) {
        return false;
      }
    }
    return text.length > 0;
  }

  static fromDate(date: Date): string {
    return `${pad(date.getFullYear(), 4)}-${pad(date.getMonth() + 1, 2)}-${pad(date.getDate(), 2)}`;
  }

  static today(): string {
    return CivilDate.fromDate(new Date());
  }

  static toUtcDate(value: string): Date {
    const year: number = Number(value.substring(0, 4));
    const month: number = Number(value.substring(5, 7));
    const day: number = Number(value.substring(8, 10));
    return new Date(Date.UTC(year, month - 1, day));
  }

  static toLocalDate(value: string): Date {
    const year: number = Number(value.substring(0, 4));
    const month: number = Number(value.substring(5, 7));
    const day: number = Number(value.substring(8, 10));
    return new Date(year, month - 1, day);
  }

  static unixDay(value: string): number {
    return Math.floor(CivilDate.toUtcDate(value).getTime() / DAY_MS);
  }

  static fromUnixDay(day: number): string {
    return CivilDate.fromDate(new Date(day * DAY_MS));
  }

  static addDays(value: string, days: number): string {
    return CivilDate.fromUnixDay(CivilDate.unixDay(value) + days);
  }

  static addMonths(value: string, months: number): string {
    const year: number = Number(value.substring(0, 4));
    const month: number = Number(value.substring(5, 7));
    const day: number = Number(value.substring(8, 10));
    const total: number = year * 12 + (month - 1) + months;
    const nextYear: number = Math.floor(total / 12);
    const nextMonth: number = total - nextYear * 12 + 1;
    const lastDay: number = CivilDate.daysInMonth(nextYear, nextMonth);
    return `${pad(nextYear, 4)}-${pad(nextMonth, 2)}-${pad(Math.min(day, lastDay), 2)}`;
  }

  static daysInMonth(year: number, month: number): number {
    return new Date(Date.UTC(year, month, 0)).getUTCDate();
  }

  static startOfMonth(value: string): string {
    return `${value.substring(0, 7)}-01`;
  }

  static lastDayOfMonth(value: string): string {
    const year: number = Number(value.substring(0, 4));
    const month: number = Number(value.substring(5, 7));
    return `${value.substring(0, 7)}-${pad(CivilDate.daysInMonth(year, month), 2)}`;
  }

  static startOfYear(value: string): string {
    return `${value.substring(0, 4)}-01-01`;
  }

  static monthKey(value: string): string {
    return value.substring(0, 7);
  }

  /** firstWeekday follows JavaScript: 0 = Sunday, 1 = Monday. */
  static startOfWeek(value: string, firstWeekday: number = 1): string {
    const weekday: number = CivilDate.toUtcDate(value).getUTCDay();
    const delta: number = (weekday - firstWeekday + 7) % 7;
    return CivilDate.addDays(value, -delta);
  }

  static compare(left: string, right: string): number {
    if (left < right) {
      return -1;
    }
    if (left > right) {
      return 1;
    }
    return 0;
  }

  static daysBetween(from: string, to: string): number {
    return CivilDate.unixDay(to) - CivilDate.unixDay(from);
  }

  static formatShort(value: string): string {
    const month: number = Number(value.substring(5, 7));
    const day: number = Number(value.substring(8, 10));
    return `${month}月${day}日`;
  }

  static formatFull(value: string): string {
    const year: number = Number(value.substring(0, 4));
    const month: number = Number(value.substring(5, 7));
    const day: number = Number(value.substring(8, 10));
    return `${year}年${month}月${day}日`;
  }

  static formatRelative(value: string, today: string): string {
    const delta: number = CivilDate.daysBetween(value, today);
    if (delta === 0) {
      return '今天';
    }
    if (delta === 1) {
      return '昨天';
    }
    if (delta >= 2 && delta <= 6) {
      return `${delta} 天前`;
    }
    return CivilDate.formatShort(value);
  }
}
