// Mornye <-> Spotify Web Player. Runs at document start on open.spotify.com only.
// Approach informed by Revera / Myspoti (GPL-3.0), see NOTICE.
(function () {
  'use strict';
  if (window.__mornye) return;

  function send(type, data) {
    try { window.MornyeNative.postMessage(JSON.stringify({ type: type, data: data })); } catch (e) {}
  }

  function log(text) { send('log', text); }
  var joined = false; // the page's device is registered in Spotify Connect

  // The player must see a desktop browser.
  try { Object.defineProperty(navigator, 'platform', { get: function () { return 'Linux x86_64'; } }); } catch (e) {}

  // The audio element is never attached to the document.
  var media = null;
  if (window.HTMLMediaElement) {
    var start = HTMLMediaElement.prototype.play;
    HTMLMediaElement.prototype.play = function () {
      if (!this.loop && !this.muted) media = this; // skips Canvas videos
      return start.apply(this, arguments);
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

  // ---- Track lists of albums, playlists, artists and liked songs ----
  function trackOf(w) {
    if (!w || typeof w !== 'object') return null;
    var t = w.track || (w.itemV2 && w.itemV2.data) || w;
    var d = t.data || t;
    var uri = d.uri || t.uri || t._uri || w._uri;
    if (typeof uri !== 'string' || uri.indexOf('spotify:track:') !== 0 || !d.name) return null;
    var artists = (d.artists && d.artists.items) || d.artists || [];
    var length = d.duration || d.trackDuration || {};
    var album = d.albumOfTrack || d.album || {};
    return {
      uri: uri,
      name: String(d.name),
      subtitle: [].map.call(artists, function (a) { return (a.profile && a.profile.name) || a.name; }).filter(Boolean).join(', '),
      image: findImage(album.coverArt || album.images, 0),
      durationMs: length.totalMilliseconds || length.milliseconds || 0
    };
  }

  function tracksOf(list) { return (list || []).map(trackOf).filter(Boolean); }

  function collection(json) {
    var d = json && json.data;
    if (!d) return null;
    var items, image = null;
    if (d.albumUnion) {
      var list = d.albumUnion.tracksV2 || d.albumUnion.tracks || {};
      items = tracksOf(list.items);
      image = findImage(d.albumUnion.coverArt, 0);
    } else if (d.playlistV2 && d.playlistV2.content) {
      items = tracksOf(d.playlistV2.content.items);
    } else if (d.artistUnion && d.artistUnion.discography) {
      items = tracksOf((d.artistUnion.discography.topTracks || {}).items);
    } else if (d.me && d.me.library && d.me.library.tracks) {
      items = tracksOf(d.me.library.tracks.items);
    }
    if (!items || !items.length) return null;
    items.forEach(function (i) { if (!i.image) i.image = image; });
    return items;
  }

  function received(json) {
    var tracks = collection(json);
    if (tracks) send('collection', { path: location.pathname, tracks: tracks });
    var parsed = parse(json);
    if (parsed && parsed.shelves.length) send('shelves', parsed);
  }

  var licence = 'не запрашивалась';
  // Connect commands carrying the WebView's X-Requested-With are answered 200 but
  // never delivered, so the app sends them itself (Revera's ControlRelay).
  var RELAY = /^https:\/\/[a-z0-9.-]+\.spotify\.com\/(connect-state|track-playback)\//;
  var relays = {}, relayId = 0;

  function relay(input, init) {
    var req = new Request(input, init);
    return req.arrayBuffer().then(function (buffer) {
      var bytes = new Uint8Array(buffer), text = '';
      for (var i = 0; i < bytes.length; i++) text += String.fromCharCode(bytes[i]);
      var headers = {};
      req.headers.forEach(function (v, k) { headers[k] = v; });
      return new Promise(function (resolve, reject) {
        var id = ++relayId;
        relays[id] = { resolve: resolve, reject: reject };
        send('relay', { id: id, url: req.url, method: req.method, headers: headers, body: btoa(text) });
        setTimeout(function () { relayed(id, 0); }, 20000);
      });
    });
  }

  function relayed(id, status, headers, body) {
    var waiting = relays[id];
    if (!waiting) return;
    delete relays[id];
    if (!status) return waiting.reject(new TypeError('Failed to fetch'));
    var raw = atob(body || ''), bytes = new Uint8Array(raw.length);
    for (var i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
    var empty = status === 204 || status === 205 || status === 304;
    waiting.resolve(new Response(empty ? null : bytes, { status: status, headers: headers }));
  }

  if (window.fetch) {
    var fetch = window.fetch;
    window.fetch = function (input) {
      var url = typeof input === 'string' ? input : (input && input.url) || String(input);
      var result = RELAY.test(url) ? relay(input, arguments[1]) : fetch.apply(this, arguments);
      if (url.indexOf('widevine-license') >= 0) {
        result.then(function (res) { licence = 'HTTP ' + res.status; }, function () { licence = 'нет сети'; });
      }
      if (/connect-state\/v1|track-playback\/v1|widevine-license|storage-resolve|player\/command/.test(url)) {
        var method = (arguments[1] && arguments[1].method) || (input && input.method) || 'GET';
        var path = url.split('?')[0].slice(0, 140);
        result.then(function (res) {
          log(method + ' ' + path + ' -> ' + res.status);
          if (method === 'PUT' && path.indexOf('/connect-state/v1/devices/') >= 0 && res.ok) joined = true;
        }, function (e) { log(method + ' ' + path + ' failed: ' + e.message); });
      }
      if (url.indexOf('/pathfinder/') >= 0) {
        result.then(function (res) { return res.clone().json(); }).then(received).catch(function () {});
      }
      return result;
    };
  }

  // How long the audio itself takes to arrive. Host only: the address is signed.
  if (window.PerformanceObserver) {
    try {
      new PerformanceObserver(function (list) {
        list.getEntries().forEach(function (e) {
          var host = /^https:\/\/([^\/]*(?:spotifycdn\.com|scdn\.co|akamaized\.net))\/audio\//.exec(e.name);
          if (host) log('audio ' + host[1] + ' in ' + Math.round(e.duration) + ' ms');
        });
      }).observe({ type: 'resource' });
    } catch (e) {}
  }

  // ---- The player's own services, found through React ----
  var services = null;
  function findServices() {
    if (services) return services;
    var host = document.getElementById('main') || document.body;
    if (!host) return null;
    var nodes = [host].concat([].slice.call(host.querySelectorAll('*')));
    for (var i = 0; i < nodes.length; i++) {
      var key = Object.keys(nodes[i]).filter(function (k) { return k.indexOf('__reactContainer$') === 0; })[0];
      if (!key) continue;
      var stack = [nodes[i][key]];
      while (stack.length) {
        var f = stack.pop();
        var v = f.memoizedProps && f.memoizedProps.value;
        if (v && typeof v === 'object' && typeof v.getRegistry === 'function') {
          var registry = v.getRegistry();
          var named = {};
          registry._map.forEach(function (_, k) { if (k && k.description) named[k.description] = k; });
          var get = function (name) { return named[name] ? registry.resolve(named[name]) : null; };
          var player = get('PlayerAPI');
          if (!player) return null;
          services = { player: player, get: get };
          return services;
        }
        if (f.sibling) stack.push(f.sibling);
        if (f.child) stack.push(f.child);
      }
    }
    return null;
  }

  function until(test, ms, every) {
    return new Promise(function (resolve, reject) {
      var end = Date.now() + ms;
      (function look() {
        var value = null;
        try { value = test(); } catch (e) {}
        if (value) resolve(value);
        else if (Date.now() > end) reject(new Error('timeout'));
        else setTimeout(look, every || 250);
      })();
    });
  }

  // ---- Playback: one track at a time; Mornye owns the queue ----
  var target = null;   // the uri Mornye asked for
  var playing = null;  // the uri Spotify plays for it (may be a relink)
  var attempt = 0;
  var starting = false; // a play command the player has not carried out yet

  function isAd(item) { return item.type === 'ad' || /^spotify:ad:/.test(item.uri || ''); }

  function position(s) {
    var at = s.positionAsOfTimestamp || 0;
    return s.isPaused || s.isBuffering ? at : at + (Date.now() - s.timestamp) * (s.speed || 1);
  }

  function diagnose(id) {
    var lines = [
      'страница: ' + location.pathname,
      'PlayerAPI: ' + (findServices() ? 'найден' : 'не найден'),
      'аудио: ' + (media ? 'paused=' + media.paused + ' ready=' + media.readyState +
        (media.error ? ' error=' + media.error.code : '') : 'элемента нет'),
      'лицензия: ' + licence,
      'браузер: ' + navigator.userAgent
    ];
    var done = function (drm) { send('result', { id: id, value: lines.concat('Widevine: ' + drm).join('\n') }); };
    if (!navigator.requestMediaKeySystemAccess) return done('EME недоступен');
    navigator.requestMediaKeySystemAccess('com.widevine.alpha', [{
      initDataTypes: ['cenc'],
      audioCapabilities: [{ contentType: 'audio/mp4;codecs="mp4a.40.2"' }]
    }]).then(function () { done('есть'); }, function (e) { done(e.name); });
  }

  function play(id, uri, positionMs, retried) {
    if (!/^spotify:track:[A-Za-z0-9]+$/.test(uri)) return send('result', { id: id, error: 'Неверный трек' });
    var mine = ++attempt;
    starting = true;
    function ok() { send('result', { id: id }); }
    function fail(reason) {
      if (mine !== attempt) return ok();
      starting = false;
      if (services) { target = playing = null; services.player.pause(); }
      send('result', { id: id, error: reason + ' (лицензия: ' + licence + ')' });
    }
    var began = Date.now();
    log('play ' + uri + ' at ' + positionMs + ', joined=' + joined);
    until(findServices, 30000).then(function (s) {
      // As Revera does: a play sent before the device has joined is lost.
      return until(function () { return joined || !window.fetch; }, 8000).then(
        function () { return s; },
        function () { log('device not joined after 8 s, playing anyway'); return s; });
    }).then(function (s) {
      if (mine !== attempt) return ok();
      var player = s.player;
      var state = player.getState();
      if (uri === target && playing && state && state.item && state.item.uri === playing) {
        if (Math.abs(position(state) - positionMs) > 2000) player.seekTo(positionMs);
        return Promise.resolve(player.resume()).then(ok);
      }
      var before = state && state.item && state.item.uri;
      // A song stuck loading also swallows the next command: let go of it first.
      var ready = Promise.resolve(state && state.isBuffering ? player.pause() : null).catch(function () {});
      target = uri;
      playing = null;
      try { player.setRepeat(0); player.setShuffle(false); } catch (e) {}
      var context = { uri: uri, url: 'context://' + uri, pages: [{ items: [{ uri: uri }] }] };
      function send_() { return player.play(context, {}, positionMs ? { seekTo: positionMs } : {}); }
      function started(ms) {
          return until(function () {
            if (mine !== attempt) return true;
            var now = player.getState();
            if (!now || !now.item || now.isPaused || now.isBuffering) return false;
            if (isAd(now.item)) return true; // a free account: the track follows
            var wanted = now.item.uri === uri || now.item.uri !== before;
            if (wanted) playing = now.item.uri;
            return wanted;
          }, ms, 100);
      }
      // A retry runs in a fresh page, which gets longer for a slow network.
      var wait = retried ? 15000 : 8000; // both tries fit the app's 60 s
      return ready.then(function () { if (mine === attempt) return send_(); }).then(function () { return started(retried ? wait : 5000); })
        .catch(function (e) {
          var now = player.getState() || {};
          if (retried || mine !== attempt || !now.isBuffering) throw e;
          return started(wait - 5000);
        })
        .catch(function (e) {
          if (mine !== attempt) return true;
          var st = player.getState() || {};
          log('not started (' + e.message + '), item=' + (st.item && st.item.uri) + ' paused=' + st.isPaused +
            ' buffering=' + st.isBuffering);
          // Sending again never unstuck a song that hangs buffering; a new page may.
          if (st.isBuffering) throw new Error('stalled');
          return Promise.resolve(send_()).then(function () { return started(retried ? wait : 5000); })
            .catch(function () { throw new Error('stalled'); });
        }).then(function () {
          if (mine === attempt) starting = false;
          if (mine === attempt) log('started in ' + (Date.now() - began) + ' ms');
          ok();
        });
    }).catch(function (e) {
      fail(services ? 'Spotify не начал воспроизведение: ' + e.message : 'Веб-плеер Spotify не загрузился');
    });
  }

  function tick() {
    if (!target || !services) return;
    var s = services.player.getState();
    if (!s || !s.item) return;
    if (isAd(s.item)) return send('player', { uri: target, playing: !s.isPaused, positionMs: 0, durationMs: 0 });
    if (!playing) {
      if (s.item.uri !== target) return; // not switched yet
      playing = s.item.uri;
    }
    // Android can pause the audio element while the player still says it plays.
    if (!starting && !s.isPaused && !s.isBuffering && media && media.paused && !media.ended) {
      log('audio element paused while playing, starting it again');
      var again = media.play();
      if (again) again.catch(function (e) { log('audio restart refused: ' + e.name); });
    }
    var at = position(s), length = s.duration || 0;
    var ended = s.item.uri !== playing || (!s.isPaused && length > 0 && length - at < 700);
    var uri = target;
    if (ended) {
      target = playing = null;
      services.player.pause();
    }
    send('player', { uri: uri, playing: !s.isPaused && !ended, positionMs: Math.round(at), durationMs: length, ended: ended });
  }

  function go(path) {
    if (location.pathname === path) return;
    history.pushState({}, '', path);
    window.dispatchEvent(new PopStateEvent('popstate', { state: {} }));
  }

  function browse(path) {
    go(path);
    var parts = path.split('/');
    var liked = path === '/collection/tracks';
    if (parts[1] !== 'playlist' && !liked) return; // the page's own request answers
    // These two page their answers; ask the service for the whole list.
    until(findServices, 30000).then(function (s) {
      var api = s.get(liked ? 'LibraryAPI' : 'PlaylistAPI');
      return liked ? api.getTracks({ limit: 500, offset: 0 }) : api.getContents('spotify:playlist:' + parts[2]);
    }).then(function (answer) {
      var tracks = tracksOf(answer && answer.items);
      if (tracks.length) send('collection', { path: path, tracks: tracks });
    }).catch(function () {});
  }

  // Saves or removes a track in the account's Liked Songs.
  function like(id, uri, liked) {
    until(findServices, 30000).then(function (s) {
      var library = s.get('LibraryAPI');
      if (!library) throw new Error('no LibraryAPI');
      return library[liked ? 'add' : 'remove']({ uris: [uri] });
    }).then(function () { log('like ' + uri + ' = ' + liked); send('result', { id: id }); },
      function (e) { send('result', { id: id, error: 'like: ' + e.message }); });
  }

  // Every page of Liked Songs. A partial list is never reported as success.
  function likedAll(id) {
    until(findServices, 30000).then(function (s) {
      var library = s.get('LibraryAPI');
      if (!library) throw new Error('no LibraryAPI');
      var user = s.get('UserAPI');
      var account = Promise.resolve(user && user.getUser ? user.getUser() : null)
        .then(function (u) { return (u && (u.uri || u.username)) || 'default'; }, function () { return 'default'; });
      var tracks = [];
      function page(offset) {
        return library.getTracks({ limit: 500, offset: offset }).then(function (answer) {
          var items = answer && answer.items;
          if (!items) throw new Error('no items at ' + offset);
          if (!offset && items[0]) log('liked fields: ' + Object.keys(items[0]).join(','));
          items.forEach(function (w) {
            var track = trackOf(w);
            if (!track) return;
            var inner = w.track || w;
            var added = w.addedAt || w.added_at;
            track.addedAt = (added && (added.isoString || added)) || null;
            track.album = ((inner.album || inner.albumOfTrack) || {}).name || '';
            tracks.push(track);
          });
          var next = offset + items.length;
          var total = answer.totalLength;
          var more = items.length && (typeof total === 'number' ? next < total : items.length === 500);
          return more ? page(next) : tracks;
        });
      }
      return Promise.all([account, page(0)]);
    }).then(function (done) {
      send('result', { id: id, value: JSON.stringify({ account: done[0], tracks: done[1] }) });
    }).catch(function (e) { send('result', { id: id, error: 'liked: ' + e.message }); });
  }

  // Every page of a playlist, as the signed-in account sees it.
  function playlist(id, uri) {
    until(findServices, 30000).then(function (s) {
      var api = s.get('PlaylistAPI');
      if (!api) throw new Error('no PlaylistAPI');
      var tracks = [], last = null;
      function page(offset) {
        return api.getContents(uri, { offset: offset, limit: 100 }).then(function (answer) {
          var items = answer && answer.items;
          if (!items) throw new Error('no items at ' + offset);
          var first = items[0] && (items[0].uid || items[0].uri);
          if (!items.length || (offset && first === last)) return tracks; // offset ignored
          last = first;
          items.forEach(function (w) {
            var track = trackOf(w);
            if (!track) return;
            var inner = w.track || w;
            track.album = ((inner.album || inner.albumOfTrack) || {}).name || '';
            tracks.push(track);
          });
          var next = offset + items.length, total = answer.totalLength;
          return (typeof total === 'number' ? next < total : items.length === 100) ? page(next) : tracks;
        });
      }
      return page(0);
    }).then(function (tracks) { send('result', { id: id, value: JSON.stringify(tracks) }); })
      .catch(function (e) { send('result', { id: id, error: 'playlist: ' + e.message }); });
  }

  // A dislike: hidden from radio and mixes, and left out of the taste profile.
  function ban(id, uri, banned) {
    until(findServices, 30000).then(function (s) {
      var api = s.get('CollectionPlatformAPI');
      if (!api) throw new Error('no CollectionPlatformAPI');
      return Promise.all(['ban', 'ignoreinrecs'].map(function (set) {
        return Promise.resolve().then(function () { return api[banned ? 'add' : 'remove'](set, [uri]); })
          .then(function () { log(set + ' ' + uri + ' = ' + banned); return true; },
            function (e) { log(set + ' failed: ' + e.message); return false; });
      }));
    }).then(function (done) {
      if (done.indexOf(true) < 0) throw new Error('not saved');
      send('result', { id: id });
    }).catch(function (e) { send('result', { id: id, error: 'ban: ' + e.message }); });
  }

  window.__mornye = {
    ban: ban,
    likedAll: likedAll,
    playlist: playlist,
    like: like,
    relayed: relayed,
    parse: parse,
    collection: collection,
    tick: tick,
    play: play,
    diagnose: diagnose,
    browse: browse,
    pause: function () { attempt++; starting = false; if (services) services.player.pause(); else if (media) media.pause(); },
    seek: function (ms) { if (services && target) services.player.seekTo(ms); },
    search: function (text) { go('/search/' + encodeURIComponent(text)); },
    home: function () { go('/'); }
  };

  setInterval(function () { try { tick(); } catch (e) {} }, 500);
})();
