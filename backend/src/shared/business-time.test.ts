import assert from 'node:assert/strict';
import test from 'node:test';
import { businessDateKey, businessDayBoundary, parseBusinessInstant } from './business-time';

test('cash instants with UTC, explicit offset, and legacy wall time agree', () => {
  const opened = parseBusinessInstant('2026-11-28T12:42:00Z');
  const movement = parseBusinessInstant('2026-11-28T09:43:00');
  const closed = parseBusinessInstant('2026-11-28T09:45:00-03:00');
  assert.equal(movement.toISOString(), '2026-11-28T12:43:00.000Z');
  assert.ok(opened < movement && movement < closed);
});

test('commercial days and months start at local midnight, including historical daylight time', () => {
  assert.equal(businessDateKey(new Date('2026-12-01T02:59:59.999Z')), '2026-11-30');
  assert.equal(businessDateKey(new Date('2026-12-01T03:00:00Z')), '2026-12-01');
  assert.equal(businessDayBoundary(new Date('2026-12-01')).toISOString(), '2026-12-01T03:00:00.000Z');
  assert.equal(businessDayBoundary(new Date('2018-11-05')).toISOString(), '2018-11-05T02:00:00.000Z');
});
