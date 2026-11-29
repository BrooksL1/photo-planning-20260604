"use client";

import {
  Fragment,
  useEffect,
  useMemo,
  useRef,
  useState,
  type ChangeEvent,
  type FormEvent,
} from "react";
import {
  ATTEMPTS,
  REATTEMPT_DATES,
  BIRTHDAY,
  DEFAULT_SETTINGS,
  MILES_5K,
  PHASES,
  START,
  addDays,
  dayDiff,
  displayDate,
  goalResults,
  localDate,
  secondsLabel,
  sessionFor,
  validateLogs,
  validateTrips,
  type Session,
  type Settings,
  type Trip,
  type Workout,
} from "./plan";
import styles from "./training.module.css";
import { sunday } from "./calendar";
import { validWeights, type WeightMeasurement } from "./weight";
import { weeklySummary } from "./weeklySummary";
import { useMorningWeather } from "./useMorningWeather";
import { mergeGarmin, validActivities } from "./garmin";
import { importAdvanced, mergePublicHistory } from "./historyRefresh";
import { savedLocation } from "../../photo-planning/app/lib/location";
import { DISTANCE_OPTIONS, RPE_OPTIONS, TIME_OPTIONS, fetchWeather, sameValue, suggestedStart, withCurrent } from "./logWeather";

function compactTitle(s: Session) {
  if (s.attempt) return s.attempt;
  if (s.trip) return "Away";
  if (REATTEMPT_DATES.some(d=>d===s.date)) return "Retry";
  if (/tempo/i.test(s.title)) return "Tempo";
  if (/interval/i.test(s.title)) return "Ints";
  if (/threshold/i.test(s.title)) return "Thresh";
  if (s.kind === "strength" || s.kind === "murph") return "Murph";
  if (s.kind === "rest") return "Rest";
  if (s.kind === "recovery") return "Recov";
  if (/long/i.test(s.title)) return "Long";
  return (s.murphMinutes ?? 0)>0 ? "Easy+" : "Easy";
}
function sMiles(s: Session) { return s.miles ? ` · ${s.miles} planned miles` : ""; }
// Garmin imports pre-fill notes with boilerplate; the "what I did" box treats it as empty.
const AUTO_NOTE = "Imported from Garmin. Review against:";
function isAutoNote(notes: string) { return notes.startsWith(AUTO_NOTE); }
function planSummary(s: Session, morning: string) {
  const parts: string[] = [];
  if (s.kind !== "rest" && !s.trip) parts.push(s.startTime ?? morning);
  if (s.minutes) parts.push(`about ${s.minutes} min`);
  if (s.miles) parts.push(`${s.miles} mi`);
  return parts.join(" · ");
}
// Fields owned by Garmin imports; newly imported values are taken in unless edited by hand.
const GARMIN_KEYS = ["garmin", "garminIds", "minutes", "miles", "avgHr", "maxHr", "runMinutes", "strengthMinutes", "rpe"] as const;

const STORAGE_KEY = "brooksl.training.v1";
const CALENDAR_START = "2026-11-01";
const CALENDAR_END = "2027-05-15";
type Data = {
  version: 1;
  logs: Workout[];
  trips: Trip[];
  settings: Settings;
  calendarReviewed?: string;
};
const emptyData: Data = {
  version: 1,
  logs: [],
  trips: [],
  settings: DEFAULT_SETTINGS,
};
function validSettings(s: unknown): s is Settings {
  if (!s || typeof s !== "object") return false;
  const v = s as Settings;
  return (
    /^([01]\d|2[0-3]):[0-5]\d$/.test(v.morning) &&
    ["partitioned", "unpartitioned"].includes(v.partition) &&
    typeof v.vestReady === "boolean" &&
    typeof v.includeTentative === "boolean"
  );
}
function isData(value: unknown): value is Data {
  if (!value || typeof value !== "object") return false;
  const d = value as Data;
  return (
    d.version === 1 &&
    validateLogs(d.logs) &&
    validateTrips(d.trips) &&
    validSettings(d.settings)
  );
}
function download(data: unknown, name: string, type = "application/json") {
  const url = URL.createObjectURL(
    new Blob(
      [typeof data === "string" ? data : JSON.stringify(data, null, 2)],
      { type },
    ),
  );
  const a = document.createElement("a");
  a.href = url;
  a.download = name;
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}
function blankLog(s: Session): Workout {
  return {
    id: "",
    date: s.date,
    title: s.title,
    kind: s.kind === "rest" ? "recovery" : s.kind,
    status: "completed",
    minutes: 0,
    miles: 0,
    pullups: 0,
    pushups: 0,
    squats: 0,
    vest: 0,
    strictMax: 0,
    weight: 0,
    rpe: 0,
    scaled: false,
    notes: "",
    partition: DEFAULT_SETTINGS.partition,
  };
}

export default function TrainingDashboard() {
  const [data, setData] = useState<Data>(emptyData);
  const [ready, setReady] = useState(false);
  const [cloud, setCloud] = useState(false);
  const [weights, setWeights] = useState<WeightMeasurement[]>([]);
  const weightsByDate = useMemo(() => {
    const days = new Map<string, WeightMeasurement[]>();
    for (const measurement of [...weights].sort((a, b) => a.measuredAt.localeCompare(b.measuredAt))) {
      const entries = days.get(measurement.date) ?? [];
      entries.push(measurement);
      days.set(measurement.date, entries);
    }
    return days;
  }, [weights]);
  const [syncMessage, setSyncMessage] = useState("Public workout history. Open your personal editing link to publish logs and corrections.");
  const [syncBusy, setSyncBusy] = useState(false);
  const [requestBusy, setRequestBusy] = useState(false);
  const [refreshStatus, setRefreshStatus] = useState("");
  const [pendingRefresh, setPendingRefresh] = useState<{syncedAt: string | null; weightSyncedAt: string | null; started: number} | null>(null);
  const dataRef = useRef(data);
  dataRef.current = data;
  const cloudRef = useRef(false);
  const etagRef = useRef<string | null>(null);
  const saveQueue = useRef(Promise.resolve());
  const refreshing = useRef(false);
  const [notice, setNotice] = useState("");
  const [today, setToday] = useState(START);

  const [tab, setTab] = useState<"week" | "roadmap" | "journal" | "settings">(
    "week",
  );
  const [numbersOpen, setNumbersOpen] = useState(false);
  const [calendarFocus, setCalendarFocus] = useState(CALENDAR_START);
  const calendarRef = useRef<HTMLDivElement>(null);
  const {weather, message:weatherMessage} = useMorningWeather(data.settings.morning);
  const [selected, setSelected] = useState<Session | null>(null);
  const [editing, setEditing] = useState<Workout | null>(null);
  const [timeText, setTimeText] = useState("");
  const [tripDraft, setTripDraft] = useState({
    title: "",
    start: "",
    end: "",
    kind: "travel" as Trip["kind"],
    tentative: false,
  });
  const fileRef = useRef<HTMLInputElement>(null);
  const restoreRef = useRef<HTMLInputElement>(null);
  const dialogRef = useRef<HTMLDialogElement>(null);
  // The entry as last loaded or synced from storage; used to spot unsaved edits
  // and to take in new Garmin data without overwriting what was typed.
  const baselineRef = useRef<Workout | null>(null);
  const knownIdsRef = useRef<Set<string>>(new Set());
  const [weatherNote, setWeatherNote] = useState("");
  const weatherManualRef = useRef(false);
  const skipWeatherKeyRef = useRef("");
  useEffect(() => {
    const now = localDate();
    setToday(now);
    setCalendarFocus(now);
    try {
      const raw = localStorage.getItem(STORAGE_KEY);
      if (raw) {
        const parsed = JSON.parse(raw);
        if (isData(parsed)) setData(parsed);
        else
          setNotice(
            "Saved data could not be read. Import a backup before saving new entries.",
          );
      }
    } catch {
      setNotice(
        "Browser storage is unavailable or unreadable. Export a backup after logging.",
      );
    }
    setReady(true);
  }, []);
  function saveCloud(next: Data) {
    if (!cloudRef.current) return;
    saveQueue.current = saveQueue.current.then(async () => {
      if (!cloudRef.current) return;
      const response = await fetch("/api/training/journal", {method:"PUT", headers:{"Content-Type":"application/json"},body:JSON.stringify({value:next,etag:etagRef.current})});
      if (!response.ok) throw new Error("Cloud save could not complete. Your local copy is kept; refresh private data before trying again.");
      etagRef.current=(await response.json()).etag;
      setSyncMessage("Workout records saved. Stats are public; notes and travel remain private.");
    }).catch((error: unknown)=>{cloudRef.current=false;setCloud(false);setSyncMessage(error instanceof Error?error.message:"Cloud save unavailable; local copy kept.");});
  }
  async function refreshCloud() {
    if (refreshing.current) return;
    refreshing.current=true;
    setSyncBusy(true);
    try {
      await saveQueue.current;
      const auth=await fetch("/api/training/session",{cache:"no-store"});
      if(!auth.ok) throw new Error("Could not check editing access.");
      if(!(await auth.json()).authenticated) {
        const r=await fetch("/api/training/history",{cache:"no-store"});
        if(!r.ok) throw new Error("Public history is temporarily unavailable. Local entries are kept.");
        const history=await r.json();
        if(!validateLogs(history.logs) || !validWeights(history.weights??[])) throw new Error("Public history could not be read.");
        setWeights(history.weights??[]);
        const local=dataRef.current;
        const logs=mergePublicHistory(local.logs,history.logs);
        const next={...local,logs};dataRef.current=next;setData(next);
        setSyncMessage(`Public history${history.syncedAt ? ` · Garmin imported ${new Date(history.syncedAt).toLocaleString()}` : ""}. Open your personal editing link to publish changes. Local logs stay on this device until unlocked.`);return;
      }
      const [journal,garmin]=await Promise.all([fetch("/api/training/journal",{cache:"no-store"}),fetch("/api/training/garmin",{cache:"no-store"})]);
      if(!journal.ok || !garmin.ok) throw new Error("Private imports are temporarily unavailable. Your local journal is unchanged.");
      const remote=await journal.json(), imported=await garmin.json();
      if(remote.value && !isData(remote.value)) throw new Error("The private journal needs review. Local entries were kept.");
      if(!validActivities(imported.activities) || !validWeights(imported.weights??[])) throw new Error("Garmin import data could not be read.");
      setWeights(imported.weights??[]);
      const local=dataRef.current;
      const merged = new Map<string,Workout>();
      for(const l of [...local.logs,...(remote.value?.logs??[])]) {
        const previous=merged.get(l.id);
        if(!previous || (l.updatedAt??"") >= (previous.updatedAt??"")) merged.set(l.id,l);
      }
      const base: Data=remote.value ? {...remote.value,logs:[...merged.values()]} : local;
      const next={...base,logs:mergeGarmin(base.logs,imported.activities,base.trips,base.settings)};
      etagRef.current=remote.etag;cloudRef.current=true;setCloud(true);
      dataRef.current=next;setData(next);
      try {localStorage.setItem(STORAGE_KEY,JSON.stringify(next));}catch { /* Cloud remains available. */ }
      saveCloud(next);
      setSyncMessage(imported.syncedAt ? `Garmin last imported ${new Date(imported.syncedAt).toLocaleString()}. Imported sessions need completion review.` : "Editing unlocked. Waiting for the first Garmin import.");
    } catch(error) {setSyncMessage(error instanceof Error?error.message:"Sync unavailable.");}
    finally {refreshing.current=false;setSyncBusy(false);}
  }
  async function requestFreshGarmin() {
    if (requestBusy || pendingRefresh) return;
    setRequestBusy(true);
    setRefreshStatus("Requesting a fresh Garmin import…");
    try {
      const response = await fetch("/api/training/refresh", {method:"POST"});
      const result = await response.json();
      if (!response.ok) throw new Error(result.error || "Could not request a refresh.");
      setPendingRefresh({syncedAt:result.syncedAt,weightSyncedAt:result.weightSyncedAt,started:Date.now()});
      setRefreshStatus("Garmin refresh requested. Waiting for activities and weight; this can take several minutes. T3 and the Garmin connection must be online.");
    } catch (error) {setRefreshStatus(error instanceof Error ? error.message : "Could not request a refresh.");}
    finally {setRequestBusy(false);}
  }
  useEffect(() => {
    if (!pendingRefresh) return;
    const controller = new AbortController();
    let active = false, activitiesUpdated = false, weightUpdated = false;
    let activitiesLoaded = false, weightLoaded = false;
    const timer = window.setInterval(() => {
      if (active) return;
      active = true;
      void (async () => {
        try {
          const response = await fetch("/api/training/history", {cache:"no-store",signal:controller.signal});
          if (!response.ok) throw new Error("History unavailable");
          const result = await response.json();
          activitiesUpdated = importAdvanced(result.syncedAt,pendingRefresh.syncedAt);
          weightUpdated = importAdvanced(result.weightSyncedAt,pendingRefresh.weightSyncedAt);
          if (activitiesUpdated && !activitiesLoaded || weightUpdated && !weightLoaded) {
            await refreshCloud();
            activitiesLoaded = activitiesUpdated;
            weightLoaded = weightUpdated;
          }
          if (controller.signal.aborted) return;
          if (activitiesUpdated && weightUpdated) {
            setRefreshStatus("Activities and weight refreshed from Garmin. No new records is also a successful refresh.");
            setPendingRefresh(null);
          } else if (Date.now() - pendingRefresh.started > 10 * 60 * 1000) {
            setRefreshStatus(activitiesUpdated ? "Activities refreshed; weight has not refreshed yet. Existing weigh-ins are kept. You can request another refresh." : weightUpdated ? "Weight refreshed; activities have not refreshed yet. You can request another refresh." : "The refresh has not completed yet. Check T3 and the Garmin connection, or try again. Existing history is kept.");
            setPendingRefresh(null);
          }
        } catch {
          if (!controller.signal.aborted && Date.now() - pendingRefresh.started > 10 * 60 * 1000) {
            setRefreshStatus("Could not confirm the Garmin refresh. Existing history is kept; you can try again.");
            setPendingRefresh(null);
          }
        } finally {active = false;}
      })();
    }, 10000);
    return () => {controller.abort();window.clearInterval(timer);};
    // Poll only while an explicit request is pending.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [pendingRefresh]);
  useEffect(()=>{
    if(!ready) return;
    void (async()=>{
      const hash=new URLSearchParams(window.location.hash.slice(1));
      const key=hash.get("access");
      if(key) {
        history.replaceState(null,"",window.location.pathname+window.location.search);
        const r=await fetch("/api/training/session",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({key})});
        if(!r.ok) {setSyncMessage("That personal access link could not unlock this device.");return;}
      }
      await refreshCloud();
    })().catch(()=>setSyncMessage("Private sync unavailable; local logging still works."));
    // Run after local restore, once per page load.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  },[ready]);
  function persist(next: Data) {
    dataRef.current=next;
    saveCloud(next);
    try {
      localStorage.setItem(STORAGE_KEY, JSON.stringify(next));
      setData(next);
      setNotice("Saved on this device.");
    } catch {
      setNotice(
        "Could not save: browser storage is unavailable or full. Export your current data before leaving.",
      );
      setData(next);
    }
  }
  useEffect(() => {
    if (selected) {
      dialogRef.current?.showModal();
    } else dialogRef.current?.close();
  }, [selected]);
  // Fill in the weather for the start time (and again if the time or date changes).
  useEffect(() => {
    if (!selected || !editing?.startTime) return;
    const key = `${editing.date}|${editing.startTime}`;
    if (key === skipWeatherKeyRef.current) return;
    if (weatherManualRef.current && editing.weather) return;
    const place = savedLocation();
    if (!place) { setWeatherNote("Turn on location to auto-fill"); return; }
    const controller = new AbortController();
    setWeatherNote("Loading weather…");
    fetchWeather(place.lat, place.lng, editing.date, editing.startTime, controller.signal).then((text) => {
      if (controller.signal.aborted) return;
      if (!text) { setWeatherNote("Weather unavailable. Type it in"); return; }
      setWeatherNote("");
      setEditing((cur) => cur && `${cur.date}|${cur.startTime}` === key ? { ...cur, weather: text } : cur);
    }).catch(() => { if (!controller.signal.aborted) setWeatherNote("Weather unavailable. Type it in"); });
    return () => controller.abort();
    // Runs when the start time or date changes, not on every keystroke.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [selected, editing?.date, editing?.startTime]);
  // When a Garmin refresh lands while the popup is open, take the new Garmin data
  // into the entry without overwriting anything typed or changed by hand.
  useEffect(() => {
    if (!editing || !selected) return;
    const live = editing.id
      ? data.logs.find((l) => l.id === editing.id)
      : data.logs.find((l) => l.date === editing.date && !!l.garmin?.length && !l.updatedAt && !knownIdsRef.current.has(l.id));
    if (!live) return;
    if (!editing.id) {
      // New entry: the import created a matching log for the day. Adopt it, keeping the typed notes.
      knownIdsRef.current.add(live.id);
      baselineRef.current = { ...live, notes: "" };
      setEditing({ ...live, notes: editing.notes });
      setTimeText(live.minutes ? secondsLabel(live.minutes) : "");
      return;
    }
    const base = baselineRef.current;
    if (!base || base.id !== live.id) return;
    const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b);
    const patch: Record<string, unknown> = {};
    const nextBase: Record<string, unknown> = { ...base };
    for (const key of GARMIN_KEYS) {
      if (same(live[key], base[key])) continue;
      nextBase[key] = live[key];
      if (same(editing[key], base[key])) patch[key] = live[key];
    }
    if (!Object.keys(nextBase).length || same(nextBase, base)) return;
    baselineRef.current = nextBase as Workout;
    if (Object.keys(patch).length) {
      setEditing({ ...editing, ...patch } as Workout);
      if ("minutes" in patch) setTimeText(live.minutes ? secondsLabel(live.minutes) : "");
    }
    // Runs when imported data changes, not on every keystroke.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [data.logs]);
  function openLog(s: Session, existing?: Workout) {
    const entry = existing ?? {
      ...blankLog(s),
      partition: data.settings.partition,
      // New entries start an hour ago (today) or at the planned time (other days).
      startTime: s.date === localDate() ? suggestedStart() : (s.startTime ?? data.settings.morning),
    };
    setTimeText(existing?.minutes ? secondsLabel(existing.minutes) : "");
    setEditing(entry);
    baselineRef.current = entry;
    knownIdsRef.current = new Set(data.logs.map((l) => l.id));
    // Saved entries keep their weather until the date or start time changes.
    weatherManualRef.current = !!existing?.weather;
    skipWeatherKeyRef.current = existing ? `${existing.date}|${existing.startTime ?? ""}` : "";
    setWeatherNote("");
    setNumbersOpen(false);
    setSelected(s);
  }
  const isDirty = !!editing && JSON.stringify(editing) !== JSON.stringify(baselineRef.current);
  function switchEntry(s: Session, existing?: Workout) {
    if (isDirty && !window.confirm("Discard what you've typed for this entry?")) return;
    openLog(s, existing);
  }
  function saveLog(e: FormEvent) {
    e.preventDefault();
    if (!editing) return;
    const log = {
      ...editing,
      title: editing.title.trim() || selected?.title || "Workout",
      date: editing.date || selected?.date || localDate(),
      notes: isAutoNote(editing.notes) ? "" : editing.notes,
      startTime: editing.startTime || undefined,
      weather: editing.weather?.trim() || undefined,
      id: editing.id || crypto.randomUUID(),
      updatedAt: new Date().toISOString(),
    };
    persist({
      ...data,
      logs: [...data.logs.filter((l) => l.id !== log.id), log],
    });
    setSelected(null);
  }
  async function importFile(e: ChangeEvent<HTMLInputElement>, restore = false) {
    const file = e.target.files?.[0];
    if (!file) return;
    try {
      if (file.size > 5_000_000) throw new Error("File is too large.");
      const input = JSON.parse(await file.text());
      if (restore) {
        if (!isData(input))
          throw new Error("This is not a valid training backup.");
        // Merge by ID so an older backup cannot silently erase current records.
        const logs = [
          ...new Map(
            [...input.logs, ...data.logs].map((l) => [l.id, l]),
          ).values(),
        ];
        const trips = [
          ...new Map(
            [...input.trips, ...data.trips].map((t) => [t.id, t]),
          ).values(),
        ];
        persist({
          ...data,
          logs,
          trips,
          calendarReviewed: data.calendarReviewed ?? input.calendarReviewed,
        });
        setNotice("Backup merged. Current entries were kept when IDs matched.");
      } else {
        if (!validateTrips(input.trips))
          throw new Error(
            "Expected a calendar file with valid trips and inclusive YYYY-MM-DD dates.",
          );
        persist({
          ...data,
          trips: [
            ...new Map(
              [...data.trips, ...(input.trips as Trip[])].map((t) => [t.id, t]),
            ).values(),
          ],
          calendarReviewed:
            typeof input.reviewedAt === "string"
              ? input.reviewedAt
              : localDate(),
        });
        setNotice(
          "Calendar travel imported. The plan now adjusts those mornings.",
        );
      }
    } catch (err) {
      setNotice(
        err instanceof Error
          ? err.message
          : "Import failed. Your current data was kept.",
      );
    }
    e.target.value = "";
  }
  const focusDate =
    today < START ? START : today >= BIRTHDAY ? "2027-05-10" : today;
  const session = sessionFor(focusDate, data.trips, data.settings);
  const calendarWeeks = Array.from({length:Math.ceil((dayDiff(CALENDAR_END,CALENDAR_START)+1)/7)},(_,w)=>
    Array.from({length:7},(_,d)=>sessionFor(addDays(CALENDAR_START,w*7+d),data.trips,data.settings)));
  function scrollToDate(date: string) {
    const visibleDate = date < CALENDAR_START ? CALENDAR_START : date > CALENDAR_END ? CALENDAR_END : date;
    const container = calendarRef.current;
    const row = container?.querySelector<HTMLElement>(`[data-week="${sunday(visibleDate)}"]`);
    const header = container?.querySelector<HTMLElement>("[data-calendar-header]");
    if(container && row) container.scrollTop = row.getBoundingClientRect().top - container.getBoundingClientRect().top + container.scrollTop - (header?.offsetHeight ?? 0) - 6;
  }
  useEffect(()=>{
    if(ready && tab==="week") scrollToDate(calendarFocus);
  },[ready,tab,calendarFocus,data.trips]);
  function openDetails(s: Session) { openLog(s, data.logs.find((l) => l.date === s.date)); }

  const results = goalResults(data.logs);
  const dayLogs = selected ? data.logs.filter((l) => l.date === selected.date) : [];
  const refreshBusy = requestBusy || !!pendingRefresh || syncBusy;

  function updateSetting<K extends keyof Settings>(key: K, value: Settings[K]) {
    if (key === "morning" && !/^([01]\d|2[0-3]):[0-5]\d$/.test(String(value))) {
      setNotice("Choose a valid morning start time.");
      return;
    }
    persist({ ...data, settings: { ...data.settings, [key]: value } });
  }
  function exportCalendar() {
    const lines = [
      "BEGIN:VCALENDAR",
      "VERSION:2.0",
      "PRODID:-//brooksL//Road to 45//EN",
      "CALSCALE:GREGORIAN",
    ];
    for (let date = START; date < BIRTHDAY; date = addDays(date, 1)) {
      const s = sessionFor(date, data.trips, data.settings);
      if (s.kind === "rest") continue;
      // Floating local times keep the requested morning time at the destination.
      const start = `${date.replaceAll("-", "")}T${(s.startTime??data.settings.morning).replace(":", "")}00`;
      const duration = Math.max(15, s.minutes);
      const stamp = new Date()
        .toISOString()
        .replace(/[-:]/g, "")
        .replace(/\.\d+Z$/, "Z");
      const escape = (v: string) =>
        v
          .replace(/\\/g, "\\\\")
          .replace(/\n/g, "\\n")
          .replace(/,/g, "\\,")
          .replace(/;/g, "\\;");
      lines.push(
        "BEGIN:VEVENT",
        `UID:road45-${date}@brooksl.com`,
        `DTSTAMP:${stamp}`,
        `DTSTART:${start}`,
        `DURATION:PT${duration}M`,
        `SUMMARY:${escape(s.title)}`,
        `DESCRIPTION:${escape(s.detail)}`,
        "END:VEVENT",
      );
    }
    lines.push("END:VCALENDAR");
    // RFC 5545 folds long content lines at no more than 75 octets.
    const folded =
      lines
        .map((line) => {
          let out = "",
            size = 0;
          for (const c of line) {
            const n = new TextEncoder().encode(c).length;
            if (size + n > 74) {
              out += "\r\n ";
              size = 1;
            }
            out += c;
            size += n;
          }
          return out;
        })
        .join("\r\n") + "\r\n";
    download(folded, "road-to-45.ics", "text/calendar;charset=utf-8");
  }
  const goals = [
    {
      label: "THE FAST ONE",
      name: "5K",
      target: "7:00",
      unit: "per mile",
      sub: "≈ 21:45 finish · 7:00/mile",
      baseline: "Starting point: 25:00",
      log: results.five,
      met:
        !!results.five &&
        results.five.minutes * 60 <= Math.round(MILES_5K * 7 * 60),
    },
    {
      label: "THE STEADY ONE",
      name: "10K",
      target: "45:00",
      unit: "total time",
      sub: "7:15/mile",
      baseline: "Starting point: not measured",
      log: results.ten,
      met: !!results.ten && results.ten.minutes <= 45,
    },
    {
      label: "THE ALL-IN ONE",
      name: "Murph",
      target: "57:00",
      unit: "unpartitioned · 20 lb",
      sub: "1 mi · 100 / 200 / 300 · 1 mi",
      baseline: "Updated baseline: 7 strict / 12 kipping pull-ups",
      log: results.murph,
      met: !!results.murph && results.murph.minutes <= 57,
    },
  ];
  return (
    <div className={styles.app}>
      <header className={styles.header}>
        <a href="/" className={styles.brand}>
          Brooks<span>L</span>
          <span className={styles.brandDivider}>/</span>
          <span className={styles.brandSection}>training</span>
        </a>
        <a className={styles.headerLink} href="/PhotoPlanning">
          Photo Planning ↗
        </a>
      </header>
      <main className={styles.main}>
        <div className={styles.logHeader}>
          <h1>Training log</h1>
          <button className={styles.primaryButton} disabled={!ready} onClick={()=>openLog(session)}>Log today ＋</button>
        </div>
        <div className={styles.toolbar}>
          <nav aria-label="Training views" className={styles.tabs}>
            {(
              [
                ["week", "Calendar"],
                ["roadmap", "Plan"],
                ["journal", "History"],
                ["settings", "Settings"],
              ] as const
            ).map(([key, label]) => (
              <button
                key={key}
                aria-pressed={tab === key}
                className={tab === key ? styles.activeTab : ""}
                onClick={() => setTab(key)}
              >
                {label}
              </button>
            ))}
          </nav>
        </div>
        {notice && <p className={styles.notice} role="status" aria-live="polite">{notice}</p>}
        {tab === "settings" && !data.calendarReviewed && ready && (
          <div className={styles.importNotice}>
            <div>
              <strong>Bring your calendar into the plan.</strong>
              <p>
                Import the private travel file prepared from your calendars, or
                add trips in Travel & settings. Until then, this is the base
                plan.
              </p>
            </div>
            <button onClick={() => fileRef.current?.click()}>
              Import travel ↗
            </button>
          </div>
        )}
        <input
          hidden
          type="file"
          accept="application/json,.json"
          ref={fileRef}
          aria-label="Import calendar travel file"
          onChange={(e) => void importFile(e)}
        />
        <input
          hidden
          type="file"
          accept="application/json,.json"
          ref={restoreRef}
          aria-label="Import workout backup"
          onChange={(e) => void importFile(e, true)}
        />
        {tab === "week" && (
          <>
            <section className={styles.weekSection}>
              <div className={styles.sectionHeading}>
                <div>
                  <h2>Calendar</h2>
                </div>
                <div className={styles.weekNav}>
                  <button onClick={()=>void requestFreshGarmin()} disabled={requestBusy || !!pendingRefresh || syncBusy} aria-busy={requestBusy || !!pendingRefresh}>{requestBusy || pendingRefresh ? "Refreshing Garmin…" : "Refresh weight and activities"}</button>
                  <button onClick={() => {setCalendarFocus(today);scrollToDate(today);}}>Today</button>
                </div>
              </div>
              {refreshStatus && <p className={styles.refreshStatus} role="status">{refreshStatus}</p>}
              <div className={styles.calendarScroll} ref={calendarRef} tabIndex={0} aria-label="Scrollable training calendar">
                <div className={styles.calendarGrid} aria-label="Weekly workout calendar">
                  <div className={styles.calendarHeader} data-calendar-header>
                    {["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Week totals"].map(day => <div className={styles.weekday} key={day}>{day}</div>)}
                  </div>
                  {calendarWeeks.map(week => {
                    const summary = weeklySummary(week,data.logs,weights,today);
                    const format = (value: number) => Number(value.toFixed(1)).toString();
                    return <Fragment key={week[0].date}>
                      {week.map((s,index) => {
                        const logs=data.logs.filter(l=>l.date===s.date);
                        const matched=logs.some(l=>l.garminIds?.length);
                        const forecast=weather.find(f=>f.date===s.date);
                        const weighIns=weightsByDate.get(s.date) ?? [];
                        return <button key={s.date} type="button" data-week={index===0?s.date:undefined} onClick={()=>openDetails(s)}
                          className={`${styles.calendarCell} ${s.date<today?styles.calendarPast:""} ${s.date===today?styles.calendarToday:""}`}
                          aria-label={`${displayDate(s.date,{weekday:"long",month:"long",day:"numeric"})}: ${s.title}${matched?", Garmin workout matched":""}${weighIns.length?`, recorded Garmin weight: ${weighIns.map(w=>`${w.pounds.toFixed(1)} pounds`).join(", ")}`:""}`}>
                          <span className={styles.cellDate}><span className={styles.desktopOnly}>{displayDate(s.date,{month:"short",day:"numeric"})}</span><span className={styles.mobileOnly}>{displayDate(s.date,{day:"numeric"})}<small className={styles.mobileMonth}>{displayDate(s.date,{month:"short"})}</small></span>{s.date===today && <small className={styles.desktopOnly}>Today</small>}</span>
                          <span className={`${styles.cellType} ${s.attempt?styles.cellAttempt:""}`}>{s.attempt?"Attempt":s.trip?"Travel":s.kind}</span>
                          <strong className={styles.desktopOnly}>{s.title}</strong><strong className={styles.mobileOnly}>{compactTitle(s)}</strong>
                          {s.minutes>0 && <span><span className={styles.desktopOnly}>{s.miles>0?`${Number(s.miles.toFixed(1))} mi · `:""}~{s.minutes} min</span><span className={styles.mobileOnly}>{s.miles>0?`${Number(s.miles.toFixed(1))}mi`:`${s.minutes}m`}</span></span>}
                          {weighIns.length>0 && <span className={styles.cellWeight} title="Recorded Garmin weigh-ins; tap for measurement times">
                            <span className={styles.desktopOnly}>Recorded weight</span>
                            {weighIns.map(w=><span key={w.id} title={`${w.pounds.toFixed(1)} lb`}>{w.pounds.toFixed(1)}<span className={styles.desktopOnly}> lb</span></span>)}
                          </span>}
                          {forecast && <span className={styles.cellWeather} title="Hourly forecast nearest your workout start">
                            <span className={styles.desktopOnly}>{forecast.time} · {forecast.tempF===null?"Temp unavailable":`${Math.round(forecast.tempF)}°F`}<br/>☂ {forecast.rain===null?"Rain chance unavailable":`${Math.round(forecast.rain)}% rain chance`}</span>
                            <span className={styles.mobileOnly}>{forecast.tempF===null?"—":`${Math.round(forecast.tempF)}°`}<br/>☂{forecast.rain===null?"—":`${Math.round(forecast.rain)}%`}</span>
                          </span>}
                          {matched && <span className={styles.garminMatch} title="Garmin workout matched" aria-label="Garmin workout matched"><svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" aria-hidden="true"><rect x="6" y="6" width="12" height="12" rx="3"/><path d="M9 6V2h6v4M9 18v4h6v-4m-6-10 2 2 4-4"/></svg><span className={styles.desktopOnly}>Garmin</span></span>}
                          {logs.length>0 && <span className={styles.cellLogged} aria-label={logs.some(l=>l.status!=="skipped")?"Logged":"Skipped"}><span className={styles.desktopOnly}>{logs.some(l=>l.status!=="skipped")?"✓ Logged":"Skipped"}</span><span className={styles.mobileOnly}>{logs.some(l=>l.status!=="skipped")?"✓":"–"}</span></span>}
                        </button>;
                      })}
                      <div className={`${styles.weekTotals} ${week[6].date<today?styles.calendarPast:""}`} data-week-summary={summary.start} aria-label={`Week of ${summary.start}. ${summary.status}. Target: ${format(summary.plannedMiles)} miles, ${format(summary.plannedMurphMinutes)} Murph minutes, ${summary.weightTarget??"no"} pounds.${summary.showResults?` Recorded: ${format(summary.loggedMiles)} miles, ${format(summary.loggedMurphMinutes)} Murph minutes, average weight ${summary.weightAverage?.toFixed(1)??"unavailable"} pounds from ${summary.weighIns} weigh-ins.`:""}`}>
                        <span className={styles.summaryStatus}>{summary.status}</span>
                        <span className={styles.summaryLegend}>{summary.showResults ? "Logged / target" : "Targets"}</span>
                        <div className={styles.summaryMetric}>
                          <span>Miles</span>
                          <strong>{summary.showResults && <>{format(summary.loggedMiles)}<span className={styles.summaryDivider}> / </span></>}{format(summary.plannedMiles)}</strong>
                        </div>
                        <div className={styles.summaryMetric} title="Murph minutes include the upper-body/calisthenics block and its rests. Garmin Cardio counts as Murph work. Explicit manual time splits take precedence.">
                          <span>Murph <span className={styles.summaryUnit}>min</span></span>
                          <strong>{summary.showResults && <>{format(summary.loggedMurphMinutes)}<span className={styles.summaryDivider}> / </span></>}{format(summary.plannedMurphMinutes)}</strong>
                        </div>
                        <div className={styles.summaryMetric} title={`Average of ${summary.weighIns} Garmin weigh-ins in this Sunday–Saturday week, through today. Missing days are excluded.`}>
                          <span>{summary.showResults ? "Avg lb" : "Weight lb"}</span>
                          <strong>{summary.showResults && <>{summary.weightAverage?.toFixed(1)??"—"}<span className={styles.summaryDivider}> / </span></>}{summary.weightTarget??"—"}</strong>
                        </div>
                        <div className={styles.summaryMetric} title={`Counted from ${displayDate(summary.end,{month:"long",day:"numeric"})}, the last day of this week, to your May 11 birthday.`}>
                          <span>To May 11</span>
                          <strong>{summary.daysLeft}<span className={styles.summaryUnit}> days</span><span className={styles.summaryDivider}> · </span>{format(summary.weeksLeft)}<span className={styles.summaryUnit}> wks</span></strong>
                        </div>
                        {summary.showResults && <small className={styles.summaryWeighIns}>{summary.weighIns} weigh-in{summary.weighIns===1?"":"s"}</small>}
                      </div>
                    </Fragment>;
                  })}
                </div>
              </div>
              <p className={styles.formHelp}>{weatherMessage} <a href="https://open-meteo.com/" target="_blank" rel="noreferrer">Weather: Open-Meteo</a></p>
              <p className={styles.formHelp}>Nov 1, 2026–May 15, 2027. Weekly cell: logged / target miles, Murph minutes, and average / target lb. Cardio counts as Murph time; log runs separately or enter a manual time split. Current week is so far; zero means nothing logged. Future weeks show targets. Tap a day for details and logging.</p>
            </section>
          </>
        )}
        {tab === "roadmap" && (
          <section className={styles.roadmap}>
        <section aria-label="Birthday challenge goals" className={styles.goals}>
          {goals.map((g, i) => (
            <article className={styles.goal} key={g.name}>
              <div className={styles.goalTop}>
                <span className={styles.eyebrow}>{g.label}</span>
                <span className={styles.goalNumber}>0{i + 1}</span>
              </div>
              <h2>{g.name}</h2>
              <div className={styles.target}>
                {g.target}
                <span>{g.unit}</span>
              </div>
              <p>{g.sub}</p>
              <div className={styles.goalBottom}>
                <span className={g.met ? styles.achieved : styles.goalStatus}>
                  {g.met
                    ? "✓ Goal logged"
                    : g.log
                      ? `Best logged: ${secondsLabel(g.log.minutes)}`
                      : "Goal ahead"}
                </span>
                <small>{g.baseline}</small>
              </div>
            </article>
          ))}
        </section>
            <div className={styles.sectionHeading}>
              <div>
                <p className={styles.eyebrow}>OCTOBER 27 → MAY 11</p>
                <h2>Build first. Then go for it.</h2>
              </div>
              <button className={styles.outlineButton} onClick={exportCalendar}>
                Export morning calendar ↗
              </button>
            </div>
            <p className={styles.sectionCopy}>
              Friday progression updated November 17 from your spreadsheet and
              reported 50/100/150 bodyweight session in about 22 minutes. Full
              weeks build toward 32 running miles: 10 Sunday, 4.5 Monday and
              Wednesday, 5.5 Tuesday and Thursday, and 2 Friday. Monday and
              Wednesday upper-body work starts at 5:30 before the easy run;
              Tuesday has intervals and Thursday controlled threshold. Friday
              progresses total reps, adjustable vest load and movement-block size;
              click a date for exact sets, remaining reps, rests and effort.
              Saturday is rest. Travel targets require suitable equipment, and
              recovery takes precedence after skiing. Full running weeks continue
              through April 3, followed by the two-week taper starting April 4.
              April 2 is the full 100/200/300 unpartitioned rehearsal in a 20 lb
              vest. April 9 is 50/100/150 with two miles, all in the 20 lb vest;
              April 16 has no Murph work. Attempts: Murph April 18, 5K April 25,
              10K May 2, and one open reattempt May 9.
            </p>
            <div className={styles.phases}>
              {PHASES.map((p, i) => (
                <article key={p.title} className={styles.phase}>
                  <span className={styles.phaseIndex}>0{i + 1}</span>
                  <div>
                    <p className={styles.eyebrow}>
                      {displayDate(p.start)} — {displayDate(p.end)}
                    </p>
                    <h3>{p.title}</h3>
                    <p>{p.focus}</p>
                    <div className={styles.checkpoint}>
                      <strong>Checkpoint</strong>
                      <p>{p.checkpoint}</p>
                    </div>
                    <button
                      onClick={() => {
                        setCalendarFocus(p.start);
                        setTab("week");
                      }}
                    >
                      Explore these weeks →
                    </button>
                  </div>
                </article>
              ))}
            </div>
            <h3 className={styles.attemptHeading}>
              Three goal attempts + one reattempt day
            </h3>
            <div className={styles.attempts}>
              {[...ATTEMPTS, ...REATTEMPT_DATES.map(date=>({date,goal:"Reattempt · one unmet goal"}))].sort((a,b)=>a.date.localeCompare(b.date)).map((a) => (
                <button
                  key={a.date}
                  onClick={() => {
                    setCalendarFocus(a.date);
                    setTab("week");
                  }}
                >
                  <span>
                    {displayDate(a.date, {
                      weekday: "short",
                      month: "short",
                      day: "numeric",
                    })}
                  </span>
                  <strong>{a.goal}</strong>
                  <small>{REATTEMPT_DATES.some(d=>d===a.date) ? "Easy running if all goals are met →" : "View the week →"}</small>
                </button>
              ))}
            </div>
            <div className={styles.coachNotes}>
              <h3>Keep the plan honest.</h3>
              <p>
                Easy runs use the talk test (RPE 3–4/10); quality work is
                controlled (6–7/10). Warm up before every strength session. Stop
                sets with 2 good reps left. Increase circuit reps only after two
                comfortable sessions, and cut them back if soreness lasts more
                than 48 hours. After travel or illness, resume at the last
                comfortable dose; never catch up missed work. Skiing is training
                load. Poor sleep, unusual fatigue, or joint pain means an easier
                morning.
              </p>
              <p>
                Before a full vested Murph, work up through repeated partial
                sessions with clean movement and normal recovery. Don’t jump
                from seven strict pull-ups to 100 vested reps. Review readiness
                with a qualified coach; an injury or exercise restriction needs
                an individualized adjustment. Weight targets reflect your
                requested tracking goals.
              </p>
              <p>
                Program design is a conservative synthesis, not a copied or
                validated six-month coaching program. References:{" "}
                <a
                  href="https://www.crossfit.com/benchmark/murph"
                  target="_blank"
                  rel="noreferrer"
                >
                  CrossFit Murph standard
                </a>
                ,{" "}
                <a
                  href="https://www.crossfit.com/murph-workout-training-plan"
                  target="_blank"
                  rel="noreferrer"
                >
                  CrossFit’s progression guidance
                </a>
                ,{" "}
                <a
                  href="https://www.mayoclinic.org/healthy-lifestyle/fitness/in-depth/exercise-intensity/art-20046887"
                  target="_blank"
                  rel="noreferrer"
                >
                  Mayo Clinic on effort and gradual progression
                </a>
                .
              </p>
            </div>
          </section>
        )}
        {tab === "journal" && (
          <section>
            <div className={styles.sectionHeading}>
              <div>
                <p className={styles.eyebrow}>THE WORK YOU ACTUALLY DID</p>
                <h2>Every morning counts.</h2>
              </div>
              <button
                className={styles.primaryButton}
                onClick={() => openLog(session)}
              >
                Log a workout ＋
              </button>
            </div>
            <div className={styles.journalStats}>
              <div>
                <strong>
                  {data.logs.filter((l) => l.status !== "skipped").length}
                </strong>
                <span>workouts recorded</span>
              </div>
              <div>
                <strong>
                  {data.logs
                    .reduce(
                      (n, l) => n + (l.status === "skipped" ? 0 : l.miles),
                      0,
                    )
                    .toFixed(1)}
                </strong>
                <span>total miles</span>
              </div>
              <div>
                <strong>
                  {Math.max(
                    7,
                    ...data.logs
                      .filter((l) => l.status !== "skipped")
                      .map((l) => l.strictMax),
                  )}
                </strong>
                <span>best strict set · baseline 7</span>
              </div>
            </div>
            {!data.logs.length ? (
              <div className={styles.empty}>
                <span>↗</span>
                <h3>Your first entry starts the story.</h3>
                <p>
                  Record the work, the effort, and how you felt. Modified
                  workouts count, too.
                </p>
                <button onClick={() => openLog(session)}>
                  Log your first workout →
                </button>
              </div>
            ) : (
              <div className={styles.entries}>
                {[...data.logs]
                  .sort((a, b) => b.date.localeCompare(a.date))
                  .map((l) => (
                    <article className={styles.entry} key={l.id}>
                      <div>
                        <p className={styles.eyebrow}>
                          {displayDate(l.date, {
                            month: "short",
                            day: "numeric",
                            year: "numeric",
                          })}{" "}
                          · {l.status}
                        </p>
                        <h3>{l.title}</h3>
                        {!!l.garmin?.length && <p>Data from Garmin · {[...new Set(l.garmin.map(a=>a.device))].join(", ")}</p>}
                        <p>
                          {l.minutes ? `${secondsLabel(l.minutes)} · ` : ""}
                          {l.miles ? `${l.miles.toFixed(2)} mi · ` : ""}
                          {l.rpe ? `RPE ${l.rpe}/10` : ""}
                          {l.vest ? ` · ${l.vest} lb vest` : ""}
                        </p>
                        {l.pullups + l.pushups + l.squats > 0 && (
                          <p>
                            {l.pullups} pull-ups · {l.pushups} push-ups ·{" "}
                            {l.squats} squats{l.scaled ? " · scaled" : ""}
                            {l.kind === "murph" ? ` · ${l.partition}` : ""}
                          </p>
                        )}
                        {l.notes && (
                          <p className={styles.entryNotes}>{l.notes}</p>
                        )}
                      </div>
                      <div className={styles.entryActions}>
                        <button
                          onClick={() =>
                            openLog(
                              sessionFor(l.date, data.trips, data.settings),
                              l,
                            )
                          }
                        >
                          Edit
                        </button>
                        <button
                          onClick={() => {
                            if (window.confirm("Delete this workout entry?"))
                              persist({
                                ...data,
                                logs: data.logs.filter((w) => w.id !== l.id),
                              });
                          }}
                        >
                          Delete
                        </button>
                      </div>
                    </article>
                  ))}
              </div>
            )}
            <div className={styles.backupBar}>
              <p>
                Published logs sync across devices. Unpublished logs stay in this browser.
                Export a backup to preserve your notes and local entries.
              </p>
              <button
                onClick={() => download(data, `road-to-45-${localDate()}.json`)}
              >
                Export backup ↓
              </button>
              <button onClick={() => restoreRef.current?.click()}>
                Import backup ↑
              </button>
            </div>
          </section>
        )}
        {tab === "settings" && (
          <section className={styles.settings}>
            <div className={styles.sectionHeading}>
              <div>
                <p className={styles.eyebrow}>MAKE ROOM FOR REAL LIFE</p>
                <h2>Travel, timing & standards.</h2>
              </div>
            </div>
            <div className={styles.settingsGrid}>
              <article className={styles.panel}>
                <h3>Your mornings</h3>
                <label>
                  Start time{" "}
                  <input
                    type="time"
                    value={data.settings.morning}
                    onChange={(e) => updateSetting("morning", e.target.value)}
                  />
                </label>
                <p>
                  Local time wherever you’re training. Most mornings take 45–60
                  minutes; Sunday needs longer. The calendar export uses local,
                  floating times.
                </p>
                <label>
                  Murph format{" "}
                  <select
                    value={data.settings.partition}
                    onChange={(e) =>
                      updateSetting(
                        "partition",
                        e.target.value as Settings["partition"],
                      )
                    }
                  >
                    <option value="partitioned">
                      Partitioned · 20 × 5/10/15
                    </option>
                    <option value="unpartitioned">Unpartitioned</option>
                  </select>
                </label>
                <label className={styles.checkbox}>
                  <input
                    type="checkbox"
                    checked={data.settings.vestReady}
                    onChange={(e) =>
                      updateSetting("vestReady", e.target.checked)
                    }
                  />
                  I have a vest and can complete 50 pull-ups, 100 push-ups, and
                  150 squats in small sets with normal recovery.
                </label>
                <p>
                  Your challenge: unpartitioned RX with a 20 lb vest.
                  Partitioned practice is optional; only an unpartitioned result
                  completes this goal. A scaled or unvested result stays in your
                  log but doesn’t mark the RX goal complete.
                </p>
                <button
                  className={styles.outlineButton}
                  onClick={exportCalendar}
                >
                  Download the plan as .ics ↓
                </button>
              </article>
              <article className={styles.panel}>
                <h3>Calendar-aware, privately</h3>
                <p>
                  {data.calendarReviewed
                    ? `Calendar snapshot reviewed ${data.calendarReviewed}. ${data.trips.length} travel blocks imported.`
                    : "Your calendar snapshot has not been imported on this device."}{" "}
                  This is a snapshot, not a live calendar sync. Confirm
                  tentative trips and add new travel as it is booked.
                </p>
                <p>
                  Travel means easy maintenance. Ski days replace leg work. Two
                  mornings after a trip ease you back in. Saturday stays off.
                  School holidays alone are not assumed to be trips.
                </p>
                <label className={styles.checkbox}>
                  <input
                    type="checkbox"
                    checked={data.settings.includeTentative}
                    onChange={(e) =>
                      updateSetting("includeTentative", e.target.checked)
                    }
                  />
                  Adjust for tentative trips, too
                </label>
                <button
                  className={styles.outlineButton}
                  onClick={() => fileRef.current?.click()}
                >
                  Import private calendar file ↑
                </button>
                <p>
                  File format:{" "}
                  <code>
                    {
                      '{"trips":[{"id":"trip-1","title":"Away","start":"2026-12-01","end":"2026-12-03","kind":"travel","tentative":false}]}'
                    }
                  </code>
                </p>
              </article>
            </div>
            <article className={styles.panel}>
              <h3>Add a trip</h3>
              <form
                className={styles.tripForm}
                onSubmit={(e) => {
                  e.preventDefault();
                  if (tripDraft.end < tripDraft.start) {
                    setNotice("Trip end must be on or after its start.");
                    return;
                  }
                  persist({
                    ...data,
                    trips: [
                      ...data.trips,
                      { ...tripDraft, id: crypto.randomUUID() },
                    ],
                  });
                  setTripDraft({
                    title: "",
                    start: "",
                    end: "",
                    kind: "travel",
                    tentative: false,
                  });
                }}
              >
                <label>
                  Label
                  <input
                    required
                    maxLength={200}
                    placeholder="A few days away"
                    value={tripDraft.title}
                    onChange={(e) =>
                      setTripDraft({ ...tripDraft, title: e.target.value })
                    }
                  />
                </label>
                <label>
                  First day
                  <input
                    required
                    type="date"
                    value={tripDraft.start}
                    onChange={(e) =>
                      setTripDraft({ ...tripDraft, start: e.target.value })
                    }
                  />
                </label>
                <label>
                  Last day (inclusive)
                  <input
                    required
                    type="date"
                    min={tripDraft.start}
                    value={tripDraft.end}
                    onChange={(e) =>
                      setTripDraft({ ...tripDraft, end: e.target.value })
                    }
                  />
                </label>
                <label>
                  Type
                  <select
                    value={tripDraft.kind}
                    onChange={(e) =>
                      setTripDraft({
                        ...tripDraft,
                        kind: e.target.value as Trip["kind"],
                      })
                    }
                  >
                    <option value="travel">Travel</option>
                    <option value="ski">Skiing</option>
                  </select>
                </label>
                <label className={styles.checkbox}>
                  <input
                    type="checkbox"
                    checked={tripDraft.tentative}
                    onChange={(e) =>
                      setTripDraft({
                        ...tripDraft,
                        tentative: e.target.checked,
                      })
                    }
                  />
                  Tentative
                </label>
                <button className={styles.primaryButton}>Add trip ＋</button>
              </form>
              <div className={styles.tripList}>
                {[...data.trips]
                  .sort((a, b) => a.start.localeCompare(b.start))
                  .map((t) => (
                    <div key={t.id}>
                      <span>
                        <strong>{t.title}</strong>
                        <small>
                          {displayDate(t.start)} — {displayDate(t.end)} ·{" "}
                          {t.kind}
                          {t.tentative ? " · tentative" : ""}
                        </small>
                      </span>
                      <button
                        aria-label={`Remove ${t.title}`}
                        onClick={() =>
                          persist({
                            ...data,
                            trips: data.trips.filter((v) => v.id !== t.id),
                          })
                        }
                      >
                        Remove
                      </button>
                    </div>
                  ))}
              </div>
            </article>
            <div className={styles.backupBar}>
              <p>
                Workout statistics are public when published. Notes and travel dates
                stay private; backups include them.
              </p>
              <button
                onClick={() => download(data, `road-to-45-${localDate()}.json`)}
              >
                Export backup ↓
              </button>
              <button onClick={() => restoreRef.current?.click()}>
                Merge backup ↑
              </button>
            </div>
          </section>
        )}
        <details className={styles.syncDetails}>
          <summary>Sync &amp; editing · {cloud ? "Editing unlocked" : "Public view"}</summary>
          <section className={styles.syncBar} aria-label="Garmin and workout history">
            <div><strong>Garmin + workout history</strong><p role="status">{syncMessage}</p></div>
            <button type="button" onClick={()=>void refreshCloud()} disabled={syncBusy}>{syncBusy ? "Refreshing…" : "Refresh history"}</button>
            {cloud && <button type="button" onClick={async()=>{await saveQueue.current;await fetch("/api/training/session",{method:"DELETE"});cloudRef.current=false;setCloud(false);setSyncMessage("Editing locked. Public history remains visible; your local copy stays on this device.");}}>Lock editing</button>}
          </section>
          <p>Workout history is public. Use your personal editing link to publish changes; otherwise logs stay on this device.</p>
        </details>
        <footer className={styles.footer}>
          <a href="/">← All BrooksL tools</a>
          {(weights.length>0 || data.logs.some(l=>l.garmin?.length)) && <small>Insights derived in part from Garmin device-sourced data.</small>}
        </footer>
      </main>
      <dialog
        ref={dialogRef}
        className={styles.dialog}
        onCancel={() => setSelected(null)}
        onClose={() => setSelected(null)}
      >
        {editing && selected && (
          <form onSubmit={saveLog} onInvalidCapture={() => setNumbersOpen(true)} className={styles.quickLog}>
            <div className={styles.dialogHeader}>
              <div>
                <p className={styles.eyebrow}>{displayDate(selected.date, {weekday:"long", month:"long", day:"numeric"})}</p>
                <h2>{selected.title}</h2>
              </div>
              <button type="button" aria-label="Close workout" onClick={() => setSelected(null)}>✕</button>
            </div>

            {(dayLogs.length > 1 || (dayLogs.length > 0 && !editing.id)) && (
              <div className={styles.dayEntries}>
                {dayLogs.map((l) => (
                  <button type="button" key={l.id} aria-current={l.id === editing.id ? "true" : undefined}
                    className={l.id === editing.id ? styles.dayEntryActive : ""} onClick={() => switchEntry(selected, l)}>{l.title}</button>
                ))}
              </div>
            )}

            <section className={styles.planCard} aria-label="Planned workout">
              <p className={styles.planMeta}><span className={styles.planLabel}>PLANNED</span> {planSummary(selected, data.settings.morning) || "Nothing planned"}</p>
              {selected.goal && <p className={styles.planGoal}>{selected.goal}</p>}
              <details className={styles.planDetails}>
                <summary>Full workout details</summary>
                <dl>
                  <dt>Start / time</dt><dd>{selected.startTime ?? data.settings.morning} · approximately {selected.minutes} minutes{sMiles(selected)}</dd>
                  {selected.goal && <><dt>Goal</dt><dd>{selected.goal}</dd></>}
                  {selected.rpe && <><dt>Effort / RPE</dt><dd>{selected.rpe}</dd></>}
                  {selected.heartRate && <><dt>Heart rate</dt><dd>{selected.heartRate}</dd></>}
                </dl>
                {!!weightsByDate.get(selected.date)?.length && <section className={styles.recordedWeights} aria-label="Recorded Garmin weigh-ins">
                  <h3>Recorded weight · Garmin</h3>
                  {weightsByDate.get(selected.date)!.map(w=><p key={w.id}><strong>{w.pounds.toFixed(1)} lb</strong>{" · "}<time dateTime={w.measuredAt}>{new Date(w.measuredAt).toLocaleTimeString("en-US",{hour:"numeric",minute:"2-digit",timeZone:"America/New_York",timeZoneName:"short"})}</time></p>)}
                </section>}
                <h3>What to do</h3>
                <p>{selected.detail}</p>
              </details>
            </section>

            <label className={styles.actualField}>
              <span>Quick notes</span>
              <textarea
                rows={4}
                maxLength={4000}
                placeholder="What did you actually do? How did it feel?"
                value={isAutoNote(editing.notes) ? "" : editing.notes}
                onChange={(e) => setEditing({ ...editing, notes: e.target.value })}
              />
            </label>

            <div className={styles.quickRow}>
              <label>
                Start time
                <input type="time" value={editing.startTime ?? ""} onChange={(e) => setEditing({ ...editing, startTime: e.target.value })} />
              </label>
              <label>
                Weather
                <input
                  type="text"
                  maxLength={200}
                  value={editing.weather ?? ""}
                  placeholder={weatherNote || "Auto-filled from your location"}
                  onChange={(e) => { weatherManualRef.current = true; setEditing({ ...editing, weather: e.target.value }); }}
                />
              </label>
            </div>

            <div className={styles.quickSelects}>
              <label>
                Effort · RPE
                <select value={editing.rpe} onChange={(e) => setEditing({ ...editing, rpe: Number(e.target.value) })}>
                  <option value={0}>—</option>
                  {withCurrent(RPE_OPTIONS, editing.rpe, (v) => `${v}`).map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}
                </select>
              </label>
              <label>
                Total time
                <select
                  value={editing.minutes > 0 ? withCurrent(TIME_OPTIONS, editing.minutes, secondsLabel).find((o) => sameValue(o.value, editing.minutes))?.value : 0}
                  onChange={(e) => { const minutes = Number(e.target.value); setTimeText(minutes ? secondsLabel(minutes) : ""); setEditing({ ...editing, minutes }); }}
                >
                  <option value={0}>—</option>
                  {withCurrent(TIME_OPTIONS, editing.minutes, secondsLabel).map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}
                </select>
              </label>
              <label>
                Total distance
                <select
                  value={editing.miles > 0 ? withCurrent(DISTANCE_OPTIONS, editing.miles, (v) => `${v.toFixed(2)} mi`).find((o) => sameValue(o.value, editing.miles))?.value : 0}
                  onChange={(e) => setEditing({ ...editing, miles: Number(e.target.value) })}
                >
                  <option value={0}>—</option>
                  {withCurrent(DISTANCE_OPTIONS, editing.miles, (v) => `${v.toFixed(2)} mi`).map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}
                </select>
              </label>
              <label>
                Status
                <select value={editing.status} onChange={(e) => setEditing({ ...editing, status: e.target.value as Workout["status"] })}>
                  <option value="completed">Completed</option>
                  <option value="modified">Modified</option>
                  <option value="skipped">Skipped</option>
                </select>
              </label>
            </div>

            <div className={styles.garminBox} aria-label="Garmin data">
              <div className={styles.garminHead}>
                <span>
                  <strong>Garmin</strong>{" · "}
                  {editing.garmin?.length
                    ? `${editing.garmin[0].name} · ${secondsLabel(editing.garmin[0].minutes)} · ${editing.garmin[0].miles.toFixed(2)} mi${editing.garmin[0].avgHr ? ` · ${editing.garmin[0].avgHr} bpm` : ""}${editing.garmin.length > 1 ? ` · +${editing.garmin.length - 1} more` : ""}`
                    : "no activity matched yet"}
                </span>
                <button type="button" onClick={() => void requestFreshGarmin()} disabled={refreshBusy} aria-busy={refreshBusy}>
                  {requestBusy || pendingRefresh ? "Refreshing…" : "↻ Refresh"}
                </button>
              </div>
              {refreshStatus && <p className={styles.garminStatus}>{refreshStatus}</p>}
              {!!editing.garmin?.length && <small>Insights derived in part from Garmin device-sourced data.</small>}
            </div>

            <details className={styles.numbersDrawer} open={numbersOpen} onToggle={(e) => setNumbersOpen(e.currentTarget.open)}>
              <summary>More details · optional</summary>
              <div className={styles.formGrid}>
                <label className={styles.fullWidth}>
                  Workout
                  <input maxLength={200} value={editing.title} onChange={(e) => setEditing({ ...editing, title: e.target.value })} />
                </label>
                <label>
                  Date
                  <input type="date" value={editing.date} onChange={(e) => setEditing({ ...editing, date: e.target.value })} />
                </label>
                <label>
                  Type
                  <select value={editing.kind} onChange={(e) => setEditing({ ...editing, kind: e.target.value as Workout["kind"] })}>
                    <option value="run">Run</option>
                    <option value="strength">Murph / strength</option>
                    <option value="murph">Murph</option>
                    <option value="recovery">Recovery</option>
                  </select>
                </label>
                <label>
                  Murph format
                  <select value={editing.partition} onChange={(e) => setEditing({ ...editing, partition: e.target.value as Workout["partition"] })}>
                    <option value="unpartitioned">Unpartitioned</option>
                    <option value="partitioned">Partitioned</option>
                  </select>
                </label>
                <label>Exact time · minutes:seconds
                  <input type="text" inputMode="text" placeholder="30:00" pattern="[0-9]{1,4}:[0-5][0-9]" value={timeText}
                    onChange={e=>{const value=e.target.value;setTimeText(value);if(!value)setEditing({...editing,minutes:0});else if(/^\d{1,4}:[0-5]\d$/.test(value)){const [m,s]=value.split(":").map(Number);setEditing({...editing,minutes:m+s/60});}}} />
                </label>
                {(
                  [
                    ["miles", "Exact distance · miles", "0.001"],
                    ["avgHr", "Average heart rate · bpm", "1"],
                    ["maxHr", "Maximum heart rate · bpm", "1"],
                    ["runMinutes", "Running time · minutes", "0.01"],
                    ["strengthMinutes", "Murph / strength time · minutes", "0.01"],
                    ["pullups", "Total pull-ups", "1"],
                    ["pushups", "Total push-ups", "1"],
                    ["squats", "Total air squats", "1"],
                    ["vest", "Vest · lb", "0.5"],
                    ["strictMax", "Best unbroken strict pull-ups", "1"],
                    ["weight", "Body weight · lb (optional)", "0.1"],
                  ] as const
                ).map(([key, label]) => (
                  <label key={key}>
                    {label}
                    <input
                      type="number"
                      min="0"
                      max={key.endsWith("Hr") ? 250 : key.toLowerCase().includes("minutes") ? 1440 : 10000}
                      step="any"
                      value={editing[key] ? Number(editing[key].toFixed(3)) : ""}
                      onChange={(e) => setEditing({ ...editing, [key]: Number(e.target.value) })}
                    />
                  </label>
                ))}
                <p className={`${styles.formHelp} ${styles.fullWidth}`}>
                  Record actual work, not planned work. For a timed 5K/10K, exclude warm-up and cooldown. Choose
                  the 5K or 10K distance above, or enter an exact race time such as 21:45. For Murph, record
                  full distance, reps, vest load, format, and any scaling.
                </p>
                <label className={`${styles.checkbox} ${styles.fullWidth}`}>
                  <input type="checkbox" checked={editing.scaled} onChange={(e) => setEditing({ ...editing, scaled: e.target.checked })} />
                  Used assistance, shortened reps, or otherwise scaled Murph
                </label>
              </div>
            </details>

            <div className={styles.dialogFooter}>
              <div className={styles.footerNote}>
                <span>{cloud ? "Editing unlocked + local backup" : "Local only until editing is unlocked"}</span>
                {!!editing.id && <button type="button" className={styles.linkButton} onClick={() => switchEntry(selected)}>＋ Add another entry</button>}
              </div>
              <button className={styles.primaryButton} type="submit">
                Save workout ✓
              </button>
            </div>
          </form>
        )}
      </dialog>
    </div>
  );
}
