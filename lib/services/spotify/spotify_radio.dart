import 'dart:convert';
import 'dart:math';

import 'package:mornye/models/track.dart';
import 'package:mornye/services/collection_suggestions.dart';
import 'package:mornye/services/platform_bridge.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/spotify/spotify_service.dart';
import 'package:mornye/utils/logger.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _log = AppLogger('SpotifyRadio');
const _extension = 'spotify-web';
const _dislikedKey = 'spotify_disliked';
const _pendingKey = 'spotify_ban_pending';

bool get spotifyReady {
  try {
    return SpotifyService.supported && SpotifyService.instance.loggedIn.value;
  } catch (_) {
    return false; // No platform to ask, as in tests.
  }
}

/// Title and first artist, without the noise catalogues disagree about.
String spotifySongKey(String title, String artist) {
  String clean(String value) => value
      .toLowerCase()
      .replaceAll('ё', 'е')
      .replaceAll(RegExp(r'\((feat|ft|with)[^)]*\)'), '')
      .replaceAll(
        RegExp(r' - .*(remaster|version|edit|bonus).*$'),
        '',
      )
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');
  final first = artist.split(RegExp(r',|;|&| feat\.? ')).first;
  return '${clean(title)}|${clean(first)}';
}

String? _spotifyId(String value) {
  final id = value.split(':').last;
  return RegExp(r'^[A-Za-z0-9]{22}$').hasMatch(id) ? id : null;
}

final _found = <String, String>{};

/// The Spotify URI of a song known only by its name, or null.
Future<String?> findSpotifyUri(
  String title,
  String artist, {
  String? isrc,
}) async {
  final wanted = spotifySongKey(title, artist);
  if (_found[wanted] case final uri?) return uri;
  final found = await PlatformBridge.searchTracksWithMetadataProvider(
    _extension,
    '$title ${artist.split(',').first}',
    limit: 10,
  ).timeout(const Duration(seconds: 12));
  String? byName;
  for (final map in found) {
    final track = Track.fromBackendMap(map);
    final id = _spotifyId(track.id);
    if (id == null) continue;
    final uri = 'spotify:track:$id';
    // The same recording beats a namesake.
    if (isrc != null &&
        isrc.isNotEmpty &&
        track.isrc?.toUpperCase() == isrc.toUpperCase()) {
      return _found[wanted] = uri;
    }
    if (spotifySongKey(track.name, track.artistName) == wanted) {
      byName ??= uri;
    }
  }
  if (byName != null) _found[wanted] = byName;
  return byName;
}

/// A queue entry for a song whose Spotify track is looked up when it plays.
String spotifyLookupSource(String title, String artist, String? isrc) =>
    'spotify:find:${base64Url.encode(utf8.encode(jsonEncode([title, artist, isrc])))}';

/// The track to play for [source], looking a [spotifyLookupSource] up.
Future<String> resolveSpotifySource(String source) async {
  if (!source.startsWith('spotify:find:')) return source;
  final data =
      jsonDecode(utf8.decode(base64Url.decode(source.substring(13))))
          as List<dynamic>;
  final uri = await findSpotifyUri(
    data[0] as String,
    data[1] as String,
    isrc: data[2] as String?,
  );
  if (uri == null) throw StateError('Нет в Spotify: ${data[0]}');
  return uri;
}

/// The Spotify ID of a song. A downloaded file is looked up by name.
Future<String?> _resolve(String source, String title, String artist) async {
  if (source.startsWith('spotify:track:')) return _spotifyId(source);
  final uri = await findSpotifyUri(title, artist);
  return uri == null ? null : _spotifyId(uri);
}

/// Songs Spotify finds similar to [seeds], without disliked ones and
/// anything in [exclude]. Empty when signed out or on any failure.
Future<List<PlayableMedia>> spotifyRadio(
  List<PlayableMedia> seeds, {
  int limit = 25,
  Iterable<PlayableMedia> exclude = const [],
}) async {
  if (!spotifyReady || seeds.isEmpty || limit <= 0) return const [];
  try {
    return await () async {
      final json = <Map<String, dynamic>>[];
      for (final seed in seeds) {
        final id = await _resolve(seed.source, seed.title, seed.artist);
        if (id == null) continue;
        json.add(
          collectionSuggestionSeedJson(
            Track(
              id: id,
              name: seed.title,
              artistName: seed.artist,
              albumName: seed.album,
              duration: seed.duration?.inSeconds ?? 0,
              source: _extension,
            ),
          ),
        );
      }
      if (json.isEmpty) return const <PlayableMedia>[];
      final results = await PlatformBridge.getExtensionRelatedTracks(
        _extension,
        json,
        limit: max(30, limit * 3),
      );
      final prefs = await SharedPreferences.getInstance();
      final disliked = {...?prefs.getStringList(_dislikedKey)};
      final seen = <String>{
        for (final item in [...seeds, ...exclude]) ...[
          item.source,
          spotifySongKey(item.title, item.artist),
        ],
      };
      final songs = <PlayableMedia>[];
      for (final map in results) {
        final track = Track.fromBackendMap(map);
        final id = _spotifyId(track.id);
        if (id == null) continue;
        final uri = 'spotify:track:$id';
        final key = spotifySongKey(track.name, track.artistName);
        if (disliked.contains(uri) || seen.contains(uri) || !seen.add(key)) {
          continue;
        }
        songs.add(
          PlayableMedia(
            id: uri,
            source: uri,
            title: track.name,
            artist: track.artistName,
            album: track.albumName,
            artUri: track.coverUrl,
            duration: track.duration > 0
                ? Duration(seconds: track.duration)
                : null,
          ),
        );
      }
      songs.shuffle();
      return songs.take(limit).toList();
    }().timeout(const Duration(seconds: 12));
  } catch (error) {
    _log.w('Spotify recommendations unavailable: $error');
    return const [];
  }
}

Future<void> _banWrites = Future.value();

/// Remembers a dislike (or takes it back) and sends it to Spotify. A change
/// Spotify did not accept is sent again with the next one.
Future<void> setSpotifyDislike(String uri, bool disliked) =>
    _banWrites = _banWrites.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final all = {...?prefs.getStringList(_dislikedKey)};
        if (!disliked && !all.contains(uri)) return;
        disliked ? all.add(uri) : all.remove(uri);
        await prefs.setStringList(_dislikedKey, all.toList());
        final pending = <String>[
          for (final entry in prefs.getStringList(_pendingKey) ?? <String>[])
            if (!entry.startsWith('$uri|')) entry,
          '$uri|${disliked ? 1 : 0}',
        ];
        await prefs.setStringList(_pendingKey, pending);
        if (!spotifyReady) return;
        for (final entry in [...pending]) {
          final parts = entry.split('|');
          if (await SpotifyService.instance.setBanned(
            parts[0],
            parts[1] == '1',
          )) {
            pending.remove(entry);
          }
        }
        await prefs.setStringList(_pendingKey, pending);
      } catch (error) {
        _log.w('Dislike not sent: $error');
      }
    });

Future<void> dislikeOnSpotify(String source, String title, String artist) async {
  if (!spotifyReady) return;
  try {
    final id = await _resolve(source, title, artist);
    if (id != null) await setSpotifyDislike('spotify:track:$id', true);
  } catch (error) {
    _log.w('Dislike not sent: $error');
  }
}
