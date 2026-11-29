import { test } from "node:test";
import { strict as assert } from "node:assert";
import { createRequire } from "node:module";
import load from "./tsLoader.cjs";
const require = createRequire(import.meta.url);
const { splitText } = load(require.resolve("../app/text-to-speech/chunk.ts"));

test("empty input yields no chunks", () => {
  assert.deepEqual(splitText("  \n\n "), []);
});

test("short sentences are packed together up to the limit", () => {
  assert.deepEqual(splitText("One. Two! Three?", 240), ["One. Two! Three?"]);
  assert.deepEqual(splitText("Alpha beta. Gamma delta.", 15), ["Alpha beta.", "Gamma delta."]);
});

test("paragraph breaks always end a chunk", () => {
  assert.deepEqual(splitText("First para.\n\nSecond para."), ["First para.", "Second para."]);
});

test("long sentences break at commas then spaces and respect the limit", () => {
  const long = "word, ".repeat(120).trim();
  const chunks = splitText(long, 100);
  assert.ok(chunks.length > 5);
  for (const c of chunks) assert.ok(c.length <= 100, c.length);
  assert.equal(chunks.join(" ").replace(/\s+/g, " "), long.replace(/\s+/g, " "));
  const noSpaces = splitText("x".repeat(500), 100);
  for (const c of noSpaces) assert.ok(c.length <= 100);
  assert.equal(noSpaces.join(""), "x".repeat(500));
});

test("text without terminal punctuation is kept", () => {
  assert.deepEqual(splitText("No ending here"), ["No ending here"]);
});
