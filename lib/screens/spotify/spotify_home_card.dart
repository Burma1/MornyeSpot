import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/screens/spotify/spotify_screen.dart';
import 'package:mornye/services/spotify/spotify_service.dart';

/// Home's way into Spotify. Also keeps the two players from sounding at once.
class SpotifyHomeCard extends ConsumerWidget {
  const SpotifyHomeCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final spotify = SpotifyService.instance;
    ref.listen<bool>(playbackPlayingProvider, (_, playing) {
      if (playing) unawaited(spotify.pause());
    });
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        leading: const Icon(Icons.graphic_eq),
        title: const Text('Spotify'),
        subtitle: const Text('Главная, поиск и стриминг'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () {
          unawaited(
            ref.read(musicPlayerControllerProvider).togglePlayPause(true),
          );
          Navigator.of(context, rootNavigator: true).push(
            MaterialPageRoute<void>(builder: (_) => const SpotifyScreen()),
          );
        },
      ),
    );
  }
}
