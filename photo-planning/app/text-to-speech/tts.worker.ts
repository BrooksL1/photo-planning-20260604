/// <reference lib="webworker" />
// Runs Kokoro off the main thread so the page stays responsive while it
// downloads the model and synthesizes speech.
import { KokoroTTS } from "kokoro-js";

export type WorkerRequest =
  | { type: "load"; device: "webgpu" | "wasm" }
  | { type: "generate"; id: number; text: string; voice: string; speed: number };

export type WorkerResponse =
  | { type: "progress"; progress: number }
  | { type: "ready"; device: "webgpu" | "wasm" }
  | { type: "error"; message: string; id?: number }
  | { type: "audio"; id: number; samples: Float32Array; sampleRate: number };

type Voice = NonNullable<Parameters<KokoroTTS["generate"]>[1]>["voice"];
const MODEL = "onnx-community/Kokoro-82M-v1.0-ONNX";
const ctx = self as unknown as DedicatedWorkerGlobalScope;
const post = (m: WorkerResponse, transfer: Transferable[] = []) => ctx.postMessage(m, transfer);

let tts: KokoroTTS | null = null;
let loading: Promise<void> | null = null;

async function load(device: "webgpu" | "wasm") {
  const files = new Map<string, { loaded: number; total: number }>();
  const progress_callback = (p: { status?: string; file?: string; loaded?: number; total?: number }) => {
    if (p.status !== "progress" || !p.file || !p.total) return;
    files.set(p.file, { loaded: p.loaded ?? 0, total: p.total });
    let loaded = 0, total = 0;
    for (const f of files.values()) { loaded += f.loaded; total += f.total; }
    post({ type: "progress", progress: total ? loaded / total : 0 });
  };
  const attempt = (d: "webgpu" | "wasm") =>
    KokoroTTS.from_pretrained(MODEL, { dtype: d === "webgpu" ? "fp32" : "q8", device: d, progress_callback });
  try {
    tts = await attempt(device);
    post({ type: "ready", device });
  } catch (e) {
    if (device !== "webgpu") throw e;
    files.clear();
    tts = await attempt("wasm");
    post({ type: "ready", device: "wasm" });
  }
}

ctx.onmessage = async (event: MessageEvent<WorkerRequest>) => {
  const msg = event.data;
  try {
    if (msg.type === "load") {
      loading ??= load(msg.device);
      await loading;
    } else if (msg.type === "generate") {
      if (!tts) throw new Error("Voice model is not loaded yet.");
      const out = await tts.generate(msg.text, {
        voice: msg.voice as Voice,
        speed: msg.speed,
      });
      const samples = out.audio as Float32Array;
      post({ type: "audio", id: msg.id, samples, sampleRate: out.sampling_rate }, [samples.buffer]);
    }
  } catch (e) {
    if (msg.type === "load") loading = null;
    post({ type: "error", message: e instanceof Error ? e.message : String(e), id: msg.type === "generate" ? msg.id : undefined });
  }
};
