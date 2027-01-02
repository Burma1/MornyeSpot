import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:mornye/models/library_collections.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/services/platform_bridge.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/spotify/spotify_radio.dart';
import 'package:mornye/services/spotify/spotify_service.dart';
import 'package:mornye/utils/logger.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _log = AppLogger('Wave');

enum WaveCharacter {
  any('Любое'),
  favourite('Любимое'),
  unfamiliar('Незнакомое');

  const WaveCharacter(this.label);
  final String label;
}

enum WaveMood {
  any('Любое', [], []),
  energetic('Бодрое', ['энергичные русские хиты'], ['energy boost hits']),
  happy('Весёлое', ['весёлые русские песни'], ['happy hits']),
  calm('Спокойное', ['спокойные русские песни'], ['chill vibes']),
  sad('Грустное', ['грустные русские песни'], ['sad songs']);

  const WaveMood(this.label, this.russian, this.foreign);
  final String label;

  /// Playlist searches that stand for the mood in each language.
  final List<String> russian, foreign;
}

enum WaveLanguage {
  any('Любой'),
  russian('Русский'),
  foreign('Иностранный');

  const WaveLanguage(this.label);
  final String label;
}

/// An endless personal stream: liked songs mixed with ones Spotify finds
/// similar, refilled by the player's autoplay and steered by what is skipped.
class SpotifyWave extends ChangeNotifier {
  SpotifyWave._();

  static final instance = SpotifyWave._();

  static const _recentKey = 'wave_recent';
  static const _settingsKey = 'wave_settings';
  static const _recentLimit = 400;
  static const _skipBefore = Duration(seconds: 30);

  WaveCharacter character = WaveCharacter.any;
  WaveMood mood = WaveMood.any;
  WaveLanguage language = WaveLanguage.any;

  bool _active = false;
  bool get active => _active;

  final _random = Random();
  List<Track> Function() _loved = () => const [];

  /// Songs this session has handed to the queue, by source.
  final _songs = <String, PlayableMedia>{};

  /// Songs heard to the end: the next suggestions grow from them.
  final _enjoyed = <PlayableMedia>[];
  final _skips = <String, int>{};
  final _moodPool = <String, List<PlayableMedia>>{};

  PlayableMedia? _playing;
  bool _finished = false;
  final _since = Stopwatch();

  bool owns(String source) => _songs.containsKey(source);

  Future<void> loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getStringList(_settingsKey);
    if (saved == null || saved.length != 3) return;
    character = WaveCharacter.values.asNameMap()[saved[0]] ?? character;
    mood = WaveMood.values.asNameMap()[saved[1]] ?? mood;
    language = WaveLanguage.values.asNameMap()[saved[2]] ?? language;
    notifyListeners();
  }

  Future<void> choose({
    WaveCharacter? character,
    WaveMood? mood,
    WaveLanguage? language,
  }) async {
    this.character = character ?? this.character;
    this.mood = mood ?? this.mood;
    this.language = language ?? this.language;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_settingsKey, [
      this.character.name,
      this.mood.name,
      this.language.name,
    ]);
  }

  /// The first songs of a new wave. Empty when nothing could be gathered.
  Future<List<PlayableMedia>> start(List<Track> Function() loved) async {
    _loved = loved;
    _songs.clear();
    _enjoyed.clear();
    _skips.clear();
    _playing = null;
    final first = await nextBatch(5);
    _active = first.isNotEmpty;
    notifyListeners();
    return first;
  }

  /// The deck is about to load [source].
  void onTrackChange(String source) {
    final previous = _playing;
    if (previous?.source == source) return;
    if (previous != null && !_finished && _since.elapsed < _skipBefore) {
      final artist = _artistOf(previous.artist);
      _skips[artist] = (_skips[artist] ?? 0) + 1;
    }
    _playing = _songs[source];
    _finished = false;
    _since
      ..reset()
      ..start();
    if (_active != (_playing != null)) {
      _active = _playing != null;
      notifyListeners();
    }
    if (_playing case final song?) _remember(song);
  }

  void onTrackEnded(String source) {
    if (_playing case final song? when song.source == source && !_finished) {
      _finished = true;
      _enjoyed.add(song);
      if (_enjoyed.length > 12) _enjoyed.removeAt(0);
    }
  }

  /// No more of this artist until the next wave.
  void dislike(String artist) => _skips[_artistOf(artist)] = 2;

  Future<void> _remember(PlayableMedia song) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = spotifySongKey(song.title, song.artist);
      final recent = [
        ...(prefs.getStringList(_recentKey) ?? <String>[]).where(
          (other) => other != key,
        ),
        key,
      ];
      await prefs.setStringList(
        _recentKey,
        recent.sublist(max(0, recent.length - _recentLimit)),
      );
    } catch (error) {
      _log.w('Wave history not saved: $error');
    }
  }

  static String _artistOf(String artists) =>
      artists.split(',').first.trim().toLowerCase();

  static final _cyrillic = RegExp('[\u0400-\u04FF]');

  bool _speaks(PlayableMedia song) => switch (language) {
    WaveLanguage.any => true,
    WaveLanguage.russian => _cyrillic.hasMatch('${song.title}${song.artist}'),
    WaveLanguage.foreign => !_cyrillic.hasMatch('${song.title}${song.artist}'),
  };

  PlayableMedia _media(String uri, String name, String artist, String? image) =>
      PlayableMedia(
        id: uri,
        source: uri,
        title: name,
        artist: artist,
        artUri: image,
      );

  List<PlayableMedia> _favourites() => [
    for (final track in _loved())
      if (spotifyTrackId(track) case final id?)
        _media(
          'spotify:track:$id',
          track.name,
          track.artistName,
          track.coverUrl,
        ),
  ];

  /// Songs of public playlists that match the mood, known artists first.
  Future<List<PlayableMedia>> _fromPlaylists(Set<String> known) async {
    // With no mood chosen this only serves a listener who has no likes yet.
    final russian = mood == WaveMood.any ? ['русские хиты'] : mood.russian;
    final foreign = mood == WaveMood.any ? ['top hits'] : mood.foreign;
    final queries = [
      if (language != WaveLanguage.foreign) ...russian,
      if (language != WaveLanguage.russian) ...foreign,
    ];
    final pool = <PlayableMedia>[];
    for (final query in queries) {
      var songs = _moodPool[query];
      if (songs == null) {
        try {
          final found = await PlatformBridge.customSearchWithExtension(
            'spotify-web',
            query,
            options: {'filter': 'playlists', 'limit': 6},
          ).timeout(const Duration(seconds: 12));
          final ids = [
            for (final map in found)
              if (RegExp(r'[A-Za-z0-9]{22}$').stringMatch('${map['id']}')
                  case final id?)
                id,
          ]..shuffle(_random);
          final fetched = <PlayableMedia>[];
          for (final id in ids.take(2)) {
            final tracks = await SpotifyService.instance.playlistTracks(
              'spotify:playlist:$id',
            );
            fetched.addAll([
              for (final t in tracks)
                _media(t.uri, t.name, t.subtitle, t.image),
            ]);
          }
          songs = fetched;
          if (fetched.isNotEmpty) _moodPool[query] = fetched;
        } catch (error) {
          _log.w('Wave playlists for "$query" unavailable: $error');
          continue;
        }
      }
      pool.addAll(songs);
    }
    pool.shuffle(_random);
    return [
      ...pool.where((song) => known.contains(_artistOf(song.artist))),
      ...pool.where((song) => !known.contains(_artistOf(song.artist))),
    ];
  }

  Future<List<PlayableMedia>> _similar(
    List<PlayableMedia> favourites,
    int count,
  ) async {
    // Half the seeds from this session's full plays, the rest from likes.
    final seeds = [
      ...([..._enjoyed]..shuffle(_random)).take(2),
      ...([...favourites.where(_speaks)]..shuffle(_random)).take(2),
    ];
    if (seeds.isEmpty) return const [];
    return spotifyRadio(
      seeds,
      limit: count * 4,
      exclude: _songs.values.toList(),
    );
  }

  /// The next [count] songs of the wave.
  Future<List<PlayableMedia>> nextBatch(int count) async {
    if (!spotifyReady || count <= 0) return const [];
    final prefs = await SharedPreferences.getInstance();
    final recent = {...?prefs.getStringList(_recentKey)};
    final disliked = {...?prefs.getStringList('spotify_disliked')};
    final favourites = _favourites();
    final likedKeys = {
      for (final song in favourites)
        spotifySongKey(song.title, song.artist),
    };
    final known = {for (final song in favourites) _artistOf(song.artist)};
    final taken = {
      for (final song in _songs.values)
        spotifySongKey(song.title, song.artist),
    };

    bool fits(PlayableMedia song) =>
        _speaks(song) &&
        !disliked.contains(song.source) &&
        (_skips[_artistOf(song.artist)] ?? 0) < 2 &&
        !taken.contains(spotifySongKey(song.title, song.artist));
    bool fresh(PlayableMedia song) =>
        !recent.contains(spotifySongKey(song.title, song.artist));

    final List<PlayableMedia> other;
    if (mood != WaveMood.any) {
      other = await _fromPlaylists(known);
    } else {
      final similar = await _similar(favourites, count);
      other = similar.isNotEmpty ? similar : await _fromPlaylists(known);
    }
    final discoveries = [
      for (final song in other)
        if (fits(song) &&
            fresh(song) &&
            !likedKeys.contains(spotifySongKey(song.title, song.artist)))
          song,
    ];
    var liked = [...favourites.where(fits)]..shuffle(_random);
    // Liked songs not heard lately come first; the rest wait their turn.
    liked = [...liked.where(fresh), ...liked.where((s) => !fresh(s))];
    // Under a mood, only likes by artists that mood's playlists hold.
    if (mood != WaveMood.any) {
      final moody = {for (final song in other) _artistOf(song.artist)};
      liked = [
        for (final song in liked)
          if (moody.contains(_artistOf(song.artist))) song,
      ];
    }
    final share = switch (character) {
      WaveCharacter.favourite => 0.8,
      WaveCharacter.any => 0.35,
      WaveCharacter.unfamiliar => 0.0,
    };

    final batch = <PlayableMedia>[];
    var likedSoFar = 0;
    while (batch.length < count) {
      final wantLiked = likedSoFar < ((batch.length + 1) * share).round();
      var pool = wantLiked ? liked : discoveries;
      if (pool.isEmpty) {
        // "Unfamiliar" never falls back on likes.
        pool = character == WaveCharacter.unfamiliar
            ? discoveries
            : (wantLiked ? discoveries : liked);
      }
      if (pool.isEmpty) break;
      // Not the artist of either of the two songs just before.
      final near = {
        for (final song in batch.reversed.take(2)) _artistOf(song.artist),
      };
      var index = pool.indexWhere(
        (song) => !near.contains(_artistOf(song.artist)),
      );
      if (index < 0) index = 0;
      final song = pool.removeAt(index);
      if (!taken.add(spotifySongKey(song.title, song.artist))) continue;
      if (identical(pool, liked)) likedSoFar++;
      batch.add(song);
    }
    for (final song in batch) {
      _songs[song.source] = song;
    }
    _log.i(
      'Wave batch: ${batch.length} (liked $likedSoFar), '
      '${character.name}/${mood.name}/${language.name}',
    );
    return batch;
  }
}
