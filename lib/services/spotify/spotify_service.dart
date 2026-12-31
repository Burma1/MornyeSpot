import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class SpotifyItem {
  const SpotifyItem(this.uri, this.name, this.subtitle, this.image);

  final String uri;
  final String name;
  final String subtitle;
  final String? image;
}

class SpotifyShelf {
  const SpotifyShelf(this.title, this.items);

  final String title;
  final List<SpotifyItem> items;
}

class SpotifyState {
  const SpotifyState({
    required this.title,
    required this.artist,
    required this.image,
    required this.playing,
    required this.positionMs,
    required this.durationMs,
  });

  final String title;
  final String artist;
  final String? image;
  final bool playing;
  final int positionMs;
  final int durationMs;
}

/// The native Spotify Web Player (android/.../spotify).
class SpotifyService {
  SpotifyService._() {
    _channel.setMethodCallHandler(_onEvent);
  }

  static final SpotifyService instance = SpotifyService._();
  static const _channel = MethodChannel('com.zarz.mornye/spotify');

  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  final loggedIn = ValueNotifier<bool>(false);
  final state = ValueNotifier<SpotifyState?>(null);
  final home = ValueNotifier<List<SpotifyShelf>>(const []);
  final library = ValueNotifier<List<SpotifyShelf>>(const []);
  final search = ValueNotifier<List<SpotifyShelf>>(const []);
  final error = ValueNotifier<String?>(null);

  Future<void> open() async {
    loggedIn.value = await _invoke<bool>('isLoggedIn') ?? false;
    await _invoke<void>('open');
  }

  Future<void> login() => _invoke<void>('login');
  Future<void> logout() => _invoke<void>('logout');
  Future<void> reload() => _invoke<void>('reload');
  Future<void> play(String uri) => _invoke<void>('play', {'uri': uri});
  Future<void> resume() => _invoke<void>('resume');
  Future<void> pause() => _invoke<void>('pause');
  Future<void> next() => _invoke<void>('next');
  Future<void> previous() => _invoke<void>('previous');
  Future<void> seek(int ms) => _invoke<void>('seek', {'ms': ms});

  Future<void> find(String query) {
    search.value = const [];
    return _invoke<void>('search', {'query': query});
  }

  Future<T?> _invoke<T>(String method, [Map<String, Object>? arguments]) async {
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
      case 'login':
        loggedIn.value = data == true;
        state.value = null;
        home.value = const [];
        library.value = const [];
        search.value = const [];
      case 'error':
        error.value = data as String;
      case 'state':
        final map = data as Map<String, dynamic>;
        state.value = SpotifyState(
          title: map['title'] as String,
          artist: map['artist'] as String? ?? '',
          image: map['image'] as String?,
          playing: map['playing'] == true,
          positionMs: (map['positionMs'] as num?)?.toInt() ?? 0,
          durationMs: (map['durationMs'] as num?)?.toInt() ?? 0,
        );
      case 'shelves':
        final map = data as Map<String, dynamic>;
        final shelves = [
          for (final shelf in map['shelves'] as List<dynamic>)
            SpotifyShelf((shelf as Map<String, dynamic>)['title'] as String, [
              for (final item in shelf['items'] as List<dynamic>)
                SpotifyItem(
                  (item as Map<String, dynamic>)['uri'] as String,
                  item['name'] as String,
                  item['subtitle'] as String? ?? '',
                  item['image'] as String?,
                ),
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
