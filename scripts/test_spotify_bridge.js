// node scripts/test_spotify_bridge.js — the bridge against a fake page.
const assert = require('assert');
const fs = require('fs');
const vm = require('vm');
const code = fs.readFileSync(__dirname + '/../android/app/src/main/assets/spotify_bridge.js', 'utf8');

const sent = [], timers = [], clicks = [];
let tick;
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
  setInterval: (f) => { tick = f; },
};
context.window = context;
context.MornyeNative = { postMessage: (m) => sent.push(JSON.parse(m)) };
context.dispatchEvent = () => {};
context.fetch = () => Promise.resolve({ clone: () => ({ json: () => Promise.resolve(home) }) });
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

  // Play: navigates, then presses the page's button.
  nodes['action-bar-row'] = {};
  nodes['play-button'] = button('play');
  nodes['action-bar-row'].querySelector = () => nodes['play-button'];
  api.play('spotify:album:def');
  assert.strictEqual(location.pathname, '/album/def');
  timers.shift()();
  assert.deepStrictEqual(clicks, ['play']);

  // Unknown URIs are ignored.
  api.play("spotify:album:');alert(1)//");
  assert.strictEqual(location.pathname, '/album/def');

  // Controls go to the player's Media Session handlers.
  const got = [];
  for (const name of ['pause', 'play', 'nexttrack', 'previoustrack', 'seekto']) {
    context.navigator.mediaSession.setActionHandler(name, (a) => got.push(name + (a.seekTime ?? '')));
  }
  const media = new Media();
  media.play();
  api.pause(); api.next(); api.previous(); api.seek(4000);
  media.pause();
  api.resume();
  assert.deepStrictEqual(got, ['pause', 'nexttrack', 'previoustrack', 'seekto4', 'play']);

  context.navigator.mediaSession.metadata = { title: 'Song', artist: 'A', artwork: [] };
  nodes['playback-position'] = { textContent: '1:05' };
  nodes['playback-duration'] = { textContent: '-2:00' };
  tick();
  const state = sent.find((m) => m.type === 'state').data;
  assert.strictEqual(state.positionMs, 65000);
  assert.strictEqual(state.durationMs, 185000);
  console.log('spotify bridge: ok');
})().catch((e) => { console.error(e); process.exit(1); });
