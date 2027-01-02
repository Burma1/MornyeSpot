import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:mornye/utils/logger.dart';

class SpotifyItem {
  const SpotifyItem({
    required this.uri,
    required this.name,
    required this.subtitle,
    this.image,
    this.durationMs = 0,
  });

  factory SpotifyItem.fromMap(Map<String, dynamic> map) => SpotifyItem(
    uri: map['uri'] as String,
    name: map['name'] as String,
    subtitle: map['subtitle'] as String? ?? '',
    image: map['image'] as String?,
    durationMs: (map['durationMs'] as num?)?.toInt() ?? 0,
  );

  final String uri;
  final String name;
  final String subtitle;
  final String? image;
  final int durationMs;

  bool get isTrack => uri.startsWith('spotify:track:');

  /// The web player's page for this item.
  String get path {
    if (RegExp(r'collection(:tracks)?$').hasMatch(uri)) {
      return '/collection/tracks';
    }
    final parts = uri.split(':');
    return '/${parts[1]}/${parts.last}';
  }
}

class SpotifyShelf {
  const SpotifyShelf(this.title, this.items);

  final String title;
  final List<SpotifyItem> items;
}

/// The native Spotify Web Player (android/.../spotify).
class SpotifyService {
  SpotifyService._() {
    _channel.setMethodCallHandler(_onEvent);
  }

  static final SpotifyService instance = SpotifyService._();
  static final _log = AppLogger('Spotify');
  static const _channel = MethodChannel('com.zarz.mornye/spotify');

  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  final loggedIn = ValueNotifier<bool>(false);
  final home = ValueNotifier<List<SpotifyShelf>>(const []);
  final library = ValueNotifier<List<SpotifyShelf>>(const []);
  final search = ValueNotifier<List<SpotifyShelf>>(const []);

  /// Track lists by web player path.
  final collections = ValueNotifier<Map<String, List<SpotifyItem>>>(const {});
  final error = ValueNotifier<String?>(null);

  final _player = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get playerEvents => _player.stream;

  Future<void> open() async {
    loggedIn.value = await _quiet<bool>('isLoggedIn') ?? false;
    await _quiet<void>('open');
  }

  Future<void> login() => _quiet<void>('login');
  Future<void> logout() => _quiet<void>('logout');
  Future<void> reload() => _quiet<void>('reload');
  Future<void> browse(String path) => _quiet<void>('browse', {'path': path});
  Future<void> pause() => _quiet<void>('pause');
  Future<void> seek(int ms) => _quiet<void>('seek', {'ms': ms});

  Future<void> find(String query) {
    search.value = const [];
    return _quiet<void>('search', {'query': query});
  }

  /// Throws a [PlatformException] that says why the track did not start.
  /// Mirrors a Love in the app to Spotify's Liked Songs. False if not saved.
  Future<bool> setLiked(String uri, bool liked) async {
    try {
      await _channel.invokeMethod<void>('like', {'uri': uri, 'liked': liked});
      return true;
    } on PlatformException catch (e) {
      _log.e('like $uri failed: ${e.message}');
    } on MissingPluginException {
      // No native side on this platform.
    }
    return false;
  }

  /// Every track of a playlist. Throws when it cannot be read.
  Future<List<SpotifyItem>> playlistTracks(String uri) async {
    final json = await _channel.invokeMethod<String>('playlist', {'uri': uri});
    return [
      for (final raw in jsonDecode(json ?? '[]') as List<dynamic>)
        SpotifyItem(
          uri: raw['uri'] as String,
          name: raw['name'] as String,
          subtitle: raw['subtitle'] as String? ?? '',
          image: raw['image'] as String?,
          durationMs: (raw['durationMs'] as num?)?.toInt() ?? 0,
        ),
    ];
  }

  /// Tells Spotify not to suggest [uri]. False if it was not saved.
  Future<bool> setBanned(String uri, bool banned) async {
    try {
      await _channel.invokeMethod<void>('ban', {'uri': uri, 'banned': banned});
      return true;
    } on PlatformException catch (e) {
      _log.e('ban $uri failed: ${e.message}');
    } on MissingPluginException {
      // No native side on this platform.
    }
    return false;
  }

  Future<void> refreshLogin() async {
    loggedIn.value = await _quiet<bool>('isLoggedIn') ?? false;
  }

  /// All of Liked Songs as `{account, tracks}`, or null if any page failed.
  Future<Map<String, dynamic>?> likedAll() async {
    try {
      final json = await _channel.invokeMethod<String>('likedAll');
      return json == null ? null : jsonDecode(json) as Map<String, dynamic>;
    } on PlatformException catch (e) {
      _log.e('liked sync failed: ${e.message}');
    } on MissingPluginException {
      // No native side on this platform.
    }
    return null;
  }

  Future<void> play(String uri, int positionMs) async {
    try {
      await _channel.invokeMethod<void>('play', {
        'uri': uri,
        'positionMs': positionMs,
      });
    } on PlatformException catch (e) {
      // The player shows a generic text for timeouts; keep the real reason.
      _log.e('play $uri failed: ${e.message}');
      rethrow;
    }
  }

  Future<String> diagnose() async =>
      await _quiet<String>('diagnose') ?? error.value ?? 'Нет ответа';

  Future<T?> _quiet<T>(String method, [Map<String, Object>? arguments]) async {
    error.value = null;
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException catch (e) {
      error.value = e.message ?? e.code;
    } on MissingPluginException {
      error.value = 'Spotify недоступен на этой платформе';
    }
    return null;
  }

  Future<void> _onEvent(MethodCall call) async {
    final data = jsonDecode(call.arguments as String);
    switch (call.method) {
      case 'log':
        _log.i(data as String);
      case 'login':
        loggedIn.value = data == true;
        home.value = const [];
        library.value = const [];
        search.value = const [];
        collections.value = const {};
      case 'error':
        error.value = data as String;
        _log.e(data);
      case 'player':
        _player.add(data as Map<String, dynamic>);
      case 'collection':
        final map = data as Map<String, dynamic>;
        final path = map['path'] as String;
        final tracks = [
          for (final track in map['tracks'] as List<dynamic>)
            SpotifyItem.fromMap(track as Map<String, dynamic>),
        ];
        // A later first page must not replace the whole list.
        if (tracks.length >= (collections.value[path]?.length ?? 0)) {
          collections.value = {...collections.value, path: tracks};
        }
      case 'shelves':
        final map = data as Map<String, dynamic>;
        _log.i('shelves received: ${map['kind']}');
        final shelves = [
          for (final shelf in map['shelves'] as List<dynamic>)
            SpotifyShelf((shelf as Map<String, dynamic>)['title'] as String, [
              for (final item in shelf['items'] as List<dynamic>)
                SpotifyItem.fromMap(item as Map<String, dynamic>),
            ]),
        ];
        switch (map['kind']) {
          case 'home':
            home.value = shelves;
          case 'library':
            library.value = shelves;
          case 'search':
            search.value = shelves;
        }
    }
  }
}
