import { test } from "node:test";
import { strict as assert } from "node:assert";
import { createRequire } from "node:module";
import load from "./tsLoader.cjs";
const require = createRequire(import.meta.url);
const { splitText } = load(require.resolve("../app/text-to-speech/chunk.ts"));

test("empty input yields no chunks", () => {
  assert.deepEqual(splitText("  \n\n "), []);
});

test("each sentence is its own unit, and tiny fragments join the next one", () => {
  assert.deepEqual(
    splitText("This is the first sentence. This is the second sentence! And a third, longer one?"),
    ["This is the first sentence.", "This is the second sentence!", "And a third, longer one?"],
  );
  assert.deepEqual(splitText("Dr. Smith went straight home. He slept soundly all night."), [
    "Dr. Smith went straight home.",
    "He slept soundly all night.",
  ]);
  assert.deepEqual(splitText("One. Two! Three?"), ["One. Two! Three?"]);
});

test("lines and paragraphs always end a unit", () => {
  assert.deepEqual(splitText("First para is here.\n\nSecond para is here."), ["First para is here.", "Second para is here."]);
  assert.deepEqual(splitText("A heading without a period\n- first list item here\n- second list item here"), [
    "A heading without a period",
    "- first list item here",
    "- second list item here",
  ]);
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
