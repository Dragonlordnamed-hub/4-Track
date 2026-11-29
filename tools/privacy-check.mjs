// Privacy guard for this PUBLIC repository. It fails (exit 1) if anything could identify the owner.
// Run before every commit and push:  node tools/privacy-check.mjs
// GitHub runs it on every push and pull request (.github/workflows/privacy.yml).
//
// It never stores the owner's details themselves: only SHA-256 fingerprints of long, unguessable
// values (full email address, account and project IDs). Names are not fingerprinted (a short name
// could be guessed back from its hash); the rules below on emails, links and authors catch them instead.
import { execSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';

const FINGERPRINTS = new Set([
  '28c726f1d5b8d0b4739977a32f503d36d0cfb4c2c98dd76fb62179b503396209',
  '690b244b792112705bcd250aec5ae82238bdc7126062989c20ca203cce4e5707',
  'cec0cae8d44c189cf86521d28664053db39433585ebe58a790ab75f0db17f527',
]);
// The only email addresses allowed anywhere (files, commit authors, commit messages).
const OK_EMAIL = /^(noreply@anthropic\.com|noreply@github\.com|[\w.+-]+@users\.noreply\.github\.com)$/i;
// The only web addresses allowed. Anything else (a personal site, a deployed address, a chat link) fails.
const OK_URL = /^https:\/\/(fonts\.googleapis\.com|fonts\.gstatic\.com|www\.w3\.org|developer\.apple\.com|github\.com\/(actions|apple)\b|apple\.com)(\/|$|[?#])/i;
const SECRET = /(sk-[A-Za-z0-9_-]{20,}|sk-ant-|ghp_[A-Za-z0-9]{20,}|github_pat_|gho_|AKIA[0-9A-Z]{16}|xox[abposr]-|-----BEGIN [A-Z ]*PRIVATE KEY|eyJ[A-Za-z0-9_-]{15,}\.[A-Za-z0-9_-]{10,}\.|AIza[0-9A-Za-z_-]{30,})/;
const LONG_ID = /\b[0-9a-f]{24,}\b/i;           // account IDs, tokens, keys
const SECRET_VALUE = /(api[_-]?key|secret|password|passwd|token|auth)["']?\s*[:=]\s*["'][^"'\s]{6,}|bearer\s+[A-Za-z0-9._-]{12,}/i;   // a value, not just the word
const EMAIL = /[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/g;
const URL_RE = /https?:\/\/[^\s"'`)<>\]]+/g;
const PNG_OK = new Set(['IHDR', 'IDAT', 'IEND', 'PLTE', 'tRNS', 'sRGB', 'gAMA', 'pHYs', 'cHRM', 'sBIT', 'bKGD']);
const SELF = 'tools/privacy-check.mjs';

const problems = [];
const say = (where, what) => problems.push(`${where}: ${what}`);
const fp = s => createHash('sha256').update(s.toLowerCase()).digest('hex');

function checkText(where, text, { self = false } = {}) {
  for (const m of text.match(EMAIL) || []) if (!OK_EMAIL.test(m)) say(where, `email address "${m.replace(/^(.).*@/, '$1…@')}"`);
  for (const m of text.match(URL_RE) || []) if (!OK_URL.test(m.replace(/[.,;:]+$/, ''))) say(where, `web address not on the allowed list: ${m.slice(0, 60)}`);
  if (!self) {                                    // this file holds the patterns themselves
    if (SECRET.test(text)) say(where, 'something that looks like a key or token');
    if (LONG_ID.test(text)) say(where, 'a long ID (looks like an account ID, token or key)');
    if (SECRET_VALUE.test(text)) say(where, 'a password, key or token value');
  }
  for (const tok of text.split(/[^A-Za-z0-9@._+-]+/)) {
    if (tok.length < 8) continue;
    if (FINGERPRINTS.has(fp(tok)) || FINGERPRINTS.has(fp(tok.replace(/[._-]+$/, '')))) say(where, 'one of the owner\'s private details');
  }
}

function checkPng(where, buf) {
  let i = 8;
  while (i + 8 <= buf.length) {
    const n = buf.readUInt32BE(i), type = buf.toString('latin1', i + 4, i + 8);
    if (!PNG_OK.has(type)) say(where, `image carries "${type}" metadata (could hold camera, place or author)`);
    i += 12 + n;
  }
}

// 1. every file in the repo (and anything staged for the next commit)
const files = execSync('git ls-files -z --cached --others --exclude-standard', { encoding: 'utf8' }).split('\0').filter(Boolean);
for (const f of files) {
  let buf; try { buf = readFileSync(f); } catch { continue; }
  if (/\.png$/i.test(f)) { checkPng(f, buf); continue; }
  if (/\.(jpe?g|heic|gif|webp|tiff?|mov|mp4|m4a|wav|caf|mp3|aiff?|pdf|zip|ipa|xcarchive)$/i.test(f)) { say(f, 'media or binary file: photos, recordings and documents can identify you, keep them out of this repo'); continue; }
  if (buf.includes(0)) { say(f, 'unknown binary file'); continue; }
  checkText(f, buf.toString('utf8'), { self: f === SELF });
}

// 2. every commit: author, committer and message
let log = '';
try { log = execSync('git log --format=%H%x00%an%x00%ae%x00%cn%x00%ce%x00%B%x01', { encoding: 'utf8', maxBuffer: 64 << 20 }); } catch { /* no commits yet */ }
for (const entry of log.split('\x01')) {
  const [hash, an, ae, cn, ce, body] = entry.replace(/^\s+/, '').split('\0');
  if (!hash) continue;
  const where = `commit ${hash.slice(0, 7)}`;
  for (const e of [ae, ce]) if (e && !OK_EMAIL.test(e)) say(where, `signed with a real email address "${e.replace(/^(.).*@/, '$1…@')}" (use noreply)`);
  checkText(where, `${an} ${cn} ${body || ''}`);
}

if (problems.length) {
  console.error('PRIVACY CHECK FAILED. This repository is public. Remove these before committing or pushing:\n');
  for (const p of problems) console.error('  - ' + p);
  process.exit(1);
}
console.log(`Privacy check passed: ${files.length} files and all commits are clean.`);
