export const businessTimeZone = process.env.TATUZIN_BUSINESS_TIME_ZONE ?? 'America/Sao_Paulo';

const calendar = new Intl.DateTimeFormat('en-CA', {
  timeZone: businessTimeZone,
  year: 'numeric', month: '2-digit', day: '2-digit',
  hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23',
});

function wallTime(instant: Date) {
  const parts = Object.fromEntries(calendar.formatToParts(instant).map(({type, value}) => [type, value]));
  return `${parts.year}-${parts.month}-${parts.day}T${parts.hour}:${parts.minute}:${parts.second}`;
}

export function businessDateKey(instant: Date) {
  return wallTime(instant).slice(0, 10);
}

// Day labels are calendar values. UTC midnight is only their internal encoding.
export function businessCalendarDay(instant: Date) {
  return new Date(`${businessDateKey(instant)}T00:00:00.000Z`);
}

export function parseBusinessInstant(value: string): Date {
  if (!/^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?$/.test(value)) {
    return new Date(value);
  }
  const wall = new Date(`${value.replace(' ', 'T')}Z`).getTime();
  if (!Number.isFinite(wall)) return new Date(NaN);
  const offsetAt = (millis: number) =>
    new Date(`${wallTime(new Date(millis))}Z`).getTime() - Math.floor(millis / 1000) * 1000;
  const candidate = wall - offsetAt(wall);
  const adjusted = wall - offsetAt(candidate);
  if (candidate === adjusted || offsetAt(adjusted) === wall - adjusted) return new Date(adjusted);
  // A skipped wall time at the start of daylight saving resolves forward.
  return new Date(Math.max(candidate, adjusted));
}

export function businessDateBoundary(date: string, dayOffset = 0) {
  const calendarDay = new Date(`${date}T00:00:00.000Z`);
  calendarDay.setUTCDate(calendarDay.getUTCDate() + dayOffset);
  return businessDayBoundary(calendarDay);
}

export function businessDayBoundary(calendarDay: Date) {
  return parseBusinessInstant(`${calendarDay.toISOString().slice(0, 10)}T00:00:00`);
}
