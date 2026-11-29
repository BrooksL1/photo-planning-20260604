// Splits pasted text into speakable chunks: whole sentences where possible,
// packed up to `max` characters, with oversized sentences broken at commas,
// then at spaces. Short chunks keep the first audio fast and stay inside
// Kokoro's input limit.
export function splitText(input: string, max = 240): string[] {
  const text = input.replace(/\r\n?/g, "\n").replace(/[ \t]+/g, " ").trim();
  if (!text) return [];

  const sentences: string[] = [];
  for (const para of text.split(/\n{1,}/)) {
    const p = para.trim();
    if (!p) continue;
    const found = p.match(/[^.!?…]+(?:[.!?…]+["'”’)\]]*|$)\s*/g) ?? [p];
    for (const s of found) if (s.trim()) sentences.push(s.trim());
    // A paragraph break always ends a chunk.
    sentences.push("\n");
  }

  const chunks: string[] = [];
  let cur = "";
  const flush = () => {
    if (cur.trim()) chunks.push(cur.trim());
    cur = "";
  };
  for (const s of sentences) {
    if (s === "\n") {
      flush();
      continue;
    }
    for (const piece of breakLong(s, max)) {
      if (cur && cur.length + 1 + piece.length > max) flush();
      cur = cur ? `${cur} ${piece}` : piece;
    }
  }
  flush();
  return chunks;
}

function breakLong(s: string, max: number): string[] {
  if (s.length <= max) return [s];
  const out: string[] = [];
  let rest = s;
  while (rest.length > max) {
    const window = rest.slice(0, max);
    let cut = Math.max(
      window.lastIndexOf(", "),
      window.lastIndexOf("; "),
      window.lastIndexOf(": "),
      window.lastIndexOf(" — "),
    );
    if (cut < max * 0.4) cut = window.lastIndexOf(" ");
    if (cut < 1) cut = max - 1;
    out.push(rest.slice(0, cut + 1).trim());
    rest = rest.slice(cut + 1).trim();
  }
  if (rest) out.push(rest);
  return out;
}
