#!/usr/bin/env node
// Copyright 2026 Carnegie Mellon University. All Rights Reserved.
// Released under a MIT (SEI)-style license. See LICENSE.md in the project root for license information.
//
// Take a docs guide's screenshots in one run, from a spec file, so a capturer agent doesn't drive the
// browser one click at a time. Logs in through Keycloak once, then for each shot: opens the URL, runs
// its steps, waits for the page to settle, and screenshots the page or one element.
//
// Usage: node capture.mjs <spec.json> [--only name1,name2]
//
// Spec:
// {
//   "baseUrl": "http://localhost:4721",          // the UI
//   "outDir": "/tmp/update-docs/cite/img",
//   "username": "admin", "password": "admin",     // optional, these are the defaults
//   "viewport": { "width": 1920, "height": 1080 }, // optional default
//   "colorScheme": "light",                        // optional: light | dark. Sets only the browser's
//                                                  // prefers-color-scheme. Crucible UIs take their theme
//                                                  // from the user's setting, so switch it with a step.
//   "signIn": "role=button[name='Login']",         // optional: what to click to start sign-in, for apps
//                                                  // that don't redirect to Keycloak on load
//   "hide": ["text=/UI \\d+\\.\\d+\\.\\d+/"],      // optional: elements hidden in every shot (dev-only text)
//   "shots": [
//     {
//       "name": "AddEvaluation-v6.png",
//       "url": "/admin",                           // relative to baseUrl, or absolute
//       "steps": [                                 // optional, run in order
//         { "click": "role=button[name='Evaluations']" },
//         { "click": "role=button[name='Add Evaluation']" },
//         { "fill": "role=textbox[name='Description']", "value": "Ransomware tabletop" },
//         { "press": "Escape" },
//         { "wait": "mat-dialog-container" },        // selector to wait for
//         { "waitMs": 500 },
//         { "eval": "document.querySelector('.x')?.remove()" }
//       ],
//       "element": "mat-dialog-container",        // optional: crop to this element
//       "viewport": { "height": 1300 },            // optional per-shot override
//       "fullPage": false                          // optional
//     }
//   ]
// }
// Selectors are Playwright selectors: CSS, "text=...", or "role=button[name='Save']".
//
// Prints one JSON line per shot ({name, ok, file | error, url}) and exits 1 if any shot failed. A failed
// shot also saves <name>.error.png with what the page showed, so the agent can see why.

import { createRequire } from 'node:module';
import { readFileSync, mkdirSync } from 'node:fs';
import path from 'node:path';

const require = createRequire(path.join(process.env.PLAYWRIGHT_DIR || '/mnt/data/crucible/crucible-tests', 'package.json'));
const { chromium } = require('playwright');

const args = process.argv.slice(2);
if (!args[0]) { console.error('usage: node capture.mjs <spec.json> [--only name1,name2]'); process.exit(2); }
const spec = JSON.parse(readFileSync(args[0], 'utf8'));
const onlyIdx = args.indexOf('--only');
if (onlyIdx >= 0 && !args[onlyIdx + 1]) { console.error('usage: node capture.mjs <spec.json> [--only name1,name2]'); process.exit(2); }
const only = onlyIdx >= 0 ? new Set(args[onlyIdx + 1].split(',')) : null;
if (only) {
  const unknown = [...only].filter(n => !(spec.shots || []).some(s => s.name === n));
  if (unknown.length) { console.error(`--only names shots the spec doesn't have: ${unknown.join(', ')}`); process.exit(2); }
}
const base = spec.baseUrl.replace(/\/$/, '');
const outDir = spec.outDir || path.dirname(path.resolve(args[0]));
mkdirSync(outDir, { recursive: true });
const defaultViewport = { width: 1920, height: 1080, ...(spec.viewport || {}) };

const browser = await chromium.launch();
const context = await browser.newContext({
  viewport: defaultViewport, colorScheme: spec.colorScheme || 'light', ignoreHTTPSErrors: true,
});
const page = await context.newPage();

// Loading indicators only: a determinate progress bar ("Answered 3 of 5") is content, not loading.
const LOADING = 'mat-spinner, mat-progress-spinner[mode=indeterminate], mat-progress-bar[mode=indeterminate], mat-progress-bar[mode=query], .loading';
let unsettled = false; // a loading indicator was still visible after the last wait
async function settle() {
  await page.waitForLoadState('networkidle', { timeout: 15000 }).catch(() => {});
  // Wait until no loading indicator is visible, checking every match, not just the first.
  unsettled = false;
  await page.waitForFunction(sel => ![...document.querySelectorAll(sel)].some(e => e.checkVisibility()),
    LOADING, { timeout: 10000 }).catch(() => { unsettled = true; });
  await page.waitForTimeout(300);
}

const onKeycloak = () => page.url().includes('/realms/');

async function login() {
  await page.goto(base, { waitUntil: 'domcontentloaded' });
  // The app redirects to Keycloak from script after it loads, so the first URL proves nothing.
  await page.waitForURL(/\/realms\//, { timeout: 15000 }).catch(() => {});
  if (!onKeycloak() && spec.signIn) {
    await page.locator(spec.signIn).first().click({ timeout: 10000 });
    await page.waitForURL(/\/realms\//, { timeout: 15000 });
  }
  if (!onKeycloak()) {
    // Some apps (Gameboard, TopoMojo) only sign in when asked. Without "signIn" the shots may show
    // the signed-out app, so say so; the capturer checks every image anyway.
    console.log(JSON.stringify({ login: 'no-redirect', note: 'never reached Keycloak; set "signIn" if the app needs it', url: page.url() }));
  }
  if (onKeycloak()) {
    await page.fill('#username', spec.username || 'admin');
    await page.fill('#password', spec.password || 'admin');
    await page.click('#kc-login');
    await page.waitForURL(u => u.href.startsWith(base) && !u.href.includes('auth-callback'), { timeout: 30000 });
  }
  await settle();
  if (onKeycloak()) throw new Error(`still on the Keycloak login page after logging in: ${page.url()}`);
}

try {
  await login();
} catch (e) {
  console.log(JSON.stringify({ login: false, error: String(e.message).split('\n')[0], url: page.url() }));
  await browser.close();
  process.exit(1);
}
let failed = 0;
for (const shot of spec.shots) {
  if (only && !only.has(shot.name)) continue;
  const file = path.join(outDir, shot.name);
  try {
    await page.setViewportSize({ ...defaultViewport, ...(shot.viewport || {}) });
    const url = /^https?:/.test(shot.url) ? shot.url : base + (shot.url.startsWith('/') ? '' : '/') + shot.url;
    await page.goto(url, { waitUntil: 'domcontentloaded' });
    await settle();
    if (onKeycloak()) { await login(); await page.goto(url, { waitUntil: 'domcontentloaded' }); await settle(); }
    if (onKeycloak()) throw new Error('redirected to the Keycloak login page');
    for (const s of shot.steps || []) {
      const actions = Object.keys(s).filter(k => ['click', 'fill', 'press', 'wait', 'waitMs', 'eval'].includes(k));
      const extra = Object.keys(s).filter(k => !actions.includes(k) && !(k === 'value' && 'fill' in s));
      const v = s[actions[0]];
      const valid = (actions[0] === 'waitMs' ? Number.isFinite(v) && v >= 0 : typeof v === 'string' && v.trim() !== '') &&
        (actions[0] !== 'fill' || typeof s.value === 'string');
      if (actions.length !== 1 || extra.length || !valid) throw new Error(`bad step ${JSON.stringify(s)}: use exactly one of click, fill (with value), press, wait, waitMs or eval, with a non-empty value`);
      switch (actions[0]) {
        case 'click': await page.locator(v).first().click({ timeout: 10000 }); break;
        case 'fill': await page.locator(v).first().fill(s.value, { timeout: 10000 }); break;
        case 'press': await page.keyboard.press(v); break;
        case 'wait': await page.locator(v).first().waitFor({ timeout: 15000 }); break;
        case 'waitMs': await page.waitForTimeout(v); break;
        case 'eval': { // page.evaluate has no timeout of its own; a promise that never settles would hang the batch
          let timer;
          await Promise.race([page.evaluate(v), new Promise((_, rej) => { timer = setTimeout(() => rej(new Error('eval step timed out after 15s')), 15000); })])
            .finally(() => clearTimeout(timer));
          break;
        }
      }
      await settle();
    }
    for (const h of spec.hide || []) {
      await page.locator(h).evaluateAll(els => els.forEach(e => { e.style.visibility = 'hidden'; })).catch(() => {});
    }
    if (onKeycloak()) throw new Error('on the Keycloak login page, not the app');
    if (shot.element) await page.locator(shot.element).first().screenshot({ path: file, timeout: 10000 });
    else await page.screenshot({ path: file, fullPage: !!shot.fullPage });
    console.log(JSON.stringify({ name: shot.name, ok: true, file, url: page.url(), ...(unsettled ? { warning: 'a loading indicator was still visible; check the image' } : {}) }));
  } catch (e) {
    failed++;
    await page.screenshot({ path: file.replace(/(\.[^./]+)?$/, '.error.png') }).catch(() => {});
    console.log(JSON.stringify({ name: shot.name, ok: false, error: String(e.message).split('\n')[0], url: page.url() }));
  }
}
await browser.close();
process.exit(failed ? 1 : 0);
