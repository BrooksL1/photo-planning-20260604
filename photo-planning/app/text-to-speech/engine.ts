import type { WorkerRequest, WorkerResponse } from "./tts.worker";

export type EngineKind = "hq" | "instant";
export type PlayState = "idle" | "loading" | "playing" | "paused";
export type Options = { engine: EngineKind; voice: string; speed: number };
export type Events = {
  state(state: PlayState): void;
  chunk(index: number): void;
  progress(fraction: number): void;
  device(device: "webgpu" | "wasm"): void;
  error(message: string): void;
};

type Clip = { samples: Float32Array; sampleRate: number };

type Pending = {
  resolve(audio: Clip): void;
  reject(error: Error): void;
};

// How many chunks past the current one are synthesized ahead of time.
const LOOKAHEAD = 3;

// Plays a list of text chunks one after another, either with Kokoro (in a Web
// Worker, played through Web Audio) or with the browser's built-in speech.
export class Reader {
  state: PlayState = "idle";
  private opts: Options = { engine: "hq", voice: "af_heart", speed: 1 };
  private chunks: string[] = [];
  private index = 0;
  private session = 0;
  private paused = false;

  private worker: Worker | null = null;
  private modelReady: Promise<void> | null = null;
  private pending = new Map<number, Pending>();
  private nextId = 1;
  private audio: AudioContext | null = null;
  private source: AudioBufferSourceNode | null = null;
  private cache = new Map<number, Promise<Clip>>();

  constructor(private events: Events) {}

  // Must be called from a click or tap so the browser lets audio start.
  start(chunks: string[], from: number, opts: Options) {
    this.opts = opts;
    this.chunks = chunks;
    this.index = Math.min(Math.max(from, 0), Math.max(chunks.length - 1, 0));
    this.activate();
  }

  // Must run inside the tap that started playback. Sets up audio so it plays
  // even when an iPhone's ringer switch is on silent, then (re)starts reading.
  private activate() {
    this.markPlayback();
    if (this.opts.engine === "hq" && !this.viaElement) this.unlockAudio();
    this.begin();
    if (this.viaElement) this.primeElement();
  }

  pause() {
    if (this.state !== "playing" && this.state !== "loading") return;
    this.paused = true;
    if (this.opts.engine === "hq") {
      if (this.viaElement) this.el?.pause();
      else void this.audio?.suspend();
    } else {
      this.session++;
      window.speechSynthesis.cancel();
    }
    this.setState("paused");
  }

  resume() {
    if (this.state !== "paused") return;
    this.paused = false;
    if (this.opts.engine === "hq") {
      if (this.viaElement) {
        if (this.elementDone) void this.el?.play().catch(() => {});
      } else void this.audio?.resume();
      this.setState(this.source || this.elementDone ? "playing" : "loading");
    } else {
      this.begin();
    }
  }

  stop() {
    this.session++;
    this.paused = false;
    this.halt();
    this.index = 0;
    this.setState("idle");
  }

  seek(index: number) {
    if (this.state === "idle" || !this.chunks.length) return;
    this.index = Math.min(Math.max(index, 0), this.chunks.length - 1);
    this.activate();
  }

  skip(delta: number) {
    this.seek(this.index + delta);
  }

  // Applies a new voice or speed, restarting the current chunk if playing.
  update(opts: Options) {
    const changed = opts.voice !== this.opts.voice || opts.speed !== this.opts.speed;
    this.opts = opts;
    if (!changed || this.state === "idle") return;
    this.cache.clear();
    if (this.paused) return;
    this.begin();
  }

  dispose() {
    this.session++;
    this.halt();
    this.el = null;
    this.worker?.terminate();
    this.worker = null;
    void this.audio?.close();
    this.audio = null;
  }

  // Starts downloading the voice model without playing anything.
  preload() {
    if (this.opts.engine === "hq") void this.loadModel().catch(() => {});
  }

  private begin() {
    const session = ++this.session;
    this.paused = false;
    this.halt();
    this.setState("loading");
    void (this.opts.engine === "hq" ? this.runHq(session) : this.runInstant(session));
  }

  private halt() {
    if (this.source) {
      const src = this.source;
      this.source = null;
      src.onended = null;
      try { src.stop(); } catch { /* already stopped */ }
    }
    if (this.el && !this.paused) this.el.pause();
    const done = this.elementDone;
    this.elementDone = null;
    done?.();
    if (typeof window !== "undefined" && "speechSynthesis" in window) {
      const synth = window.speechSynthesis;
      // Safari drops an utterance spoken right after a needless cancel().
      if (synth.speaking || synth.pending) synth.cancel();
    }
    if (this.audio?.state === "suspended" && !this.paused) void this.audio.resume();
  }

  private setState(state: PlayState) {
    this.state = state;
    this.events.state(state);
  }

  // iPhones mute Web Audio (and often speech) when the ringer switch is on
  // silent, but not audio played through a media element, which is how YouTube
  // and podcasts stay audible. So on iOS the speech is played through one
  // <audio> element, started inside the tap, and the page also declares itself
  // a "playback" app where the browser supports it.
  private readonly viaElement =
    typeof navigator !== "undefined" && /iPhone|iPad|iPod/.test(navigator.userAgent);
  private el: HTMLAudioElement | null = null;
  private elementDone: (() => void) | null = null;
  private silentUrl = "";

  private markPlayback() {
    const session = (navigator as Navigator & { audioSession?: { type: string } }).audioSession;
    if (session) {
      try { session.type = "playback"; } catch { /* unsupported */ }
    }
  }

  // Plays a silent loop in the tap so the element is allowed to play later, and
  // so the "media" audio session stays active while the voice model works.
  private primeElement() {
    if (!this.silentUrl) this.silentUrl = URL.createObjectURL(wav(new Float32Array(8000), 8000));
    this.el ??= new Audio();
    const el = this.el;
    if (this.elementDone) return;
    el.loop = true;
    el.src = this.silentUrl;
    void el.play().catch(() => {});
  }

  private unlockAudio() {
    this.markPlayback();
    if (!this.audio) {
      const ctx = new AudioContext();
      // iOS suspends or "interrupts" the context on calls, alarms and tab switches.
      ctx.onstatechange = () => {
        if (!this.paused && this.state === "playing" && ctx.state !== "running") void ctx.resume();
      };
      this.audio = ctx;
    }
    void this.audio.resume();
    const blip = this.audio.createBufferSource();
    blip.buffer = this.audio.createBuffer(1, 1, this.audio.sampleRate);
    blip.connect(this.audio.destination);
    blip.start();
  }

  private async runHq(session: number) {
    try {
      while (this.index < this.chunks.length) {
        if (session !== this.session) return;
        const i = this.index;
        this.events.chunk(i);
        this.prune(i);
        for (let k = 1; k <= LOOKAHEAD; k++) this.synthesize(i + k)?.catch(() => {});
        const clip = await this.synthesize(i)!;
        if (session !== this.session) return;
        if (!this.paused) this.setState("playing");
        await (this.viaElement ? this.playElement(clip) : this.play(this.toBuffer(clip)));
        if (session !== this.session) return;
        this.index = i + 1;
      }
      this.stop();
    } catch (e) {
      if (session !== this.session) return;
      this.events.error(e instanceof Error ? e.message : String(e));
      this.stop();
    }
  }

  private async runInstant(session: number) {
    while (this.index < this.chunks.length) {
      if (session !== this.session) return;
      const i = this.index;
      this.events.chunk(i);
      this.setState("playing");
      await this.speak(this.chunks[i]);
      if (session !== this.session) return;
      this.index = i + 1;
    }
    this.stop();
  }

  private speak(text: string) {
    return new Promise<void>((resolve) => {
      const synth = window.speechSynthesis;
      const u = new SpeechSynthesisUtterance(text);
      u.rate = this.opts.speed;
      const voice = synth.getVoices().find((v) => v.voiceURI === this.opts.voice);
      if (voice) { u.voice = voice; u.lang = voice.lang; }
      u.onend = () => resolve();
      u.onerror = () => resolve();
      synth.speak(u);
    });
  }

  private toBuffer({ samples, sampleRate }: Clip): AudioBuffer {
    const buffer = this.audio!.createBuffer(1, samples.length, sampleRate);
    buffer.copyToChannel(samples as Float32Array<ArrayBuffer>, 0);
    return buffer;
  }

  private playElement(clip: Clip) {
    return new Promise<void>((resolve, reject) => {
      const el = this.el!;
      const url = URL.createObjectURL(wav(clip.samples, clip.sampleRate));
      const finish = () => {
        el.onended = null;
        el.onerror = null;
        if (this.elementDone === finish) this.elementDone = null;
        URL.revokeObjectURL(url);
        resolve();
      };
      this.elementDone = finish;
      el.onended = finish;
      el.onerror = finish;
      el.loop = false;
      el.src = url;
      if (this.paused) return;
      el.play().catch(() => {
        this.elementDone = null;
        reject(new Error("Your phone blocked the audio. Tap Read aloud again."));
      });
    });
  }

  private play(buffer: AudioBuffer) {
    return new Promise<void>((resolve) => {
      const ctx = this.audio!;
      const src = ctx.createBufferSource();
      src.buffer = buffer;
      src.connect(ctx.destination);
      src.onended = () => {
        if (this.source === src) this.source = null;
        resolve();
      };
      this.source = src;
      src.start();
    });
  }

  private prune(current: number) {
    for (const i of this.cache.keys()) if (i < current) this.cache.delete(i);
  }

  private synthesize(i: number): Promise<Clip> | null {
    if (i >= this.chunks.length) return null;
    let promise = this.cache.get(i);
    if (promise) return promise;
    const { voice, speed } = this.opts;
    const text = this.chunks[i];
    promise = this.loadModel().then(
      () =>
        new Promise<Clip>((resolve, reject) => {
          const id = this.nextId++;
          this.pending.set(id, {
            resolve,
            reject,
          });
          this.post({ type: "generate", id, text, voice, speed });
        }),
    );
    this.cache.set(i, promise);
    promise.catch(() => this.cache.delete(i));
    return promise;
  }

  private post(message: WorkerRequest) {
    this.worker!.postMessage(message);
  }

  private loadModel(): Promise<void> {
    this.modelReady ??= new Promise<void>((resolve, reject) => {
      const worker = new Worker(new URL("./tts.worker.ts", import.meta.url), { type: "module" });
      this.worker = worker;
      const fail = (error: Error) => {
        this.modelReady = null;
        this.worker = null;
        worker.terminate();
        for (const p of this.pending.values()) p.reject(error);
        this.pending.clear();
        reject(error);
      };
      worker.onmessage = (event: MessageEvent<WorkerResponse>) => {
        const m = event.data;
        if (m.type === "progress") this.events.progress(m.progress);
        else if (m.type === "ready") { this.events.device(m.device); resolve(); }
        else if (m.type === "audio") {
          this.pending.get(m.id)?.resolve({ samples: m.samples, sampleRate: m.sampleRate });
          this.pending.delete(m.id);
        } else if (m.type === "error") {
          const error = new Error(m.message);
          if (m.id === undefined) fail(error);
          else { this.pending.get(m.id)?.reject(error); this.pending.delete(m.id); }
        }
      };
      worker.onerror = (e) => fail(new Error(e.message || "The voice engine failed to start."));
      const gpu = "gpu" in navigator && !/Android|iPhone|iPad|Mobile/i.test(navigator.userAgent);
      this.post({ type: "load", device: gpu ? "webgpu" : "wasm" });
    });
    return this.modelReady;
  }
}

// Encodes mono float samples as a 16-bit WAV file.
function wav(samples: Float32Array, rate: number): Blob {
  const view = new DataView(new ArrayBuffer(44 + samples.length * 2));
  const text = (o: number, t: string) => [...t].forEach((c, i) => view.setUint8(o + i, c.charCodeAt(0)));
  text(0, "RIFF");
  view.setUint32(4, 36 + samples.length * 2, true);
  text(8, "WAVEfmt ");
  view.setUint32(16, 16, true);
  view.setUint16(20, 1, true);
  view.setUint16(22, 1, true);
  view.setUint32(24, rate, true);
  view.setUint32(28, rate * 2, true);
  view.setUint16(32, 2, true);
  view.setUint16(34, 16, true);
  text(36, "data");
  view.setUint32(40, samples.length * 2, true);
  for (let i = 0; i < samples.length; i++) {
    const v = Math.max(-1, Math.min(1, samples[i]));
    view.setInt16(44 + i * 2, v < 0 ? v * 0x8000 : v * 0x7fff, true);
  }
  return new Blob([view], { type: "audio/wav" });
}
