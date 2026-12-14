// Runs jfplay.user.js against small fakes of the Jellyfin web client pieces it touches.
// No browser, no Jellyfin server, no player:  node tests/test-userscript.mjs
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert/strict';

const source = readFileSync(process.argv[2] ?? new URL('../jfplay.user.js', import.meta.url), 'utf8');
const results = [];
const check = (name, fn) => { try { fn(); results.push(['PASS', name]); } catch (e) { results.push(['FAIL', name + ': ' + e.message]); } };

// --- fakes -----------------------------------------------------------------
class FakeXHR {
  open(method, url) { this.url = url; }
  get responseText() { return this._body; }
}
const nav = [];
const timers = [];
let timerSeq = 0;
const window = {
  location: { set href(v) { nav.push(v); }, get href() { return 'http://localhost:8096/web/index.html'; } },
};
const sandbox = {
  window, XMLHttpRequest: FakeXHR, console: { info() {}, warn() {}, log() {} },
  setTimeout: (fn, ms = 0) => { const id = ++timerSeq; timers.push({ id, fn, ms }); return id; },
  clearTimeout: (id) => { const i = timers.findIndex((t) => t.id === id); if (i >= 0) timers.splice(i, 1); },
  TextEncoder, Date, Promise, JSON, Object, Array, String, Math, Set, Error,
};
window.XMLHttpRequest = FakeXHR;
vm.createContext(sandbox);
vm.runInContext(source, sandbox);
// Runs the pending timers whose delay is at most maxMs, shortest delay first, like a real clock would.
const runTimers = async (maxMs = Infinity) => {
  for (;;) {
    const due = timers.filter((t) => t.ms <= maxMs).sort((a, b) => a.ms - b.ms || a.id - b.id)[0];
    if (!due) return;
    timers.splice(timers.indexOf(due), 1);
    due.fn();
    await new Promise((r) => setImmediate(r));
  }
};

// --- 1. config.json gets the plugin -------------------------------------------
check('config.json gains the plugin name', () => {
  const x = new FakeXHR(); x.open('GET', 'config.json'); x._body = JSON.stringify({ plugins: ['htmlVideoPlayer/plugin'] });
  assert.deepEqual(JSON.parse(x.responseText).plugins, ['htmlVideoPlayer/plugin', 'jfplayPlayer']);
});
check('other requests untouched', () => {
  const x = new FakeXHR(); x.open('GET', 'Users/abc/Items'); x._body = '{"plugins":[]}';
  assert.equal(x.responseText, '{"plugins":[]}');
});
check('non-JSON config left alone', () => {
  const x = new FakeXHR(); x.open('GET', '/web/config.json?x=1'); x._body = 'not json';
  assert.equal(x.responseText, 'not json');
});

// --- 2. plugin loads like pluginManager.loadPlugin does ------------------------
const calls = [];
class BaseApi { reportPlaybackStart(i) { calls.push(['start', i.PlaySessionId]); return Promise.resolve('sent'); }
  reportPlaybackStopped(i) { calls.push(['stopped', i.PlaySessionId]); return Promise.resolve('sent'); } }
class Api extends BaseApi { reportPlaybackProgress(i) { calls.push(['progress', i.PlaySessionId]); return Promise.resolve('sent'); }
  reportPlaybackStart(i) { return super.reportPlaybackStart(i); } }
const api = new Api();
window.ApiClient = api;

const listeners = {};
const events = {
  on(obj, name, fn) { (listeners[name] ||= []).push(fn); },
  trigger(obj, name, args) { (listeners[name] || []).forEach((fn) => fn.call(obj, {}, ...(args || []))); },
};
let stopCalls = 0;
const toasts = [];
const playbackManager = { stop(player) { stopCalls++; return player.stop(true, true); } };

let player;
await (async () => {
  const factory = await window.jfplayPlayer;
  assert.equal(typeof factory, 'function');
  const Cls = await factory();
  player = new Cls({ events, playbackManager, toast: (t) => toasts.push(t), ServerConnections: { getApiClient: () => api } });
})();
check('player contract', () => {
  assert.equal(player.type, 'mediaplayer'); assert.ok(player.priority < 1); assert.equal(player.isLocalPlayer, true);
  assert.equal(player.canPlayMediaType('Video'), true); assert.equal(player.canPlayMediaType('Audio'), false);
  assert.equal(player.canPlayItem({ Type: 'Movie' }, { fullscreen: true }), true);
  assert.equal(player.canPlayItem({ Type: 'Episode' }, {}), true);
  assert.equal(player.canPlayItem({ Type: 'Trailer' }, {}), false);
  assert.equal(player.canPlayItem({ Type: 'TvChannel' }, {}), false);
  assert.equal(player.canPlayItem({ Type: 'Movie' }, { fullscreen: false }), false, 'theme video');
});

// --- 3. a play -----------------------------------------------------------------
const path = 'D:\\Videos\\Un été à la mer (1998)\\Un été à la mer (1998).mkv';
await player.play({ item: { Id: 'i1', ServerId: 's' }, mediaSource: { Protocol: 'File', Path: path }, url: 'http://x/stream', playerStartPositionTicks: 12345670000 });
const session = player.playSessionId();
check('session id is marked', () => assert.ok(session.startsWith('jfplay-')));
const r1 = await api.reportPlaybackStart({ PlaySessionId: session, ItemId: 'i1' });
const r2 = await api.reportPlaybackProgress({ PlaySessionId: session, ItemId: 'i1' });
const r3 = await api.reportPlaybackStopped({ PlaySessionId: session, ItemId: 'i1' });
const r4 = await api.reportPlaybackStart({ PlaySessionId: 'browser-123', ItemId: 'i2' });
check('our start/progress/stopped never reach the API', () => assert.deepEqual(calls.filter((c) => c[1] === session), []));
check('other sessions still report', () => { assert.deepEqual(calls, [['start', 'browser-123']]); assert.equal(r4, 'sent'); assert.equal(r1, undefined); });
check('nothing launched before playbackstart', () => assert.deepEqual(nav, []));

events.trigger(player, 'playbackstart', [{}]);
await runTimers(0);
check('launches on playbackstart, before the 3 s fallback', () => assert.equal(nav.length, 1));
check('fallback timer cancelled after the launch', () => assert.equal(timers.length, 0));
check('stops itself via playbackManager.stop', () => assert.equal(stopCalls, 1));
check('src cleared after stop (onAppClose no-op)', () => assert.equal(player.currentSrc(), null));
check('opens one jfplay link with ms + hex path', () => {
  assert.equal(nav.length, 1);
  const m = /^jfplay:v1\/(\d+)\/([0-9a-f]+)$/.exec(nav[0]);
  assert.ok(m, nav[0]);
  assert.equal(m[1], '1234567');
  assert.equal(Buffer.from(m[2], 'hex').toString('utf8'), path);
});

// --- 4. double click within 3 s is ignored, a different item is not -------------
await player.play({ item: { Id: 'i1' }, mediaSource: { Protocol: 'File', Path: path }, url: 'u', playerStartPositionTicks: 12345670000 });
events.trigger(player, 'playbackstart', [{}]); await runTimers(0);
check('repeat within 3 s ignored', () => assert.equal(nav.length, 1));
await player.play({ item: { Id: 'i3' }, mediaSource: { Protocol: 'File', Path: 'D:\\Videos\\other.mkv' }, url: 'u', playerStartPositionTicks: 0 });
events.trigger(player, 'playbackstart', [{}]); await runTimers(0);
check('a different video launches', () => { assert.equal(nav.length, 2); assert.ok(nav[1].startsWith('jfplay:v1/0/')); });

// --- 5. not a file: toast, no link ------------------------------------------------
await player.play({ item: { Id: 'i4' }, mediaSource: { Protocol: 'Http', Path: 'https://example.invalid/x' }, url: 'u' });
events.trigger(player, 'playbackstart', [{}]); await runTimers(0);
check('http source: no link, a toast', () => { assert.equal(nav.length, 2); assert.equal(toasts.length, 1); });

// --- 6. fallback timer alone also finishes (no playbackstart) ----------------------
await player.play({ item: { Id: 'i5' }, mediaSource: { Protocol: 'File', Path: 'D:\\Videos\\third.mkv' }, url: 'u' });
await runTimers(0);
check('without playbackstart nothing opens before 3 s', () => assert.equal(nav.length, 2));
await runTimers();
check('3 s fallback finishes without playbackstart', () => assert.equal(nav.length, 3));

// --- 7. device profile keeps a placeholder transcoding profile ----------------------
const profile = await player.getDeviceProfile();
check('profile has direct play + placeholder transcode', () => {
  assert.equal(JSON.stringify(profile.DirectPlayProfiles), '[{"Type":"Video"},{"Type":"Audio"}]');
  assert.equal(profile.TranscodingProfiles.length, 1);
  assert.equal(profile.TranscodingProfiles[0].Type, 'Video');
});

// --- 8. a Stop before the launch cancels it (a phone Stop right after Play) ---------------
await player.play({ item: { Id: 'i6' }, mediaSource: { Protocol: 'File', Path: 'D:\\Videos\\fourth.mkv' }, url: 'u' });
events.trigger(player, 'playbackstart', [{}]);
await playbackManager.stop(player);
check('a Stop before the launch clears the fallback timer', () => assert.equal(timers.some((t) => t.ms === 3000), false));
await runTimers();
check('a Stop before the launch opens no link', () => { assert.equal(nav.length, 3); assert.equal(player.currentSrc(), null); });
await player.play({ item: { Id: 'i6' }, mediaSource: { Protocol: 'File', Path: 'D:\\Videos\\fourth b.mkv' }, url: 'u' });
await playbackManager.stop(player);
await runTimers();
check('a Stop before the 3 s fallback opens no link', () => { assert.equal(nav.length, 3); assert.equal(timers.length, 0); });

// --- 9. the stop in _jfFinish itself still opens the link ----------------------------------
const stopsBefore = stopCalls;
await player.play({ item: { Id: 'i7' }, mediaSource: { Protocol: 'File', Path: 'D:\\Videos\\fifth.mkv' }, url: 'u' });
events.trigger(player, 'playbackstart', [{}]);
await runTimers();
check('the self-stop still opens exactly one link', () => {
  assert.equal(stopCalls - stopsBefore, 1);
  assert.equal(nav.length, 4);
  assert.equal(Buffer.from(nav[3].split('/')[2], 'hex').toString('utf8'), 'D:\\Videos\\fifth.mkv');
});

// --- 10. a new Play before the launch replaces it: only the new one opens -------------------
// Before it plays the new item, playbackManager stops the current player itself (player.stop(false)),
// then waits for the server while the first launch's pending 0 ms tick runs.
await player.play({ item: { Id: 'i8' }, mediaSource: { Protocol: 'File', Path: 'D:\\Videos\\sixth.mkv' }, url: 'u' });
events.trigger(player, 'playbackstart', [{}]);
await player.stop(false);
await runTimers(0);
check('a Play replaced before its launch opens nothing', () => assert.equal(nav.length, 4));
await player.play({ item: { Id: 'i9' }, mediaSource: { Protocol: 'File', Path: 'D:\\Videos\\seventh.mkv' }, url: 'u', playerStartPositionTicks: 600000000 });
events.trigger(player, 'playbackstart', [{}]);
await runTimers();
check('a second Play after a stop before the launch still launches, once', () => {
  assert.equal(nav.length, 5);
  assert.ok(nav[4].startsWith('jfplay:v1/60000/'), nav[4]);
  assert.equal(Buffer.from(nav[4].split('/')[2], 'hex').toString('utf8'), 'D:\\Videos\\seventh.mkv');
  assert.equal(timers.length, 0);
});

// --- 11. VolumeUp / VolumeDown from a phone ---------------------------------------------------
// A desktop browser has no physical volume control, so playbackManager calls player.volumeUp() / volumeDown().
await player.play({ item: { Id: 'i10' }, mediaSource: { Protocol: 'File', Path: 'D:\\Videos\\eighth.mkv' }, url: 'u' });
events.trigger(player, 'playbackstart', [{}]);
check('volumeUp / volumeDown exist and do not throw', () => { player.volumeUp(); player.volumeDown(); assert.equal(player.getVolume(), 100); });
await runTimers();
check('volume commands before the launch do not cancel it', () => assert.equal(nav.length, 6));

for (const [ok, name] of results) console.log(ok, name);
const failed = results.filter((r) => r[0] === 'FAIL').length;
console.log(`${results.length - failed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
