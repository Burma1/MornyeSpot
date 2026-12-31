// Mornye <-> Spotify Web Player. Runs at document start on open.spotify.com only.
// Approach informed by Revera / Myspoti (GPL-3.0), see NOTICE.
(function () {
  'use strict';
  if (window.__mornye) return;

  function send(type, data) {
    try { window.MornyeNative.postMessage(JSON.stringify({ type: type, data: data })); } catch (e) {}
  }

  // The player must see a desktop browser.
  try { Object.defineProperty(navigator, 'userAgentData', { get: function () { return undefined; } }); } catch (e) {}
  try { Object.defineProperty(navigator, 'platform', { get: function () { return 'Linux x86_64'; } }); } catch (e) {}

  // WebView has no Media Session: provide one and keep the player's handlers.
  var handlers = {};
  var position = null;
  if (!('mediaSession' in navigator)) {
    var stub = { metadata: null, playbackState: 'none' };
    try { Object.defineProperty(navigator, 'mediaSession', { value: stub, configurable: true }); } catch (e) {}
    if (!window.MediaMetadata) window.MediaMetadata = function (init) { Object.assign(this, init || {}); };
  }
  var session = navigator.mediaSession;
  if (session) {
    var setHandler = session.setActionHandler ? session.setActionHandler.bind(session) : null;
    session.setActionHandler = function (action, fn) {
      handlers[action] = fn;
      if (setHandler) try { setHandler(action, fn); } catch (e) {}
    };
    var setPosition = session.setPositionState ? session.setPositionState.bind(session) : null;
    session.setPositionState = function (s) {
      position = s ? { at: Date.now(), position: s.position || 0, duration: s.duration || 0 } : null;
      if (setPosition) try { setPosition(s); } catch (e) {}
    };
  }

  // The audio element is never attached to the document.
  var media = null;
  if (window.HTMLMediaElement) {
    var play = HTMLMediaElement.prototype.play;
    HTMLMediaElement.prototype.play = function () {
      if (!this.loop && !this.muted) media = this; // skips Canvas videos
      return play.apply(this, arguments);
    };
  }

  // ---- Home, library and search: read the player's own GraphQL answers ----
  var TYPES = /^spotify:(track|album|playlist|artist|show|episode):[A-Za-z0-9]+$|^spotify:(user:[^:]+:)?collection(:tracks)?$/;

  function findImage(node, depth) {
    if (!node || typeof node !== 'object' || depth > 7) return null;
    if (typeof node.url === 'string' && node.url.indexOf('https://') === 0) return node.url;
    var keys = Object.keys(node);
    for (var i = 0; i < keys.length; i++) {
      var found = findImage(node[keys[i]], depth + 1);
      if (found) return found;
    }
    return null;
  }

  function toItem(d) {
    if (!d || typeof d !== 'object') return null;
    var uri = d.uri || d._uri;
    var name = d.name || (d.profile && d.profile.name);
    if (typeof uri !== 'string' || !TYPES.test(uri) || !name) return null;
    var artists = d.artists && d.artists.items;
    var subtitle = artists
      ? artists.map(function (a) { return a.profile && a.profile.name; }).filter(Boolean).join(', ')
      : (d.ownerV2 && d.ownerV2.data && d.ownerV2.data.name) || '';
    var image = findImage(d.images || d.coverArt || d.image || d.visuals ||
      (d.albumOfTrack && d.albumOfTrack.coverArt), 0);
    return { uri: uri, name: String(name), subtitle: subtitle, image: image };
  }

  function collect(node, out, seen, depth) {
    if (!node || typeof node !== 'object' || depth > 10 || out.length >= 60) return out;
    var item = toItem(node);
    if (item) {
      if (!seen[item.uri]) { seen[item.uri] = true; out.push(item); }
      return out; // do not descend into an item's own artists or album
    }
    Object.keys(node).forEach(function (k) { collect(node[k], out, seen, depth + 1); });
    return out;
  }

  function shelf(title, node) {
    return { title: title, items: collect(node, [], {}, 0) };
  }

  function parse(json) {
    var data = json && json.data;
    if (!data) return null;
    if (data.home && data.home.sectionContainer) {
      var sections = (data.home.sectionContainer.sections || {}).items || [];
      return { kind: 'home', shelves: sections.map(function (s) {
        var t = s.data && s.data.title;
        return shelf((t && (t.transformedLabel || t.text)) || '', s.sectionItems);
      }).filter(function (s) { return s.items.length; }) };
    }
    if (data.me && data.me.libraryV3) {
      return { kind: 'library', shelves: [shelf('', data.me.libraryV3.items)] };
    }
    if (data.searchV2) {
      var r = data.searchV2;
      return { kind: 'search', shelves: [
        shelf('Треки', r.tracksV2 || r.tracks),
        shelf('Исполнители', r.artists),
        shelf('Альбомы', r.albumsV2 || r.albums),
        shelf('Плейлисты', r.playlists)
      ].filter(function (s) { return s.items.length; }) };
    }
    return null;
  }

  function received(json) {
    var parsed = parse(json);
    if (parsed && parsed.shelves.length) send('shelves', parsed);
  }

  if (window.fetch) {
    var fetch = window.fetch;
    window.fetch = function (input) {
      var url = typeof input === 'string' ? input : (input && input.url) || String(input);
      var result = fetch.apply(this, arguments);
      if (url.indexOf('/pathfinder/') >= 0) {
        result.then(function (res) { return res.clone().json(); }).then(received).catch(function () {});
      }
      return result;
    };
  }

  // ---- Controls ----
  function q(testId, root) { return (root || document).querySelector('[data-testid="' + testId + '"]'); }
  function click(testId) { var b = q(testId); if (b) b.click(); return !!b; }
  function act(action, arg) {
    if (!handlers[action]) return false;
    try { handlers[action](arg || { action: action }); return true; } catch (e) { return false; }
  }
  function isPlaying() { return !!media && !media.paused && !media.ended; }
  function go(path) {
    if (location.pathname === path) return;
    history.pushState({}, '', path);
    window.dispatchEvent(new PopStateEvent('popstate', { state: {} }));
  }

  var current = null;
  var attempt = 0;

  function playUri(uri) {
    if (!TYPES.test(uri)) return;
    var parts = uri.split(':');
    var path = /:collection(:tracks)?$/.test(uri) ? '/collection/tracks' : '/' + parts[1] + '/' + parts[2];
    if (uri === current && media) {
      if (!isPlaying() && !act('play')) media.play();
      return;
    }
    var mine = ++attempt;
    var tries = 0;
    go(path);
    // The first try waits for the previous page's button to be replaced.
    setTimeout(function press() {
      if (mine !== attempt) return;
      var bar = q('action-bar-row');
      var button = bar && q('play-button', bar);
      if (button && !button.disabled && location.pathname === path) {
        current = uri;
        button.click();
      } else if (++tries < 40) {
        setTimeout(press, 300);
      } else {
        send('error', 'Spotify не дал запустить это. Попробуйте другой трек.');
      }
    }, 600);
  }

  function seconds(text) {
    if (!text) return 0;
    return text.replace('-', '').split(':').reduce(function (a, b) { return a * 60 + Number(b); }, 0) || 0;
  }

  function state() {
    var meta = session && session.metadata;
    function text(id) { var n = q(id); return n ? n.textContent : ''; }
    var title = (meta && meta.title) || text('context-item-info-title');
    if (!title) return null;
    var art = meta && meta.artwork && meta.artwork.length ? meta.artwork[meta.artwork.length - 1].src : null;
    var img = q('cover-art-image');
    var pos = seconds(text('playback-position'));
    var durationText = text('playback-duration');
    var dur = durationText.charAt(0) === '-' ? pos + seconds(durationText) : seconds(durationText);
    if (!dur && position) {
      dur = position.duration;
      pos = position.position + (isPlaying() ? (Date.now() - position.at) / 1000 : 0);
    }
    if (!dur && media && isFinite(media.duration)) { dur = media.duration; pos = media.currentTime; }
    return {
      title: title,
      artist: (meta && meta.artist) || text('context-item-info-artist') || text('context-item-info-subtitles'),
      image: art || (img && img.src) || null,
      playing: isPlaying(),
      positionMs: Math.round(pos * 1000),
      durationMs: Math.round(dur * 1000)
    };
  }

  window.__mornye = {
    parse: parse,
    state: state,
    play: playUri,
    pause: function () { attempt++; if (isPlaying() && !act('pause')) media.pause(); },
    resume: function () {
      if (isPlaying()) return;
      if (!act('play') && !click('control-button-playpause') && media) media.play();
    },
    next: function () { if (!act('nexttrack')) click('control-button-skip-forward'); },
    previous: function () { if (!act('previoustrack')) click('control-button-skip-back'); },
    seek: function (ms) {
      if (!act('seekto', { action: 'seekto', seekTime: ms / 1000 }) && media) media.currentTime = ms / 1000;
    },
    search: function (text) { go('/search/' + encodeURIComponent(text)); },
    home: function () { go('/'); }
  };

  var last = '';
  setInterval(function () {
    var s = state();
    var line = JSON.stringify(s);
    if (s && line !== last) { last = line; send('state', s); }
  }, 1000);
})();
