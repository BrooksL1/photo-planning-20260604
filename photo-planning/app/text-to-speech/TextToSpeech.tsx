"use client";

import Link from "next/link";
import { useCallback, useEffect, useMemo, useRef, useState, useSyncExternalStore } from "react";
import { splitText } from "./chunk";
import { Reader, type EngineKind, type PlayState } from "./engine";
import styles from "./tts.module.css";

const KOKORO_VOICES: { id: string; label: string }[] = [
  { id: "af_heart", label: "Heart — US woman (best)" },
  { id: "af_bella", label: "Bella — US woman" },
  { id: "af_nicole", label: "Nicole — US woman, soft" },
  { id: "af_sarah", label: "Sarah — US woman" },
  { id: "af_sky", label: "Sky — US woman" },
  { id: "af_nova", label: "Nova — US woman" },
  { id: "af_alloy", label: "Alloy — US woman" },
  { id: "af_aoede", label: "Aoede — US woman" },
  { id: "af_kore", label: "Kore — US woman" },
  { id: "af_jessica", label: "Jessica — US woman" },
  { id: "af_river", label: "River — US woman" },
  { id: "am_michael", label: "Michael — US man" },
  { id: "am_fenrir", label: "Fenrir — US man" },
  { id: "am_puck", label: "Puck — US man" },
  { id: "am_adam", label: "Adam — US man" },
  { id: "am_echo", label: "Echo — US man" },
  { id: "am_eric", label: "Eric — US man" },
  { id: "am_liam", label: "Liam — US man" },
  { id: "am_onyx", label: "Onyx — US man, deep" },
  { id: "am_santa", label: "Santa — US man" },
  { id: "bf_emma", label: "Emma — UK woman" },
  { id: "bf_isabella", label: "Isabella — UK woman" },
  { id: "bf_alice", label: "Alice — UK woman" },
  { id: "bf_lily", label: "Lily — UK woman" },
  { id: "bm_george", label: "George — UK man" },
  { id: "bm_fable", label: "Fable — UK man" },
  { id: "bm_lewis", label: "Lewis — UK man" },
  { id: "bm_daniel", label: "Daniel — UK man" },
];

const STORAGE_KEY = "brooksl.tts.v2";
const IOS_UA = /iPhone|iPad|iPod/;
const noSubscribe = () => () => {};
const BACK = [5, 2];
const FORWARD = [5, 10, 20];

type Saved = { engine: EngineKind; voice: string; browserVoice: string; speed: number };

export default function TextToSpeech() {
  const [text, setText] = useState("");
  const [engine, setEngine] = useState<EngineKind>("hq");
  const [voice, setVoice] = useState("af_heart");
  const [browserVoice, setBrowserVoice] = useState("");
  const [speed, setSpeed] = useState(1);
  const [browserVoices, setBrowserVoices] = useState<SpeechSynthesisVoice[]>([]);
  const [hasBrowserSpeech, setHasBrowserSpeech] = useState(true);
  const [state, setState] = useState<PlayState>("idle");
  const [chunks, setChunks] = useState<string[]>([]);
  const [current, setCurrent] = useState(0);
  const [download, setDownload] = useState<number | null>(null);
  const [device, setDevice] = useState<"webgpu" | "wasm" | null>(null);
  const [error, setError] = useState("");
  const isIOS = useSyncExternalStore(noSubscribe, () => IOS_UA.test(navigator.userAgent), () => false);
  const readerRef = useRef<Reader | null>(null);
  const currentRef = useRef<HTMLElement | null>(null);

  useEffect(() => {
    const reader = new Reader({
      state: setState,
      chunk: setCurrent,
      progress: setDownload,
      device: (d) => { setDevice(d); setDownload(null); },
      error: setError,
    });
    readerRef.current = reader;
    return () => { reader.dispose(); readerRef.current = null; };
  }, []);

  // Restore saved settings and discover the browser's own voices.
  useEffect(() => {
    try {
      const saved = JSON.parse(localStorage.getItem(STORAGE_KEY) ?? "null") as Partial<Saved> | null;
      if (saved) {
        if (saved.engine === "hq" || saved.engine === "instant") setEngine(saved.engine);
        if (KOKORO_VOICES.some((v) => v.id === saved.voice)) setVoice(saved.voice!);
        if (typeof saved.browserVoice === "string") setBrowserVoice(saved.browserVoice);
        if (typeof saved.speed === "number" && saved.speed >= 0.5 && saved.speed <= 2) setSpeed(saved.speed);
      }
      else if (IOS_UA.test(navigator.userAgent)) setEngine("instant");
    } catch { /* ignore corrupt settings */ }
    if (!("speechSynthesis" in window)) {
      setHasBrowserSpeech(false);
      return;
    }
    const load = () => setBrowserVoices(window.speechSynthesis.getVoices());
    load();
    window.speechSynthesis.addEventListener("voiceschanged", load);
    return () => window.speechSynthesis.removeEventListener("voiceschanged", load);
  }, []);

  const effectiveBrowserVoice = useMemo(() => {
    if (browserVoices.some((v) => v.voiceURI === browserVoice)) return browserVoice;
    const preferred = browserVoices.find((v) => v.default && v.lang.startsWith("en")) ??
      browserVoices.find((v) => v.lang.startsWith("en")) ?? browserVoices[0];
    return preferred?.voiceURI ?? "";
  }, [browserVoices, browserVoice]);

  const activeVoice = engine === "hq" ? voice : effectiveBrowserVoice;

  useEffect(() => {
    try {
      localStorage.setItem(STORAGE_KEY, JSON.stringify({ engine, voice, browserVoice, speed } satisfies Saved));
    } catch { /* storage may be unavailable */ }
  }, [engine, voice, browserVoice, speed]);

  // Apply voice and speed changes to a reading in progress.
  useEffect(() => {
    readerRef.current?.update({ engine, voice: activeVoice, speed });
  }, [engine, activeVoice, speed]);

  // Start fetching the voice model as soon as the high-quality engine is chosen.
  useEffect(() => {
    if (engine === "hq") readerRef.current?.preload();
  }, [engine]);

  useEffect(() => {
    currentRef.current?.scrollIntoView({ block: "center", behavior: "smooth" });
  }, [current, state]);

  const active = state !== "idle";
  const options = { engine, voice: activeVoice, speed };

  const play = useCallback(() => {
    const parts = splitText(text);
    if (!parts.length) return;
    setError("");
    setChunks(parts);
    setCurrent(0);
    readerRef.current?.start(parts, 0, options);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [text, engine, activeVoice, speed]);

  const toggle = () => {
    if (state === "idle") play();
    else if (state === "paused") readerRef.current?.resume();
    else readerRef.current?.pause();
  };

  const loadingModel = engine === "hq" && state === "loading" && download !== null;
  const modelNote =
    engine === "hq" && device
      ? `Voice model ready · ${device === "webgpu" ? "using your graphics chip" : "running on your processor"}`
      : "";

  return (
    <div className={styles.app}>
      <header className={styles.header}>
        <Link href="/" className={styles.brand}>
          Brooks<span>L</span>
        </Link>
        <span className={styles.tag}>TEXT TO SPEECH</span>
        <Link href="/" className={styles.back}>← All tools</Link>
      </header>

      <main className={styles.main}>
        <h1>
          Paste it. <em>Hear it.</em>
        </h1>
        <p className={styles.lede}>
          Drop in as much text as you like and have it read aloud. Everything runs in your browser —
          your text never leaves this device.
        </p>

        <section className={styles.controls} aria-label="Voice settings">
          <fieldset className={styles.engines} disabled={active}>
            <legend>Engine</legend>
            <label className={engine === "hq" ? styles.on : ""}>
              <input type="radio" name="engine" checked={engine === "hq"} onChange={() => setEngine("hq")} />
              <strong>Natural voices</strong>
              <small>Kokoro · 28 voices · one-time download</small>
            </label>
            <label className={engine === "instant" ? styles.on : ""}>
              <input
                type="radio"
                name="engine"
                checked={engine === "instant"}
                disabled={!hasBrowserSpeech}
                onChange={() => setEngine("instant")}
              />
              <strong>Instant</strong>
              <small>Your device&apos;s built-in voices · no download</small>
            </label>
          </fieldset>

          <label className={styles.field}>
            Voice
            {engine === "hq" ? (
              <select value={voice} onChange={(e) => setVoice(e.target.value)}>
                {KOKORO_VOICES.map((v) => (
                  <option key={v.id} value={v.id}>{v.label}</option>
                ))}
              </select>
            ) : (
              <select
                value={effectiveBrowserVoice}
                onChange={(e) => setBrowserVoice(e.target.value)}
                disabled={!browserVoices.length}
              >
                {browserVoices.length === 0 && <option value="">No voices found</option>}
                {browserVoices.map((v) => (
                  <option key={v.voiceURI} value={v.voiceURI}>{v.name} ({v.lang})</option>
                ))}
              </select>
            )}
          </label>

          <label className={styles.field}>
            <span className={styles.speedRow}>
              Speed <output>{speed.toFixed(2)}×</output>
            </span>
            <input
              type="range"
              min={0.5}
              max={2}
              step={0.05}
              value={speed}
              onChange={(e) => setSpeed(Number(e.target.value))}
              aria-label="Speaking speed"
            />
            <span className={styles.ticks} aria-hidden="true"><span>0.5×</span><span>1×</span><span>2×</span></span>
          </label>
        </section>

        {active ? (
          <section className={styles.reader} aria-label="Reading" aria-live="off">
            {chunks.map((chunk, i) => (
              <button
                key={i}
                type="button"
                ref={i === current ? (el) => { currentRef.current = el; } : undefined}
                className={`${styles.chunk} ${i === current ? styles.now : i < current ? styles.done : ""}`}
                onClick={() => readerRef.current?.seek(i)}
                aria-current={i === current ? "true" : undefined}
              >
                {chunk}
              </button>
            ))}
          </section>
        ) : (
          <label className={styles.paste}>
            <span className="sr-only">Text to read aloud</span>
            <textarea
              value={text}
              onChange={(e) => setText(e.target.value)}
              placeholder="Paste or type the text you want read aloud…"
              rows={14}
              spellCheck
            />
            <span className={styles.count}>
              {text.trim() ? `${text.trim().split(/\s+/).length.toLocaleString()} words` : "Nothing yet"}
              {text && (
                <button type="button" onClick={() => setText("")}>Clear</button>
              )}
            </span>
          </label>
        )}

        <div className={styles.transport}>
          <button
            type="button"
            className={styles.primary}
            onClick={toggle}
            disabled={state === "idle" && !text.trim()}
          >
            {state === "idle" ? "▶ Read aloud" : state === "paused" ? "▶ Resume" : "❚❚ Pause"}
          </button>
          <span className={styles.skips} role="group" aria-label="Skip back">
            {BACK.map((n) => (
              <button key={n} type="button" onClick={() => readerRef.current?.skip(-n)} disabled={!active} aria-label={`Back ${n} sentences`}>
                ⏪ {n}
              </button>
            ))}
          </span>
          <span className={styles.skips} role="group" aria-label="Skip forward">
            {FORWARD.map((n) => (
              <button key={n} type="button" onClick={() => readerRef.current?.skip(n)} disabled={!active} aria-label={`Forward ${n} sentences`}>
                {n} ⏩
              </button>
            ))}
          </span>
          <button type="button" onClick={() => readerRef.current?.stop()} disabled={!active}>
            ■ Stop
          </button>
          {active && (
            <span className={styles.position}>
              {Math.min(current + 1, chunks.length)} / {chunks.length}
            </span>
          )}
        </div>

        <div className={styles.status} role="status">
          {loadingModel ? (
            <>
              <span>Downloading voice model… {Math.round((download ?? 0) * 100)}% (first time only)</span>
              <progress value={download ?? 0} max={1} />
            </>
          ) : state === "loading" && engine === "hq" ? (
            <span>Preparing voice…</span>
          ) : (
            <span>{modelNote}</span>
          )}
        </div>
        {isIOS && (
          <p className={styles.silent}>
            No sound? Switch your iPhone&apos;s ringer on (no orange showing on the side switch) and turn the volume up.
          </p>
        )}
        {error && <p className={styles.error} role="alert">{error}</p>}

        <p className={styles.note}>
          Tap any sentence while reading to jump there, or use the skip buttons. Changing the voice or speed takes effect at the
          start of the current sentence. On phones, keep the screen on while it reads. The natural voices
          sound human but don&apos;t act out emotion; for more drama you&apos;d add a cloud voice later.
        </p>
      </main>
    </div>
  );
}
