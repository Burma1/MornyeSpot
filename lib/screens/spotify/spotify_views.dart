import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/extension_provider.dart';
import 'package:mornye/widgets/track_detail_actions.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/screens/extension_collection_screens.dart';
import 'package:mornye/screens/library_tracks_folder_screen.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/spotify/spotify_service.dart';

/// Plays [tracks] in the app's own player.
void playSpotify(WidgetRef ref, List<SpotifyItem> tracks, [int index = 0]) {
  unawaited(
    ref.read(musicPlayerControllerProvider).playAll([
      for (final track in tracks)
        PlayableMedia(
          id: track.uri,
          source: track.uri,
          title: track.name,
          artist: track.subtitle,
          artUri: track.image,
          duration: track.durationMs > 0
              ? Duration(milliseconds: track.durationMs)
              : null,
        ),
    ], initialIndex: index),
  );
}

/// A track plays; an album, playlist or artist opens.
void openSpotifyItem(BuildContext context, WidgetRef ref, SpotifyItem item) {
  if (item.isTrack) {
    playSpotify(ref, [item]);
    return;
  }
  Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => _collectionPage(ref, item)),
  );
}

/// The same pages Search opens, when the Spotify extension can fill them.
/// Liked songs, and a missing extension, use the Web Player's own list.
Widget _collectionPage(WidgetRef ref, SpotifyItem item) {
  const extensionId = 'spotify-web';
  final installed = ref
      .read(extensionProvider)
      .extensions
      .any((e) => e.id == extensionId && e.enabled);
  if (item.path == '/collection/tracks') {
    return const LibraryTracksFolderScreen(mode: LibraryTracksFolderMode.loved);
  }
  final parts = item.uri.split(':');
  // Playlists open signed in: the extension cannot see private ones.
  if (installed && parts.length == 3 && parts[1] != 'playlist') {
    switch (parts[1]) {
      case 'album':
        return ExtensionAlbumScreen(
          extensionId: extensionId,
          albumId: parts[2],
          albumName: item.name,
          coverUrl: item.image,
        );
      case 'artist':
        return ExtensionArtistScreen(
          extensionId: extensionId,
          artistId: parts[2],
          artistName: item.name,
          coverUrl: item.image,
        );
    }
  }
  return SpotifyCollectionScreen(item);
}

double _bottomSpace(BuildContext context) =>
    MediaQuery.paddingOf(context).bottom + 180;

/// Spotify's Home, inline on the app's Home.
class SpotifyHomeSection extends StatefulWidget {
  const SpotifyHomeSection({super.key});

  @override
  State<SpotifyHomeSection> createState() => _SpotifyHomeSectionState();
}

class _SpotifyHomeSectionState extends State<SpotifyHomeSection> {
  final _spotify = SpotifyService.instance;

  @override
  void initState() {
    super.initState();
    unawaited(_spotify.open());
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        _spotify.loggedIn,
        _spotify.home,
        _spotify.error,
      ]),
      builder: (context, _) {
        final loggedIn = _spotify.loggedIn.value;
        final error = _spotify.error.value;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              title: Text(
                'Spotify',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              trailing: loggedIn
                  ? IconButton.filledTonal(
                      tooltip: 'Медиатека Spotify',
                      icon: const Icon(Icons.library_music_outlined),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const SpotifyScreen(),
                        ),
                      ),
                    )
                  : FilledButton(
                      onPressed: _spotify.login,
                      child: const Text('Войти'),
                    ),
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(error),
              ),
            if (loggedIn && _spotify.home.value.isEmpty)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              ),
            for (final shelf in _spotify.home.value) _Shelf(shelf),
          ],
        );
      },
    );
  }
}

class _Shelf extends StatelessWidget {
  const _Shelf(this.shelf);

  final SpotifyShelf shelf;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 12),
          child: Text(
            shelf.title,
            style: Theme.of(context).textTheme.titleLarge,
          ),
        ),
        SizedBox(
          height: 210,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: shelf.items.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (context, i) =>
                SizedBox(width: 144, child: _Cover(shelf.items[i])),
          ),
        ),
      ],
    );
  }
}

class _Cover extends ConsumerWidget {
  const _Cover(this.item);

  final SpotifyItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final round = item.uri.startsWith('spotify:artist:');
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => openSpotifyItem(context, ref, item),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 1,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(round ? 999 : 12),
              child: _Artwork(item.image),
            ),
          ),
          const SizedBox(height: 8),
          Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          Text(
            item.subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

class _Artwork extends StatelessWidget {
  const _Artwork(this.url);

  final String? url;

  @override
  Widget build(BuildContext context) {
    final fallback = ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: const Icon(Icons.music_note),
    );
    final url = this.url;
    if (url == null) return fallback;
    return Image.network(
      url,
      fit: BoxFit.cover,
      cacheWidth: 400,
      errorBuilder: (_, _, _) => fallback,
    );
  }
}

/// An album, playlist, artist or the liked songs.
class SpotifyCollectionScreen extends ConsumerStatefulWidget {
  const SpotifyCollectionScreen(this.item, {super.key});

  final SpotifyItem item;

  @override
  ConsumerState<SpotifyCollectionScreen> createState() =>
      _SpotifyCollectionScreenState();
}

class _SpotifyCollectionScreenState
    extends ConsumerState<SpotifyCollectionScreen> {
  final _spotify = SpotifyService.instance;
  Future<List<SpotifyItem>>? _playlist;

  bool get _isPlaylist => widget.item.uri.contains(':playlist:');

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    if (_isPlaylist) {
      final id = widget.item.uri.split(':').last;
      _playlist = _spotify.playlistTracks('spotify:playlist:$id');
    } else {
      unawaited(_spotify.browse(widget.item.path));
    }
  }

  Track _trackOf(SpotifyItem item) => Track(
    id: item.uri,
    name: item.name,
    artistName: item.subtitle,
    albumName: '',
    coverUrl: item.image,
    duration: item.durationMs ~/ 1000,
    source: 'spotify-web',
  );

  Widget _list(List<SpotifyItem> tracks, {Widget? status}) {
    final item = widget.item;
    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.only(bottom: _bottomSpace(context)),
      itemCount: tracks.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                SizedBox.square(
                  dimension: 220,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: _Artwork(item.image),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  tracks.isEmpty
                      ? item.subtitle
                      : '${item.subtitle} · треков: ${tracks.length}',
                ),
                const SizedBox(height: 12),
                ?status,
                if (tracks.isNotEmpty)
                  Wrap(
                    spacing: 12,
                    children: [
                      FilledButton.icon(
                        onPressed: () => playSpotify(ref, tracks),
                        icon: const Icon(Icons.play_arrow),
                        label: const Text('Слушать'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: () =>
                            playSpotify(ref, [...tracks]..shuffle()),
                        icon: const Icon(Icons.shuffle),
                        label: const Text('Перемешать'),
                      ),
                    ],
                  ),
              ],
            ),
          );
        }
        final track = tracks[index - 1];
        return ListTile(
          leading: SizedBox.square(
            dimension: 48,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: _Artwork(track.image ?? item.image),
            ),
          ),
          title: Text(
            track.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            track.subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: IconButton(
            tooltip: 'Скачать',
            icon: const Icon(Icons.download_outlined),
            onPressed: () => downloadSingleTrack(context, ref, _trackOf(track)),
          ),
          onTap: () => playSpotify(ref, tracks, index - 1),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    return Scaffold(
      appBar: AppBar(title: Text(item.name)),
      body: _isPlaylist
          ? RefreshIndicator(
              onRefresh: () async {
                setState(_load);
                // The page itself shows a failure.
                await _playlist?.then<void>((_) {}, onError: (Object _) {});
              },
              child: FutureBuilder<List<SpotifyItem>>(
                future: _playlist,
                builder: (context, snapshot) => _list(
                  snapshot.data ?? const [],
                  status: snapshot.connectionState != ConnectionState.done
                      ? const CircularProgressIndicator()
                      : snapshot.hasError
                      ? Column(
                          children: [
                            Text(
                              'Не удалось открыть плейлист:\n${snapshot.error}',
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 8),
                            FilledButton(
                              onPressed: () => setState(_load),
                              child: const Text('Повторить'),
                            ),
                          ],
                        )
                      : (snapshot.data?.isEmpty ?? true)
                      ? const Text('В плейлисте нет треков')
                      : null,
                ),
              ),
            )
          : ValueListenableBuilder<Map<String, List<SpotifyItem>>>(
              valueListenable: _spotify.collections,
              builder: (context, collections, _) {
                final tracks =
                    collections[item.path] ?? const <SpotifyItem>[];
                return _list(
                  tracks,
                  status: tracks.isEmpty
                      ? const CircularProgressIndicator()
                      : null,
                );
              },
            ),
    );
  }
}

/// The library; searching is the Search tab's job.
class SpotifyScreen extends ConsumerStatefulWidget {
  const SpotifyScreen({super.key});

  @override
  ConsumerState<SpotifyScreen> createState() => _SpotifyScreenState();
}

class _SpotifyScreenState extends ConsumerState<SpotifyScreen> {
  final _spotify = SpotifyService.instance;

  Future<void> _diagnose() async {
    final report = await _spotify.diagnose();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Диагностика Spotify'),
        content: SingleChildScrollView(child: SelectableText(report)),
        actions: [
          TextButton(
            onPressed: () => Clipboard.setData(ClipboardData(text: report)),
            child: const Text('Копировать'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
          title: const Text('Spotify'),
          actions: [
            IconButton(
              tooltip: 'Диагностика',
              icon: const Icon(Icons.info_outline),
              onPressed: _diagnose,
            ),
            IconButton(
              tooltip: 'Обновить',
              icon: const Icon(Icons.refresh),
              onPressed: _spotify.reload,
            ),
            IconButton(
              tooltip: 'Выйти из Spotify',
              icon: const Icon(Icons.logout),
              onPressed: () async {
                await _spotify.logout();
                if (context.mounted) Navigator.of(context).pop();
              },
            ),
          ],
        ),
        body: ValueListenableBuilder<List<SpotifyShelf>>(
              valueListenable: _spotify.library,
              builder: (context, shelves, _) {
                final items = [for (final shelf in shelves) ...shelf.items];
                return GridView.builder(
                  padding: EdgeInsets.fromLTRB(
                    16,
                    16,
                    16,
                    _bottomSpace(context),
                  ),
                  gridDelegate:
                      const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 180,
                        mainAxisSpacing: 16,
                        crossAxisSpacing: 12,
                        childAspectRatio: 0.72,
                      ),
                  itemCount: items.length,
                  itemBuilder: (context, index) => _Cover(items[index]),
                );
              },
            ),
    );
  }
}
