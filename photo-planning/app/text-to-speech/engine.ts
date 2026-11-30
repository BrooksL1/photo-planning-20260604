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

type Pending = {
  resolve(audio: { samples: Float32Array; sampleRate: number }): void;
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
  private cache = new Map<number, Promise<AudioBuffer>>();

  constructor(private events: Events) {}

  // Must be called from a click or tap so the browser lets audio start.
  start(chunks: string[], from: number, opts: Options) {
    this.opts = opts;
    this.chunks = chunks;
    this.index = Math.min(Math.max(from, 0), Math.max(chunks.length - 1, 0));
    if (opts.engine === "hq") this.unlockAudio();
    else this.markPlayback();
    this.begin();
  }

  pause() {
    if (this.state !== "playing" && this.state !== "loading") return;
    this.paused = true;
    if (this.opts.engine === "hq") {
      void this.audio?.suspend();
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
      void this.audio?.resume();
      this.setState(this.source ? "playing" : "loading");
    } else {
      this.begin();
    }
  }

  stop() {
    this.keepAlive?.pause();
    this.session++;
    this.paused = false;
    this.halt();
    this.index = 0;
    this.setState("idle");
  }

  seek(index: number) {
    if (this.state === "idle" || !this.chunks.length) return;
    this.index = Math.min(Math.max(index, 0), this.chunks.length - 1);
    if (this.opts.engine === "hq") this.unlockAudio();
    this.begin();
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
    this.keepAlive?.pause();
    this.session++;
    this.halt();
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

  // iPhones mute Web Audio when the ringer switch is on silent unless the page
  // declares itself a "playback" app, and keep the audio context locked until
  // sound is started inside a tap, so both are handled here.
  // Playing a silent <audio> element makes iOS treat the page as a media player,
  // which then ignores the ringer switch for Web Audio and speech as well.
  private keepAlive: HTMLAudioElement | null = null;

  private startKeepAlive() {
    if (!/iPhone|iPad|iPod/.test(navigator.userAgent)) return;
    if (!this.keepAlive) {
      const rate = 8000;
      const bytes = new DataView(new ArrayBuffer(44 + rate));
      const text = (o: number, t: string) => [...t].forEach((c, i) => bytes.setUint8(o + i, c.charCodeAt(0)));
      text(0, "RIFF"); bytes.setUint32(4, 36 + rate, true); text(8, "WAVEfmt ");
      bytes.setUint32(16, 16, true); bytes.setUint16(20, 1, true); bytes.setUint16(22, 1, true);
      bytes.setUint32(24, rate, true); bytes.setUint32(28, rate, true);
      bytes.setUint16(32, 1, true); bytes.setUint16(34, 8, true);
      text(36, "data"); bytes.setUint32(40, rate, true);
      for (let i = 0; i < rate; i++) bytes.setUint8(44 + i, 128);
      const el = new Audio(URL.createObjectURL(new Blob([bytes], { type: "audio/wav" })));
      el.loop = true;
      this.keepAlive = el;
    }
    void this.keepAlive.play().catch(() => {});
  }

  private markPlayback() {
    this.startKeepAlive();
    const session = (navigator as Navigator & { audioSession?: { type: string } }).audioSession;
    if (session) {
      try { session.type = "playback"; } catch { /* unsupported */ }
    }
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
        const buffer = await this.synthesize(i)!;
        if (session !== this.session) return;
        if (!this.paused) this.setState("playing");
        await this.play(buffer);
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

  private synthesize(i: number): Promise<AudioBuffer> | null {
    if (i >= this.chunks.length) return null;
    let promise = this.cache.get(i);
    if (promise) return promise;
    const { voice, speed } = this.opts;
    const text = this.chunks[i];
    promise = this.loadModel().then(
      () =>
        new Promise<AudioBuffer>((resolve, reject) => {
          const id = this.nextId++;
          this.pending.set(id, {
            resolve: ({ samples, sampleRate }) => {
              const buffer = this.audio!.createBuffer(1, samples.length, sampleRate);
              buffer.copyToChannel(samples as Float32Array<ArrayBuffer>, 0);
              resolve(buffer);
            },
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
