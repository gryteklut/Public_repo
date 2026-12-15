#!/usr/bin/env node
/**
 * Headless smoke test for gui/index.html logic (no browser required).
 * Extracts the inline script, evaluates core helpers via a tiny DOM shim,
 * and asserts export/validation behaviour.
 */
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const htmlPath = path.join(__dirname, 'index.html');
const html = fs.readFileSync(htmlPath, 'utf8');
const match = html.match(/<script>\s*([\s\S]*?)\s*<\/script>\s*<\/body>/i);
if (!match) {
  console.error('FAIL: could not extract inline script from index.html');
  process.exit(1);
}

const store = new Map();
function makeEl(tag = 'div') {
  const attrs = {};
  const listeners = {};
  const el = {
    tagName: String(tag).toUpperCase(),
    style: {},
    classList: {
      _set: new Set(),
      add(c) { this._set.add(c); },
      remove(c) { this._set.delete(c); },
      toggle(c, force) {
        if (force === true) this._set.add(c);
        else if (force === false) this._set.delete(c);
        else if (this._set.has(c)) this._set.delete(c); else this._set.add(c);
      },
      contains(c) { return this._set.has(c); },
    },
    children: [],
    value: '',
    checked: false,
    textContent: '',
    innerHTML: '',
    files: null,
    getAttribute(name) { return attrs[name] ?? null; },
    setAttribute(name, value) { attrs[name] = String(value); },
    addEventListener(type, fn) {
      (listeners[type] ||= []).push(fn);
    },
    appendChild(child) { this.children.push(child); return child; },
    remove() {},
    click() {},
    querySelectorAll() { return []; },
    querySelector() { return null; },
  };
  return el;
}

const documentStub = {
  getElementById(id) {
    if (!store.has(id)) store.set(id, makeEl('input'));
    return store.get(id);
  },
  querySelectorAll(sel) {
    if (sel === 'input[name="updateMode"]') {
      const all = makeEl('input'); all.value = 'all'; all.checked = true;
      const selected = makeEl('input'); selected.value = 'selected'; selected.checked = false;
      store.set('__radio_all', all);
      store.set('__radio_selected', selected);
      return [all, selected];
    }
    if (sel === '.tabs button') return [];
    return [];
  },
  querySelector(sel) {
    if (sel === 'input[name="updateMode"]:checked') {
      return store.get('__radio_all') || { value: 'all', checked: true };
    }
    return null;
  },
  createElement: makeEl,
  body: { appendChild() {}, removeChild() {} },
};

const context = {
  window: {},
  document: documentStub,
  console,
  Blob: class { constructor(parts) { this.parts = parts; } },
  URL: { createObjectURL() { return 'blob:test'; }, revokeObjectURL() {} },
  alert() {},
  setTimeout,
  JSON,
  String,
  Array,
  Object,
  Math,
  parseInt,
  Number,
};
context.window = context;
context.WingetPatchingGui = undefined;

vm.createContext(context);
try {
  vm.runInContext(match[1], context, { filename: 'index.html' });
} catch (err) {
  console.error('FAIL: script evaluation error:', err);
  process.exit(1);
}

const api = context.window.WingetPatchingGui || context.WingetPatchingGui;
if (!api) {
  console.error('FAIL: WingetPatchingGui not exported');
  process.exit(1);
}

const failures = [];
function assert(cond, msg) {
  if (!cond) failures.push(msg);
}

const cfg = api.defaultConfig('pilot');
assert(cfg.updateMode === 'all', 'default updateMode should be all');
assert(Array.isArray(cfg.removeApps) && cfg.removeApps.includes('Mozilla.Firefox'), 'default removeApps includes Firefox');
assert(cfg.removalNotify && cfg.removalNotify.title === '{AppName}', 'default removalNotify title is {AppName}');
assert(cfg.removalNotify.messageBefore === 'Being removed from your computer', 'default removalNotify body');
assert(!/by IT/i.test(cfg.removalNotify.messageBefore || ''), 'default body must not contain by IT');

const normalized = api.normalizeConfig({
  schemaVersion: 1,
  configVersion: 1,
  paused: false,
  excludedApps: [],
  mode: 'allowlist',
  includedApps: ['A.B'],
});
assert(normalized.updateMode === 'selected', 'mode=allowlist maps to updateMode=selected');

const ring = {
  id: 'pilot',
  name: 'Pilot',
  config: api.normalizeConfig({
    schemaVersion: 1,
    configVersion: 5,
    paused: false,
    excludedApps: [],
    updateMode: 'all',
    includedApps: [],
    removeApps: ['Mozilla.Firefox'],
    seriesMaps: [{ fromId: 'DominikReichl.KeePass', toId: 'DominikReichl.KeePass.Classic', whenMajor: 1 }],
    schedule: { weekday: 'Sunday', localTime: '11:00:00', randomDelayMax: '02:00:00', atLogon: true },
  }),
  removal: {
    schemaVersion: 1,
    description: 't',
    apps: [
      { id: 'Mozilla.Firefox', displayNameMatch: 'Mozilla Firefox', scope: 'machine', killProcesses: ['firefox'] },
      { id: '7zip.7zip', displayNameMatch: '7-Zip', scope: 'machine', killProcesses: ['7z'] },
    ],
  },
};

const errs = api.validateRing(ring);
assert(errs.length === 0, 'valid ring should have no errors: ' + errs.join('; '));

const bad = {
  id: 'x',
  name: 'X',
  config: api.normalizeConfig({
    schemaVersion: 1,
    configVersion: 1,
    paused: false,
    excludedApps: [],
    updateMode: 'selected',
    includedApps: [],
  }),
  removal: { schemaVersion: 1, apps: [] },
};
const badErrs = api.validateRing(bad);
assert(badErrs.some((e) => /includedApps/i.test(e)), 'selected without apps must fail');

const exported = api.buildExportConfig(ring);
assert(exported.ring === 'pilot', 'export ring');
assert(exported.updateMode === 'all', 'export updateMode');
assert(Array.isArray(exported.removeApps), 'export removeApps');
assert(exported.removalNotify && exported.removalNotify.title === '{AppName}', 'export includes removalNotify');

const removal = api.buildExportRemoval(ring);
assert(removal.apps.length === 2, 'export removal apps');
assert(removal.apps[0].id === 'Mozilla.Firefox', 'firefox first');
assert(removal.apps[0].notify === true, 'export removal notify default true');
assert(removal.apps[0].notificationMessage === 'Being removed from your computer', 'export removal body default');

const script = api.buildRmmScript(ring);
assert(/Install-WingetPatching/i.test(script), 'RMM script mentions Install');
assert(/ConfigUrl/i.test(script), 'RMM script has ConfigUrl');
assert(api.slugify('Pilot Ring') === 'pilot-ring', 'slugify');

if (failures.length) {
  console.error('FAIL:\n- ' + failures.join('\n- '));
  process.exit(1);
}
console.log('GUI logic OK (' + [
  'defaultConfig',
  'normalizeConfig',
  'validateRing',
  'buildExportConfig',
  'buildExportRemoval',
  'buildRmmScript',
  'slugify',
].join(', ') + ')');
