// Calendar arithmetic in the user's time zone.
//
// The Worker runs in UTC, but the app stores a whole-day date as midnight
// *where the user is*, and "today" and "this week" are the user's. Everything
// here takes an IANA zone and works through Intl, which is the only time-zone
// database a Worker has.

export interface ZonedParts {
  year: number;
  month: number; // 1-12
  day: number;
  hour: number;
  minute: number;
  second: number;
  weekday: number; // 0 = Sunday
}

const formatters = new Map<string, Intl.DateTimeFormat>();

function formatter(timeZone: string): Intl.DateTimeFormat {
  let existing = formatters.get(timeZone);
  if (!existing) {
    existing = new Intl.DateTimeFormat("en-US", {
      timeZone,
      hourCycle: "h23",
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
      second: "2-digit",
      weekday: "short",
    });
    formatters.set(timeZone, existing);
  }
  return existing;
}

const weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];

export function zonedParts(ms: number, timeZone: string): ZonedParts {
  const parts: Record<string, string> = {};
  for (const part of formatter(timeZone).formatToParts(new Date(ms))) parts[part.type] = part.value;
  return {
    year: Number(parts.year),
    month: Number(parts.month),
    day: Number(parts.day),
    hour: Number(parts.hour),
    minute: Number(parts.minute),
    second: Number(parts.second),
    weekday: weekdays.indexOf(parts.weekday ?? "Sun"),
  };
}

/** The zone's offset from UTC at an instant, in milliseconds (east positive). */
export function offsetAt(ms: number, timeZone: string): number {
  const p = zonedParts(ms, timeZone);
  const asUTC = Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second);
  return asUTC - Math.floor(ms / 1000) * 1000;
}

/**
 * The instant a wall-clock time names in the zone.
 *
 * Two passes, because the offset to subtract depends on the instant being
 * found; the second pass settles it across a DST change. A wall time that a
 * spring-forward skips resolves to the instant just after the gap.
 */
export function fromZoned(
  year: number, month: number, day: number,
  hour: number, minute: number, second: number,
  timeZone: string,
): number {
  const naive = Date.UTC(year, month - 1, day, hour, minute, second);
  let guess = naive - offsetAt(naive, timeZone);
  guess = naive - offsetAt(guess, timeZone);
  return guess;
}

export function startOfDay(ms: number, timeZone: string): number {
  const p = zonedParts(ms, timeZone);
  return fromZoned(p.year, p.month, p.day, 0, 0, 0, timeZone);
}

/** Midnight `days` days after the day containing `ms`. Safe across DST. */
export function addDays(ms: number, days: number, timeZone: string): number {
  const p = zonedParts(ms, timeZone);
  // Date.UTC normalizes day overflow ("November 35th"), which is what makes
  // this safe at month and year ends.
  const shifted = new Date(Date.UTC(p.year, p.month - 1, p.day + days));
  return fromZoned(shifted.getUTCFullYear(), shifted.getUTCMonth() + 1, shifted.getUTCDate(), 0, 0, 0, timeZone);
}

/** Midnight on the first day of the week containing `ms`. */
export function startOfWeek(ms: number, timeZone: string, mondayFirst: boolean): number {
  const weekday = zonedParts(ms, timeZone).weekday;
  const back = (weekday - (mondayFirst ? 1 : 0) + 7) % 7;
  return addDays(ms, -back, timeZone);
}

/** How far before a week's first day an anchor may fall and still name it: `WeekMath.anchorSlackDays`. */
const ANCHOR_SLACK_DAYS = 2;

/**
 * The first day of the week a stored `weekAnchor` names, as this server counts
 * weeks. The device that wrote it may start its weeks on another day, or be in
 * another time zone, so Sunday's date can name the week that starts on Monday.
 * Mirrors `WeekMath.startOfWeek(forAnchor:)` in the app.
 */
export function startOfAnchoredWeek(anchor: number, timeZone: string, mondayFirst: boolean): number {
  return startOfWeek(addDays(anchor, ANCHOR_SLACK_DAYS, timeZone), timeZone, mondayFirst);
}

const pad = (n: number, width = 2) => String(n).padStart(width, "0");

/** `YYYY-MM-DD` for the day containing `ms`, in the zone. */
export function dateString(ms: number, timeZone: string): string {
  const p = zonedParts(ms, timeZone);
  return `${pad(p.year, 4)}-${pad(p.month)}-${pad(p.day)}`;
}

/** ISO 8601 with the zone's offset at that instant, e.g. `2026-11-12T15:30:00-07:00`. */
export function dateTimeString(ms: number, timeZone: string): string {
  const p = zonedParts(ms, timeZone);
  const offsetMinutes = Math.round(offsetAt(ms, timeZone) / 60000);
  const sign = offsetMinutes < 0 ? "-" : "+";
  const abs = Math.abs(offsetMinutes);
  return `${pad(p.year, 4)}-${pad(p.month)}-${pad(p.day)}T${pad(p.hour)}:${pad(p.minute)}:${pad(p.second)}` +
    `${sign}${pad(Math.floor(abs / 60))}:${pad(abs % 60)}`;
}

export class DateInputError extends Error {}

/**
 * Read a date argument, keeping whether it named a time of day.
 *
 * A bare `YYYY-MM-DD` is a whole day, stored as its midnight the way the app
 * stores an untimed date. Anything with a time is timed — even midnight,
 * since the caller said so. A date-time without an offset is wall-clock time
 * in the user's zone.
 */
export function parseDateInput(text: string, field: string, timeZone: string): { ms: number; hasTime: boolean } {
  const trimmed = text.trim();

  const day = /^(\d{4})-(\d{2})-(\d{2})$/.exec(trimmed);
  if (day) {
    const [y, m, d] = [Number(day[1]), Number(day[2]), Number(day[3])];
    if (!isRealDate(y, m, d)) throw new DateInputError(`${field} “${text}” is not a real date.`);
    return { ms: fromZoned(y, m, d, 0, 0, 0, timeZone), hasTime: false };
  }

  const timed = /^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?(Z|[+-]\d{2}:?\d{2})?$/.exec(trimmed);
  if (timed) {
    const [y, m, d, h, mi] = [1, 2, 3, 4, 5].map((i) => Number(timed[i]));
    const s = timed[6] ? Number(timed[6]) : 0;
    if (!isRealDate(y!, m!, d!) || h! > 23 || mi! > 59 || s > 59) {
      throw new DateInputError(`${field} “${text}” is not a real date and time.`);
    }
    const zone = timed[7];
    if (!zone) return { ms: fromZoned(y!, m!, d!, h!, mi!, s, timeZone), hasTime: true };
    let offset = 0;
    if (zone !== "Z") {
      const sign = zone.startsWith("-") ? -1 : 1;
      const digits = zone.slice(1).replace(":", "");
      offset = sign * (Number(digits.slice(0, 2)) * 60 + Number(digits.slice(2))) * 60000;
    }
    return { ms: Date.UTC(y!, m! - 1, d!, h!, mi!, s) - offset, hasTime: true };
  }

  throw new DateInputError(`${field} “${text}” is not a date. Use YYYY-MM-DD, or YYYY-MM-DDTHH:MM for a time.`);
}

function isRealDate(y: number, m: number, d: number): boolean {
  const date = new Date(Date.UTC(y, m - 1, d));
  return date.getUTCFullYear() === y && date.getUTCMonth() === m - 1 && date.getUTCDate() === d;
}
