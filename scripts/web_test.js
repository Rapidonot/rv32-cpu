// web_test.js - drive the web page in a headless browser: boot the operating
// system, type a session at it, and write what the page showed (JSON, to the
// file OUT.json). scripts/web_test.py runs it and judges.
//
// Usage: node scripts/web_test.js PAGE STEPS.json OUT.json
//
// STEPS.json is a list. A step {"click": "#id"} clicks that button of the
// page at once (not waiting for a prompt: the page's buttons wait themselves),
// then waits until the page has typed all the button's commands (rv.busy());
// with "wait": false it does not wait (a click while a program has the
// terminal: the button's commands must not be typed until the shell is back),
// and a later step {"wait": true} is that wait by itself.
// A step {"draw": [[x, y], ...]} draws one stroke with the mouse in the
// page's drawing box (#pad), the points counted from its corner.
// A step {"disabled": "#id"} requires that button to be disabled now.
// A step {"follow": "#id", "to": "file.html"} clicks that link and requires
// the browser to arrive at that file beside the page; the later steps are
// typed at the page arrived at.
// The other steps are strings, each typed as it is (scripts/web_test.py
// has turned the session's notation into bytes). Each is typed the way
// tb/tb_soc.v types under +uart_idle: once the console has shown a prompt
// ('$') or a form feed since the last thing typed, and then nothing for
// QUIET_MS (the whole run within WEB_TIMEOUT_MS, 180 s if not set; the
// report's "times" says when each step was typed). Fails (exit 1) if the page reports an error, or a step or the
// end of the run (RESULT ...) does not come within TIMEOUT_MS.
"use strict";
const { chromium } = require("playwright");
const fs = require("fs");
const path = require("path");

const TIMEOUT_MS = Number(process.env.WEB_TIMEOUT_MS) || 180000;
const QUIET_MS = 400;
const POLL_MS = 50;

const marks = (t) => (t.match(/[$\f]/g) || []).length;

async function main() {
  const [pagePath, stepsPath, outPath] = process.argv.slice(2);
  const steps = JSON.parse(fs.readFileSync(stepsPath, "utf8"));
  const browser = await chromium.launch();
  const page = await browser.newPage();
  const errors = [];
  page.on("pageerror", (e) => errors.push(String(e)));
  const start = Date.now();
  await page.goto("file://" + path.resolve(pagePath));
  let banner = await page.textContent("#what");
  const shown = () => page.evaluate(() => (window.rv ? window.rv.shown() : ""));
  const result = () => page.evaluate(() => (window.rv ? window.rv.result() : null));

  const times = [];   // ms from loading the page to each step's typing, and to the end
  const report = async (ok, error) => {
    times.push(Date.now() - start);
    const out = { ok, error, errors, banner, times,
                  shown: await shown().catch(() => null), result: await result().catch(() => null),
                  pictures: await page.evaluate(() => window.rv.pictures()).catch(() => []),
                  screen: await page.evaluate(() => window.rv.screen()).catch(() => []),
                  status: await page.textContent("#status").catch(() => null),
                  boot: await page.evaluate(() => window.rv.boot()).catch(() => null),
                  bar: await page.evaluate(() => Object.assign({ hidden: document.getElementById("boot").hidden },
                                                               window.rv.bar())).catch(() => null),
                  footer: await page.textContent("footer").catch(() => null),
                  keys: await page.isVisible("#keys").catch(() => null),
                  keys3d: await page.isVisible("#keys3d").catch(() => null),
                  buttons: await page.$$eval("#buttons button", (bs) => bs.map((b) => b.id)).catch(() => []) };
    if (process.env.WEB_SCREENSHOT) await page.screenshot({ path: process.env.WEB_SCREENSHOT, fullPage: true });
    await browser.close();
    fs.writeFileSync(outPath, JSON.stringify(out));     // not stdout: process.exit can cut a pipe short
    process.exit(ok ? 0 : 1);
  };

  let seen = 0;     // marks when the last step was typed
  for (let i = 0; i <= steps.length; i++) {
    if (i < steps.length && typeof steps[i] === "object" && steps[i].follow) {
      // A link of the page to another page of make web (ROADMAP W3, part
      // 4): click it; the browser must arrive at the file named, and the
      // rest of the steps are for the system on that page.
      try {
        await page.click(steps[i].follow, { timeout: 10000 });
        await page.waitForURL((u) => u.pathname.endsWith("/" + steps[i].to), { timeout: 20000 });
        await page.waitForFunction(() => window.rv, null, { timeout: 20000 });
      } catch (e) {
        return report(false, `the link ${steps[i].follow} did not lead to ${steps[i].to} (at ${page.url().split("/").pop()})`);
      }
      banner = await page.textContent("#what");
      seen = 0;
      times.push(Date.now() - start);
      continue;
    }
    if (i < steps.length && typeof steps[i] === "object" && steps[i].disabled) {
      if (!(await page.isDisabled(steps[i].disabled).catch(() => false)))
        return report(false, `the button ${steps[i].disabled} can be clicked at step ${i}, where it must not`);
      times.push(Date.now() - start);
      continue;
    }
    if (i < steps.length && typeof steps[i] === "object" && steps[i].draw) {
      // One stroke with the mouse in the drawing box: down at the first
      // point, one move to each of the others, up.
      const pad = page.locator("#pad");
      await pad.scrollIntoViewIfNeeded();
      const box = await pad.boundingBox();
      if (!box) return report(false, `no drawing box at step ${i}`);
      const pts = steps[i].draw;
      await page.mouse.move(box.x + pts[0][0], box.y + pts[0][1]);
      await page.mouse.down();
      for (const [x, y] of pts.slice(1)) await page.mouse.move(box.x + x, box.y + y, { steps: 1 });
      await page.mouse.up();
      times.push(Date.now() - start);
      continue;
    }
    if (i < steps.length && typeof steps[i] === "object") {
      const sel = steps[i].click;
      if (sel) {
        try {
          await page.click(sel, { timeout: 10000 });
        } catch (e) {
          return report(false, `no button ${sel} to click at step ${i}`);
        }
        if (steps[i].wait === false) { times.push(Date.now() - start); continue; }
      }
      for (;;) {
        if (errors.length) return report(false, "page error");
        if (Date.now() - start > TIMEOUT_MS) return report(false, `timed out in the button of step ${i}`);
        if (await result()) return report(false, `the run ended in the button of step ${i}`);
        if (!(await page.evaluate(() => window.rv.busy()))) break;
        await new Promise((r) => setTimeout(r, POLL_MS));
      }
      seen = await page.evaluate(() => window.rv.typedMarks());
      times.push(Date.now() - start);
      continue;
    }
    // Wait for a new prompt and then silence (or the end of the run).
    let last = null, quietSince = Date.now();
    for (;;) {
      if (errors.length) return report(false, "page error");
      if (Date.now() - start > TIMEOUT_MS) return report(false, `timed out before step ${i}`);
      const t = await shown();
      if (await result()) {
        if (i === steps.length) return report(true, null);
        return report(false, `the run ended before step ${i}`);
      }
      if (t !== last) { last = t; quietSince = Date.now(); }
      if (i < steps.length && marks(t) > seen && Date.now() - quietSince >= QUIET_MS) break;
      await new Promise((r) => setTimeout(r, POLL_MS));
    }
    seen = marks(last);
    times.push(Date.now() - start);
    // Printable text and Enter are typed as key presses on the terminal, so
    // that the page's keyboard handling is tested too (Enter sends a carriage
    // return, which the system's console takes as the newline the testbench
    // types); anything else goes in as bytes.
    const m = /^([\x20-\x7e]*)(\n?)$/.exec(steps[i]);
    if (m) {
      await page.focus("#term");
      if (m[1]) await page.keyboard.type(m[1]);
      if (m[2]) await page.keyboard.press("Enter");
    } else {
      await page.evaluate((s) => window.rv.type(s), steps[i]);
    }
  }
}

main().catch((e) => { console.error(e); process.exit(1); });
