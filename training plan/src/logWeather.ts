import { MILES_10K, MILES_5K } from "./plan";

export type HourlyWeather = {
  hourly: {
    time: string[];
    temperature_2m: (number | null)[];
    apparent_temperature?: (number | null)[];
    precipitation?: (number | null)[];
    wind_speed_10m?: (number | null)[];
    weather_code?: (number | null)[];
  };
};

const pad = (n: number) => String(n).padStart(2, "0");
const minutesOf = (time: string) => Number(time.slice(0, 2)) * 60 + Number(time.slice(3, 5));

// The default start time for a new log: one hour before now, local time.
export function suggestedStart(now = new Date()) {
  const d = new Date(now.getTime() - 60 * 60 * 1000);
  return `${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

const CODES: Record<number, string> = {
  0: "Clear", 1: "Mostly clear", 2: "Partly cloudy", 3: "Overcast", 45: "Fog", 48: "Fog",
  51: "Light drizzle", 53: "Drizzle", 55: "Heavy drizzle", 56: "Freezing drizzle", 57: "Freezing drizzle",
  61: "Light rain", 63: "Rain", 65: "Heavy rain", 66: "Freezing rain", 67: "Freezing rain",
  71: "Light snow", 73: "Snow", 75: "Heavy snow", 77: "Snow grains",
  80: "Light showers", 81: "Showers", 82: "Heavy showers", 85: "Snow showers", 86: "Heavy snow showers",
  95: "Thunderstorm", 96: "Thunderstorm, hail", 99: "Thunderstorm, hail",
};

// Summarizes the hourly reading nearest `time` (HH:MM) on `date`, e.g.
// "52°F (feels 49°) · Light rain · wind 7 mph". Null when nothing is close enough.
export function describeWeather(data: HourlyWeather, date: string, time: string): string | null {
  const target = minutesOf(time);
  let best = -1, gap = Infinity;
  data.hourly.time.forEach((t, i) => {
    if (t.slice(0, 10) !== date) return;
    const diff = Math.abs(minutesOf(t.slice(11, 16)) - target);
    if (diff < gap) { best = i; gap = diff; }
  });
  const num = (list: (number | null)[] | undefined) => {
    const v = best >= 0 ? list?.[best] : null;
    return typeof v === "number" && Number.isFinite(v) ? v : null;
  };
  const temp = num(data.hourly.temperature_2m);
  if (best < 0 || gap > 60 || temp === null) return null;
  const feels = num(data.hourly.apparent_temperature);
  const code = num(data.hourly.weather_code);
  const wind = num(data.hourly.wind_speed_10m);
  const rain = num(data.hourly.precipitation);
  const parts = [`${Math.round(temp)}°F${feels !== null && Math.abs(feels - temp) >= 3 ? ` (feels ${Math.round(feels)}°)` : ""}`];
  if (code !== null && CODES[code]) parts.push(CODES[code]);
  if (wind !== null) parts.push(`wind ${Math.round(wind)} mph`);
  if (rain !== null && rain > 0) parts.push(`${rain.toFixed(2)} in rain`);
  return parts.join(" · ");
}

export async function fetchWeather(lat: number, lng: number, date: string, time: string, signal?: AbortSignal) {
  const query = new URLSearchParams({
    latitude: lat.toFixed(3), longitude: lng.toFixed(3),
    hourly: "temperature_2m,apparent_temperature,precipitation,wind_speed_10m,weather_code",
    temperature_unit: "fahrenheit", wind_speed_unit: "mph", precipitation_unit: "inch",
    timezone: "auto", start_date: date, end_date: date,
  });
  const response = await fetch("https://api.open-meteo.com/v1/forecast?" + query, { signal });
  if (!response.ok) throw new Error("Weather unavailable");
  return describeWeather((await response.json()) as HourlyWeather, date, time);
}

export type Option = { value: number; label: string };

export const RPE_OPTIONS: Option[] = [
  "Very easy", "Easy", "Easy", "Moderate", "Moderate", "Fairly hard", "Hard", "Very hard", "Near max", "Max",
].map((label, i) => ({ value: i + 1, label: `${i + 1} · ${label}` }));

export function minutesLabel(minutes: number) {
  const m = Math.round(minutes);
  if (m < 60) return `${m} min`;
  return m % 60 ? `${Math.floor(m / 60)} hr ${m % 60} min` : `${m / 60} hr`;
}

// Five-minute steps up to three hours.
export const TIME_OPTIONS: Option[] = Array.from({ length: 36 }, (_, i) => ({ value: (i + 1) * 5, label: minutesLabel((i + 1) * 5) }));

// Quarter-mile steps to 10 mi, then whole miles to 26, with exact 5K and 10K entries
// so race attempts are recorded at the precise distance the goals look for.
export const DISTANCE_OPTIONS: Option[] = (() => {
  const list: Option[] = [];
  for (let q = 1; q <= 40; q++) list.push({ value: q / 4, label: `${q / 4} mi` });
  for (let m = 11; m <= 26; m++) list.push({ value: m, label: `${m} mi` });
  list.push({ value: MILES_5K, label: `5K · ${MILES_5K.toFixed(2)} mi` }, { value: MILES_10K, label: `10K · ${MILES_10K.toFixed(2)} mi` });
  return list.sort((a, b) => a.value - b.value);
})();

// Keeps a stored value that is not on the list (for example a Garmin time or distance)
// selectable, so opening and saving an entry never changes it.
export function withCurrent(options: Option[], current: number, format: (v: number) => string): Option[] {
  if (!(current > 0) || options.some((o) => Math.abs(o.value - current) < 0.0005)) return options;
  return [...options, { value: current, label: format(current) }].sort((a, b) => a.value - b.value);
}
export function sameValue(a: number, b: number) {
  return Math.abs(a - b) < 0.0005;
}
