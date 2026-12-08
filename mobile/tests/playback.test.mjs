import { test } from "node:test";
import assert from "node:assert/strict";
import { matchingLines, selectFastest } from "../src/playback.js";

const episode = (number) => ({ episode: `第${number}集`, progress_key: `10:${number}` });
const line = (id, ...numbers) => ({ id, episodes: numbers.map(episode) });

test("matching requires exactly one copy of the requested episode on each line", () => {
  const main = line("main", 1, 2);
  const choices = matchingLines([main, line("missing", 1), line("backup", 2, 3), line("duplicates", 2, 2)], main, 1);
  assert.deepEqual(choices.map(({ line, index }) => [line.id, index]), [["main", 1], ["backup", 0]]);
});

test("chooses the first successful sample, cancels slower jobs and handles a deadline", async () => {
  const main = line("main", 2);
  const choices = matchingLines([main, line("broken", 2), line("fast", 2)], main, 0);
  let cancelled = false;
  const winner = await selectFastest(choices, ({ line }, signal) => {
    if (line.id === "fast") return "https://cdn.example.com/fast.mp4";
    if (line.id === "broken") throw new Error("broken");
    return new Promise((resolve) => signal.addEventListener("abort", () => { cancelled = true; resolve(null); }));
  });
  assert.equal(winner.line.id, "fast");
  assert.ok(cancelled);
  const none = await selectFastest(choices, () => new Promise(() => {}), undefined, 5);
  assert.equal(none, null);
});
