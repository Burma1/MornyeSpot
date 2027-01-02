import 'dart:async';

import 'package:mornye/services/playback_deck.dart';
import 'package:mornye/services/spotify/spotify_radio.dart';
import 'package:mornye/services/spotify/spotify_service.dart';
import 'package:mornye/services/spotify/spotify_wave.dart';
import 'package:mornye/services/switching_playback_deck.dart';

/// Sends `spotify:` sources to the Web Player and everything else to the
/// app's own engine, so Spotify plays in Mornye's player and queue.
class SpotifyRoutingDeck extends SwitchingPlaybackDeck {
  SpotifyRoutingDeck(PlaybackDeck primary)
    : super(primary: primary, createAlternate: SpotifyPlaybackDeck.new);

  @override
  bool wantsAlternate(DeckSource? source) =>
      source?.location.startsWith('spotify:') ?? false;

  @override
  bool get reloadsOnChange => false;

  @override
  bool get routesEachSource => true;

  @override
  String get switchName => 'Spotify';
}

class SpotifyPlaybackDeck implements PlaybackDeck {
  SpotifyPlaybackDeck() {
    _events = SpotifyService.instance.playerEvents.listen(_onEvent);
  }

  late final StreamSubscription<Map<String, dynamic>> _events;
  final _states = StreamController<PlaybackDeckState>.broadcast();
  final _durations = StreamController<Duration>.broadcast();
  final _positions = StreamController<Duration>.broadcast();
  final _completions = StreamController<void>.broadcast();

  String? _uri;

  /// What the Web Player was asked for: [_uri] unless that is a lookup.
  String? _track;
  PlaybackDeckState _state = PlaybackDeckState.stopped;
  Duration _position = Duration.zero;
  Duration? _duration;
  final _since = Stopwatch();
  DateTime _commandAt = DateTime(0);
  Timer? _timer;
  int _revision = 0;

  Duration get _now => _state == PlaybackDeckState.playing
      ? _position + _since.elapsed
      : _position;

  void _moveTo(Duration position) {
    _position = position;
    _since
      ..reset()
      ..start();
  }

  void _setState(PlaybackDeckState state) {
    if (_state == state || _state == PlaybackDeckState.disposed) return;
    _moveTo(_now);
    _state = state;
    _states.add(state);
  }

  void _onEvent(Map<String, dynamic> event) {
    if (_uri == null || event['uri'] != _track) return;
    final length = (event['durationMs'] as num?)?.toInt() ?? 0;
    if (length > 0 && length != _duration?.inMilliseconds) {
      _duration = Duration(milliseconds: length);
      _durations.add(_duration!);
    }
    if (event['ended'] == true) {
      SpotifyWave.instance.onTrackEnded(_uri!);
      _setState(PlaybackDeckState.completed);
      _completions.add(null);
      return;
    }
    // The page may still report the state from before our last command.
    if (DateTime.now().difference(_commandAt).inMilliseconds < 1500) return;
    _moveTo(Duration(milliseconds: (event['positionMs'] as num).toInt()));
    if (event['playing'] == true) {
      if (_state == PlaybackDeckState.paused) {
        _setState(PlaybackDeckState.playing);
      }
    } else if (_state == PlaybackDeckState.playing) {
      _setState(PlaybackDeckState.paused);
    }
  }

  void _load(String uri) {
    _revision++;
    SpotifyWave.instance.onTrackChange(uri);
    _uri = uri;
    _track = uri.startsWith('spotify:find:') ? null : uri;
    _duration = null;
    _moveTo(Duration.zero);
    _setState(PlaybackDeckState.stopped);
  }

  @override
  PlaybackDeckState get state => _state;
  @override
  bool get isDirect => false;
  @override
  PlaybackTempoSupport get tempoSupport => PlaybackTempoSupport.none;
  @override
  bool get needsSourceReload => false;
  @override
  Stream<PlaybackDeckState> get onPlayerStateChanged => _states.stream;
  @override
  Stream<Duration> get onDurationChanged => _durations.stream;
  @override
  Stream<Duration> get onPositionChanged => _positions.stream;
  @override
  Stream<void> get onPlayerComplete => _completions.stream;

  @override
  void startPositionUpdates(Duration interval, {bool Function()? wanted}) {
    _timer?.cancel();
    _timer = Timer.periodic(interval, (_) {
      if (_state == PlaybackDeckState.playing && (wanted?.call() ?? true)) {
        _positions.add(_now);
      }
    });
  }

  @override
  Future<void> configureOutput() async {}
  // The Web Player owns its volume, speed and equalizer.
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> setPlaybackRate(double rate) async {}

  @override
  Future<void> setNetworkSource(String url, {bool arriving = false}) async =>
      _load(url);

  @override
  Future<void> setFileSource(
    String path, {
    bool preferBitPerfect = false,
    bool directUsb = false,
    bool allowDop = false,
    bool requiresDsd = false,
    bool allowFixedVolume = false,
    bool dapExclusive = false,
    int usbMaxSampleRate = 0,
    bool usbDitherHighPass = false,
  }) async => _load(path);

  @override
  Future<void> cancelPreparation() async => _revision++;

  @override
  Future<void> resume() async {
    final uri = _uri;
    if (uri == null) return;
    final revision = ++_revision;
    final from = _state == PlaybackDeckState.completed ? Duration.zero : _now;
    _commandAt = DateTime.now();
    try {
      final track = await resolveSpotifySource(uri);
      if (revision != _revision) return;
      _track = track;
      await SpotifyService.instance.play(track, from.inMilliseconds);
    } catch (_) {
      if (revision == _revision) rethrow;
    }
    if (revision != _revision) return;
    _commandAt = DateTime.now();
    _moveTo(from);
    _setState(PlaybackDeckState.playing);
  }

  @override
  Future<void> pause() async {
    _revision++;
    _commandAt = DateTime.now();
    await SpotifyService.instance.pause();
    _setState(PlaybackDeckState.paused);
  }

  @override
  Future<void> seek(Duration position) async {
    _moveTo(position);
    _commandAt = DateTime.now();
    await SpotifyService.instance.seek(position.inMilliseconds);
    _positions.add(position);
  }

  @override
  Future<void> stop() async {
    _revision++;
    final active =
        _state == PlaybackDeckState.playing ||
        _state == PlaybackDeckState.paused;
    if (active) await SpotifyService.instance.pause();
    _setState(PlaybackDeckState.stopped);
    _moveTo(Duration.zero);
  }

  @override
  Future<bool> setNextDeck(PlaybackDeck? next) async => false;
  @override
  Future<Duration?> getCurrentPosition() async => _now;
  @override
  Future<Duration?> getDuration() async => _duration;

  @override
  Future<void> dispose() async {
    await stop();
    _state = PlaybackDeckState.disposed;
    _timer?.cancel();
    await _events.cancel();
    await _states.close();
    await _durations.close();
    await _positions.close();
    await _completions.close();
  }
}
