import { test } from "node:test";
import { strict as assert } from "node:assert";
import { createRequire } from "node:module";
import load from "./tsLoader.cjs";
const require = createRequire(import.meta.url);
const w = load(require.resolve("../../training plan/src/logWeather.ts"));
const plan = load(require.resolve("../../training plan/src/plan.ts"));

const hourly = (rows) => ({ hourly: {
  time: rows.map(r => r.t), temperature_2m: rows.map(r => r.temp), apparent_temperature: rows.map(r => r.feels ?? r.temp),
  precipitation: rows.map(r => r.rain ?? 0), wind_speed_10m: rows.map(r => r.wind ?? 0), weather_code: rows.map(r => r.code ?? 0) } });

test("suggested start is one hour before now", () => {
  assert.equal(w.suggestedStart(new Date(2026, 10, 23, 7, 5)), "06:05");
  assert.equal(w.suggestedStart(new Date(2026, 10, 23, 0, 30)), "23:30");
});

test("weather uses the hourly reading nearest the start time", () => {
  const data = hourly([
    { t: "2026-11-23T05:00", temp: 40, wind: 4 },
    { t: "2026-11-23T06:00", temp: 44.4, feels: 38, code: 61, wind: 7.2, rain: 0.03 },
    { t: "2026-11-23T07:00", temp: 50 },
  ]);
  assert.equal(w.describeWeather(data, "2026-11-23", "06:20"), "44°F (feels 38°) · Light rain · wind 7 mph · 0.03 in rain");
  assert.equal(w.describeWeather(data, "2026-11-23", "06:40"), "50°F · Clear · wind 0 mph");
});

test("weather is null when no reading is close or temperature is missing", () => {
  const data = hourly([{ t: "2026-11-23T05:00", temp: 40 }, { t: "2026-11-23T06:00", temp: null }]);
  assert.equal(w.describeWeather(data, "2026-11-23", "15:00"), null);
  assert.equal(w.describeWeather(data, "2026-11-23", "06:00"), null);
  assert.equal(w.describeWeather(data, "2026-11-24", "05:00"), null);
});

test("option lists are sorted and include exact race distances", () => {
  const values = w.DISTANCE_OPTIONS.map(o => o.value);
  assert.deepEqual(values, [...values].sort((a, b) => a - b));
  assert.ok(values.includes(plan.MILES_5K) && values.includes(plan.MILES_10K));
  assert.equal(w.TIME_OPTIONS[0].label, "5 min");
  assert.equal(w.TIME_OPTIONS.at(-1).label, "3 hr");
  assert.equal(w.minutesLabel(75), "1 hr 15 min");
});

test("stored values off the list stay selectable", () => {
  const withTime = w.withCurrent(w.TIME_OPTIONS, 31.2833, v => `${v}`);
  assert.ok(withTime.some(o => Math.abs(o.value - 31.2833) < 1e-6));
  assert.equal(w.withCurrent(w.TIME_OPTIONS, 45, v => `${v}`).length, w.TIME_OPTIONS.length);
  assert.equal(w.withCurrent(w.TIME_OPTIONS, 0, v => `${v}`).length, w.TIME_OPTIONS.length);
});
