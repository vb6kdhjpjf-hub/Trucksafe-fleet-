import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { getIsraelCalendarDate, addIsraelCalendarDays, differenceInCalendarDays, getIsraelCalendarDayRange } from "../../lib/israel-date.mjs";

test("Israel calendar date changes at midnight in Israel, not UTC midnight", () => {
  assert.equal(getIsraelCalendarDate(new Date("2026-11-14T21:59:59.999Z")), "2026-11-14");
  assert.equal(getIsraelCalendarDate(new Date("2026-11-14T22:00:00.000Z")), "2026-11-15");
});

test("Israel date helper follows the summer UTC+3 offset", () => {
  assert.equal(getIsraelCalendarDate(new Date("2026-07-01T20:59:59.999Z")), "2026-07-01");
  assert.equal(getIsraelCalendarDate(new Date("2026-07-01T21:00:00.000Z")), "2026-07-02");
});

test("calendar day addition handles month, year and leap-day boundaries", () => {
  assert.equal(addIsraelCalendarDays("2026-11-15", 30), "2026-12-15");
  assert.equal(addIsraelCalendarDays("2026-12-31", 1), "2027-01-01");
  assert.equal(addIsraelCalendarDays("2028-02-28", 1), "2028-02-29");
  assert.equal(addIsraelCalendarDays("2028-03-01", -1), "2028-02-29");
});

test("calendar day differences are calendar-based rather than 24-hour based", () => {
  assert.equal(differenceInCalendarDays("2026-04-01", "2026-03-27"), 5);
  assert.equal(differenceInCalendarDays("2026-11-15", "2026-11-14"), 1);
  assert.equal(differenceInCalendarDays("2026-11-14", "2026-11-15"), -1);
});

test("invalid dates and non-integer offsets are rejected", () => {
  assert.throws(() => addIsraelCalendarDays("2026-02-30", 1), RangeError);
  assert.throws(() => addIsraelCalendarDays("2026-11-15", 1.5), RangeError);
  assert.throws(() => differenceInCalendarDays("bad", "2026-11-15"), RangeError);
});

test("Israel calendar day ranges follow daylight-saving transitions", () => {
  const springForward = getIsraelCalendarDayRange(new Date("2026-03-27T12:00:00.000Z"));
  assert.equal(springForward.date, "2026-03-27");
  assert.equal((Date.parse(springForward.end) - Date.parse(springForward.start)) / 3600000, 23);

  const fallBack = getIsraelCalendarDayRange(new Date("2026-10-25T12:00:00.000Z"));
  assert.equal(fallBack.date, "2026-10-25");
  assert.equal((Date.parse(fallBack.end) - Date.parse(fallBack.start)) / 3600000, 25);

  const regularDay = getIsraelCalendarDayRange(new Date("2026-11-15T12:00:00.000Z"));
  assert.equal((Date.parse(regularDay.end) - Date.parse(regularDay.start)) / 3600000, 24);
});


test("daily work plan defaults use the Israel-local calendar date", async () => {
  const source = await readFile(new URL("../../app/daily-work/page.js", import.meta.url), "utf8");
  assert.match(source, /import \{ getIsraelCalendarDate \} from ["']\.\.\/\.\.\/lib\/israel-date\.mjs["']/);
  assert.match(source, /work_date:\s*getIsraelCalendarDate\(\)/);
  assert.doesNotMatch(source, /work_date:\s*new Date\(\)\.toLocaleDateString\(["']en-CA["']\)/);
});
