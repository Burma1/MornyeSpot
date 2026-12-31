// node scripts/test_spotify_bridge.js — the bridge against a fake page.
const assert = require('assert');
const fs = require('fs');
const vm = require('vm');
const code = fs.readFileSync(__dirname + '/../android/app/src/main/assets/spotify_bridge.js', 'utf8');

const sent = [], timers = [], clicks = [];
const nodes = {};
const button = (name) => ({ disabled: false, click: () => clicks.push(name) });
class Media {
  constructor() { this.paused = true; this.ended = false; this.duration = 200; this.currentTime = 5; }
  play() { this.paused = false; return Promise.resolve(); }
  pause() { this.paused = true; }
}
const location = { pathname: '/' };
const home = { data: { home: { sectionContainer: { sections: { items: [{
  data: { title: { transformedLabel: 'Для вас' } },
  sectionItems: { items: [
    { content: { data: { uri: 'spotify:playlist:abc', name: 'Mix',
      ownerV2: { data: { name: 'Spotify' } },
      images: { items: [{ sources: [{ url: 'https://i.scdn.co/a' }] }] } } } },
    { content: { data: { uri: 'spotify:album:def', name: 'LP',
      artists: { items: [{ uri: 'spotify:artist:x', profile: { name: 'A' } }] },
      coverArt: { sources: [{ url: 'https://i.scdn.co/b' }] } } } },
  ] },
}] } } } } };

const context = {
  console,
  navigator: {},
  location,
  history: { pushState: (s, t, path) => { location.pathname = path; } },
  PopStateEvent: class {},
  HTMLMediaElement: Media,
  document: { querySelector: (s) => nodes[s.match(/"(.+)"/)[1]] || null },
  setTimeout: (f) => timers.push(f),
  setInterval: () => {},
};
context.window = context;
Object.assign(context, { Request, Response, btoa, atob });
context.MornyeNative = { postMessage: (m) => sent.push(JSON.parse(m)) };
context.dispatchEvent = () => {};
context.fetch = () => Promise.resolve({ ok: true, status: 200, clone: () => ({ json: () => Promise.resolve(home) }) });
vm.createContext(context);
vm.runInContext(code, context);

(async () => {
  await context.fetch('https://api-partner.spotify.com/pathfinder/v2/query');
  await new Promise(setImmediate);
  const shelves = sent.find((m) => m.type === 'shelves').data;
  assert.strictEqual(shelves.kind, 'home');
  assert.strictEqual(shelves.shelves[0].title, 'Для вас');
  assert.deepStrictEqual(shelves.shelves[0].items.map((i) => [i.uri, i.subtitle, i.image]), [
    ['spotify:playlist:abc', 'Spotify', 'https://i.scdn.co/a'],
    ['spotify:album:def', 'A', 'https://i.scdn.co/b'],
  ]);

  const api = context.__mornye;
  const search = api.parse({ data: { searchV2: { tracksV2: { items: [
    { item: { data: { uri: 'spotify:track:t1', name: 'Song' } } }] } } } });
  assert.strictEqual(search.shelves[0].items[0].uri, 'spotify:track:t1');
  assert.strictEqual(api.parse({ data: { me: {} } }), null);

  // Album pages become track lists.
  const album = api.collection({ data: { albumUnion: {
    coverArt: { sources: [{ url: 'https://i.scdn.co/c' }] },
    tracksV2: { items: [{ track: { uri: 'spotify:track:t2', name: 'Two',
      duration: { totalMilliseconds: 9000 }, artists: { items: [{ profile: { name: 'B' } }] } } }] },
  } } });
  assert.deepStrictEqual(JSON.parse(JSON.stringify(album)), [{ uri: 'spotify:track:t2', name: 'Two',
    subtitle: 'B', image: 'https://i.scdn.co/c', durationMs: 9000 }]);

  // Playback goes through the player's own service, found through React.
  const calls = [];
  let state = { item: { uri: 'spotify:track:old' }, isPaused: true };
  const player = {
    getState: () => state,
    setRepeat() {}, setShuffle() {}, seekTo: (ms) => calls.push('seek' + ms),
    pause: () => { calls.push('pause'); state.isPaused = true; },
    resume: () => calls.push('resume'),
    play: (context, origin, options) => {
      calls.push('play ' + context.pages[0].items[0].uri);
      state = { item: { uri: context.uri }, isPaused: false, duration: 10000,
        positionAsOfTimestamp: 1000, timestamp: Date.now(), speed: 1 };
    },
  };
  const registry = { _map: new Map([[{ description: 'PlayerAPI' }, 1]]), resolve: () => player };
  const root = { querySelectorAll: () => [], '__reactContainer$x':
    { memoizedProps: { value: { getRegistry: () => registry } } } };
  context.document.getElementById = () => root;

  // Playback waits for the device to join Spotify Connect.
  const join = context.fetch('https://spclient.wg.spotify.com/connect-state/v1/devices/x', { method: 'PUT', body: 'hi' });
  await new Promise(setImmediate);
  const relayed = sent.find((m) => m.type === 'relay').data;
  assert.deepStrictEqual([relayed.method, relayed.body], ['PUT', 'aGk=']);
  context.__mornye.relayed(relayed.id, 200, {}, '');
  await join;
  await new Promise(setImmediate);
  api.play(1, 'spotify:track:new', 0);
  await new Promise((r) => setImmediate(() => setImmediate(r)));
  assert.deepStrictEqual(calls, ['play spotify:track:new']);
  assert.deepStrictEqual(sent.filter((m) => m.type === 'result').pop().data, { id: 1 });

  // The end of the track is reported once, and Spotify does not go on by itself.
  state.positionAsOfTimestamp = 9800;
  state.timestamp = Date.now();
  api.tick();
  api.tick();
  const ended = sent.filter((m) => m.type === 'player' && m.data.ended);
  assert.strictEqual(ended.length, 1);
  assert.strictEqual(calls.pop(), 'pause');

  api.play(2, "spotify:track:');x", 0);
  assert.ok(sent.filter((m) => m.type === 'result').pop().data.error);
  console.log('spotify bridge: ok');
  process.exit(0);
})().catch((e) => { console.error(e); process.exit(1); });
