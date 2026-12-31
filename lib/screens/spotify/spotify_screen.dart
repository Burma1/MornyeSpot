import 'package:material_ui/material_ui.dart';
import 'package:mornye/services/spotify/spotify_service.dart';

/// Spotify Home, Search and Library in the app's own theme.
class SpotifyScreen extends StatefulWidget {
  const SpotifyScreen({super.key});

  @override
  State<SpotifyScreen> createState() => _SpotifyScreenState();
}

class _SpotifyScreenState extends State<SpotifyScreen> {
  final _spotify = SpotifyService.instance;

  @override
  void initState() {
    super.initState();
    _spotify.open();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: _spotify.loggedIn,
      builder: (context, loggedIn, _) => DefaultTabController(
        length: 3,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Spotify'),
            actions: [
              if (loggedIn) ...[
                IconButton(
                  tooltip: 'Обновить',
                  icon: const Icon(Icons.refresh),
                  onPressed: _spotify.reload,
                ),
                IconButton(
                  tooltip: 'Выйти из Spotify',
                  icon: const Icon(Icons.logout),
                  onPressed: _spotify.logout,
                ),
              ],
            ],
            bottom: loggedIn
                ? const TabBar(
                    tabs: [
                      Tab(text: 'Главная'),
                      Tab(text: 'Поиск'),
                      Tab(text: 'Медиатека'),
                    ],
                  )
                : null,
          ),
          body: Column(
            children: [
              ValueListenableBuilder<String?>(
                valueListenable: _spotify.error,
                builder: (context, error, _) => error == null
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(
                          error,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
              ),
              Expanded(
                child: loggedIn
                    ? TabBarView(
                        children: [
                          _Shelves(_spotify.home, empty: 'Загружаем главную…'),
                          Column(
                            children: [
                              Padding(
                                padding: const EdgeInsets.all(16),
                                child: TextField(
                                  textInputAction: TextInputAction.search,
                                  decoration: const InputDecoration(
                                    prefixIcon: Icon(Icons.search),
                                    hintText: 'Что послушать?',
                                  ),
                                  onSubmitted: (value) {
                                    if (value.trim().isNotEmpty) {
                                      _spotify.find(value.trim());
                                    }
                                  },
                                ),
                              ),
                              Expanded(
                                child: _Shelves(
                                  _spotify.search,
                                  empty: 'Результаты появятся здесь',
                                ),
                              ),
                            ],
                          ),
                          _Shelves(
                            _spotify.library,
                            grid: true,
                            empty: 'Загружаем медиатеку…',
                          ),
                        ],
                      )
                    : Center(
                        child: FilledButton.icon(
                          onPressed: _spotify.login,
                          icon: const Icon(Icons.login),
                          label: const Text('Войти в Spotify'),
                        ),
                      ),
              ),
            ],
          ),
          bottomNavigationBar: const _SpotifyPlayerBar(),
        ),
      ),
    );
  }
}

class _Shelves extends StatelessWidget {
  const _Shelves(this.shelves, {required this.empty, this.grid = false});

  final ValueNotifier<List<SpotifyShelf>> shelves;
  final String empty;
  final bool grid;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<List<SpotifyShelf>>(
      valueListenable: shelves,
      builder: (context, value, _) {
        if (value.isEmpty) return Center(child: Text(empty));
        if (grid) {
          final items = [for (final shelf in value) ...shelf.items];
          return GridView.builder(
            padding: const EdgeInsets.all(16),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 180,
              mainAxisSpacing: 16,
              crossAxisSpacing: 12,
              childAspectRatio: 0.72,
            ),
            itemCount: items.length,
            itemBuilder: (context, index) => _Cover(items[index]),
          );
        }
        return ListView.builder(
          padding: const EdgeInsets.only(bottom: 16),
          itemCount: value.length,
          itemBuilder: (context, index) {
            final shelf = value[index];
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
          },
        );
      },
    );
  }
}

class _Cover extends StatelessWidget {
  const _Cover(this.item);

  final SpotifyItem item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final round = item.uri.startsWith('spotify:artist:');
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => SpotifyService.instance.play(item.uri),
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
            style: theme.textTheme.bodySmall,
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

class _SpotifyPlayerBar extends StatelessWidget {
  const _SpotifyPlayerBar();

  @override
  Widget build(BuildContext context) {
    final spotify = SpotifyService.instance;
    return ValueListenableBuilder<SpotifyState?>(
      valueListenable: spotify.state,
      builder: (context, state, _) {
        if (state == null) return const SizedBox.shrink();
        final max = state.durationMs.toDouble();
        return Material(
          color: Theme.of(context).colorScheme.surfaceContainer,
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (max > 0)
                  Slider(
                    max: max,
                    value: state.positionMs.toDouble().clamp(0, max).toDouble(),
                    onChanged: (_) {},
                    onChangeEnd: (value) => spotify.seek(value.round()),
                  ),
                ListTile(
                  leading: SizedBox.square(
                    dimension: 48,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: _Artwork(state.image),
                    ),
                  ),
                  title: Text(
                    state.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    state.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Назад',
                        icon: const Icon(Icons.skip_previous),
                        onPressed: spotify.previous,
                      ),
                      IconButton.filled(
                        tooltip: state.playing ? 'Пауза' : 'Играть',
                        icon: Icon(
                          state.playing ? Icons.pause : Icons.play_arrow,
                        ),
                        onPressed: state.playing
                            ? spotify.pause
                            : spotify.resume,
                      ),
                      IconButton(
                        tooltip: 'Дальше',
                        icon: const Icon(Icons.skip_next),
                        onPressed: spotify.next,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
