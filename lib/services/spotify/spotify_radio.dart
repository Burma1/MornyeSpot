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

String _songKey(String title, String artist) =>
    '${title.trim().toLowerCase()}|${artist.split(',').first.trim().toLowerCase()}';

String? _spotifyId(String value) {
  final id = value.split(':').last;
  return RegExp(r'^[A-Za-z0-9]{22}$').hasMatch(id) ? id : null;
}

/// The Spotify ID of a song. A downloaded file is looked up by name.
Future<String?> _resolve(String source, String title, String artist) async {
  if (source.startsWith('spotify:track:')) return _spotifyId(source);
  final found = await PlatformBridge.searchTracksWithMetadataProvider(
    _extension,
    '$title $artist',
    limit: 5,
  );
  final wanted = _songKey(title, artist);
  for (final map in found) {
    final track = Track.fromBackendMap(map);
    if (_songKey(track.name, track.artistName) == wanted) {
      return _spotifyId(track.id);
    }
  }
  return null;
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
          _songKey(item.title, item.artist),
        ],
      };
      final songs = <PlayableMedia>[];
      for (final map in results) {
        final track = Track.fromBackendMap(map);
        final id = _spotifyId(track.id);
        if (id == null) continue;
        final uri = 'spotify:track:$id';
        final key = _songKey(track.name, track.artistName);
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
