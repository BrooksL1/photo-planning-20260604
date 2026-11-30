// Splits pasted text into speakable units, one per sentence, so the skip
// buttons can move by "sentences". Lines and paragraphs always end a unit (so
// headings and list items count as one each), tiny fragments like "Dr." or
// "Yes." are joined to the next sentence, and oversized sentences are broken at
// commas, then at spaces, to keep the first audio fast and stay inside
// Kokoro's input limit.
const MIN_UNIT = 24;

export function splitText(input: string, max = 240): string[] {
  const text = input.replace(/\r\n?/g, "\n").replace(/[ \t]+/g, " ").trim();
  if (!text) return [];

  const units: string[] = [];
  for (const para of text.split("\n")) {
    const p = para.trim();
    if (!p) continue;
    const found = p.match(/[^.!?…]+(?:[.!?…]+["'”’)\]]*|$)\s*/g) ?? [p];
    let carry = "";
    for (const raw of found) {
      const s = raw.trim();
      if (!s) continue;
      const joined = carry ? `${carry} ${s}` : s;
      if (joined.length < MIN_UNIT) {
        carry = joined;
        continue;
      }
      carry = "";
      units.push(...breakLong(joined, max));
    }
    if (carry) units.push(carry);
  }
  return units;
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
