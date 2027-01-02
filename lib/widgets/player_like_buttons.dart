import 'dart:async';

import 'package:mornye/services/spotify/spotify_radio.dart';
import 'package:mornye/services/spotify/spotify_wave.dart';
import 'package:audio_service/audio_service.dart' show MediaItem;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/widgets/player_collection_actions.dart';

/// Dislike and like on either side of the playing song's name.
class PlayerDislikeButton extends ConsumerWidget {
  const PlayerDislikeButton({super.key, required this.item});

  final MediaItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) => IconButton.filledTonal(
    tooltip: 'Не нравится',
    icon: const Icon(Icons.thumb_down_outlined),
    onPressed: () async {
      final player = ref.read(musicPlayerControllerProvider);
      if (readPlayerItemLoved(ref, item)) {
        await togglePlayerItemLoved(context, ref, item);
      }
      SpotifyWave.instance.dislike(item.artist ?? '');
      await player.next();
      unawaited(
        dislikeOnSpotify(item.id, item.title, item.artist ?? ''),
      );
    },
  );
}

class PlayerLikeButton extends ConsumerWidget {
  const PlayerLikeButton({super.key, required this.item});

  final MediaItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final loved = watchPlayerItemLoved(ref, item);
    return IconButton.filledTonal(
      tooltip: 'Нравится',
      icon: Icon(loved ? Icons.favorite : Icons.favorite_border),
      onPressed: () => togglePlayerItemLoved(context, ref, item),
    );
  }
}
