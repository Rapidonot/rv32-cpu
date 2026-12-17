// web_race_live.js - the page's race as a person plays it (ROADMAP G2d), in
// a headless browser. scripts/web_test.py runs it and judges what it writes.
//
// Usage: node scripts/web_race_live.js PAGE OUT.json [HOLD_MS]
//
// Not a typed session: the race runs by itself, so nothing here waits for
// a picture before a key. What is done, with the keyboard (key down, key
// up), and what is written for each step:
//
//   grid    the button "Race in 3D" is clicked; the program asks to be told
//           when a key is let go (rv.keysUp()); for GRID_MS no key: the
//           pictures taken before and after.
//   tap     w down and up again, then no key at all until RUN_PICTURES more
//           pictures have come (or RUN_MS have passed).
//   hold    the up arrow held down for HOLD_MS (two minutes if not given):
//           the pictures, how often the page drew its screen and in how
//           many of those the screen was not the picture at the last form
//           feed (rv.rows()), and what the console showed since the command.
//   again   r: the pictures taken in the AGAIN_MS after the grid's picture.
//   leave   q, then the shell's prompt; exit, and the run's result.
"use strict";
const { chromium } = require("playwright");
const fs = require("fs");
const path = require("path");

const GRID_MS = 3000, RUN_PICTURES = 40, RUN_MS = 90000, AGAIN_MS = 3000;
const TIMEOUT_MS = Number(process.env.WEB_TIMEOUT_MS) || 420000;

async function main() {
  const [pagePath, outPath, holdArg] = process.argv.slice(2);
  const HOLD_MS = Number(holdArg) || 120000;
  const browser = await chromium.launch();
  const page = await browser.newPage();
  const errors = [];
  page.on("pageerror", (e) => errors.push(String(e)));
  const start = Date.now();
  const out = { ok: false, error: null, errors, hold_ms: HOLD_MS };
  const finish = async (error) => {
    out.error = error;
    out.ok = !error;
    out.ms = Date.now() - start;
    out.shown = await page.evaluate(() => window.rv.shown()).catch(() => null);
    out.result = await page.evaluate(() => window.rv.result()).catch(() => null);
    out.status = await page.textContent("#status").catch(() => null);
    if (process.env.WEB_SCREENSHOT) await page.screenshot({ path: process.env.WEB_SCREENSHOT, fullPage: true });
    await browser.close();
    fs.writeFileSync(outPath, JSON.stringify(out));
    process.exit(error ? 1 : 0);
  };
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const pictures = () => page.evaluate(() => window.rv.pictures().length);
  const shown = () => page.evaluate(() => window.rv.shown());
  const until = async (what, f, ms) => {
    const end = Math.min(Date.now() + ms, start + TIMEOUT_MS);
    for (;;) {
      if (errors.length) await finish("page error");
      if (await page.evaluate(() => window.rv.result())) await finish(`the run ended while waiting for ${what}`);
      if (await f()) return true;
      if (Date.now() > end) return false;
      await sleep(50);
    }
  };

  await page.goto("file://" + path.resolve(pagePath));
  await page.waitForFunction(() => window.rv, null, { timeout: 20000 });
  if (!(await until("the first prompt", async () => (await shown()).endsWith("$ "), 180000)))
    await finish("the system did not boot");

  // grid
  await page.click("#b-race");
  if (!(await until("the grid's picture", async () => (await page.evaluate(() => window.rv.keysUp())) && (await pictures()) >= 1, 60000)))
    await finish("the race did not begin: no picture, or the program did not ask for the keys' letting go");
  out.keys3d = await page.isVisible("#keys3d");
  const at = (await shown()).lastIndexOf("racer3d");
  const g0 = await pictures();
  await sleep(GRID_MS);
  out.grid = { before: g0, after: await pictures() };

  // tap
  await page.focus("#term");
  await page.keyboard.down("w");
  await sleep(100);
  await page.keyboard.up("w");
  const t0 = await pictures(), tapAt = Date.now();
  await until("the race to run by itself", async () => (await pictures()) >= t0 + RUN_PICTURES, RUN_MS);
  out.tap = { before: t0, after: await pictures(), ms: Date.now() - tapAt };

  // hold
  const r0 = await page.evaluate(() => window.rv.rows()), h0 = await pictures();
  await page.keyboard.down("ArrowUp");
  const ended = !(await until("the two minutes of gas", async () => false, HOLD_MS)) ? null : "?";
  await page.keyboard.up("ArrowUp");
  const r1 = await page.evaluate(() => window.rv.rows());
  out.hold = { pictures: (await pictures()) - h0, draws: r1.draws - r0.draws, unlike: r1.unlike - r0.unlike, ended,
               since: (await shown()).slice(at), up: await page.evaluate(() => window.rv.keysUp()) };

  // again: r, the grid's picture, and then nothing moves
  await sleep(500);
  const a0 = await pictures();
  await page.keyboard.press("r");
  await until("the grid after r", async () => (await pictures()) > a0, 20000);
  await sleep(1000);                            // a picture that was being drawn when r came
  const a1 = await pictures();
  await sleep(AGAIN_MS);
  out.again = { before: a1, after: await pictures(), came: a1 - a0 };

  // leave
  const marks = ((await shown()).match(/\$ /g) || []).length;
  await page.keyboard.press("q");
  if (!(await until("the shell's prompt after q", async () => (((await shown()).match(/\$ /g) || []).length > marks), 30000)))
    await finish("q did not bring the shell's prompt back");
  out.after = (await shown()).slice(at);
  out.up_after = await page.evaluate(() => window.rv.keysUp());
  await sleep(600);
  await page.keyboard.type("exit");
  await page.keyboard.press("Enter");
  let done = false;
  for (const end = Date.now() + 30000; Date.now() < end && !done; await sleep(50))
    done = !!(await page.evaluate(() => window.rv.result()));
  await finish(done ? null : "the run did not end after exit");
}

main().catch((e) => { console.error(e); process.exit(1); });
