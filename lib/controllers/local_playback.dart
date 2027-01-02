import 'package:mornye/screens/spotify/spotify_views.dart';
import 'package:mornye/services/spotify/spotify_radio.dart';
import 'package:mornye/services/spotify/spotify_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/download_queue_provider.dart';
import 'package:mornye/providers/local_library_provider.dart';
import 'package:mornye/providers/playback_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/utils/file_access.dart';
import 'package:mornye/widgets/app_snack_bar.dart';

/// Plays [track] from download history or the local library when a matching
/// file already exists on disk.
///
/// With [queue], the album or playlist holding [track] at [queueIndex], a
/// local hit plays the whole list from there, skipping songs with no file.
///
/// Returns true when playback started (or when an error was surfaced to the
/// user), so callers can skip enqueueing a download; returns false when no
/// local copy is available. A history entry whose file is surely gone is
/// pruned as a side effect.
/// The Spotify URI [track] can be streamed by, if signed in.
String? spotifyStreamUri(Track track) {
  if (!SpotifyService.supported || !SpotifyService.instance.loggedIn.value) {
    return null;
  }
  if (track.id.startsWith('spotify:track:')) return track.id;
  // The extension may hand over `ID` or `spotify:ID`.
  final id = track.id.replaceFirst('spotify:', '');
  final bare = RegExp(r'^[A-Za-z0-9]{22}$').hasMatch(id);
  return bare && (track.source?.startsWith('spotify') ?? false)
      ? 'spotify:track:$id'
      : null;
}

/// Plays the local copy of [track], or else streams it from Spotify.
Future<bool> playLocalIfAvailable(
  BuildContext context,
  WidgetRef ref,
  Track track, {
  List<Track>? queue,
  int queueIndex = 0,
}) async {
  final local = await _playLocalCopy(
    context,
    ref,
    track,
    queue: queue,
    queueIndex: queueIndex,
  );
  if (local || !spotifyReady || !context.mounted) return local;
  await streamFromSpotify(
    context,
    ref,
    track,
    queue: queue,
    queueIndex: queueIndex,
  );
  return true;
}

/// Streams [track], with the rest of [queue] after it. A song that came from
/// another catalogue is found in Spotify by name.
Future<void> streamFromSpotify(
  BuildContext context,
  WidgetRef ref,
  Track track, {
  List<Track>? queue,
  int queueIndex = 0,
}) async {
  var uri = spotifyStreamUri(track);
  try {
    uri ??= await findSpotifyUri(
      track.name,
      track.artistName,
      isrc: track.isrc,
    );
  } catch (_) {
    uri = null;
  }
  if (!context.mounted) return;
  if (uri == null) {
    showAppSnackBar(
      context,
      content: Text('Не нашлось в Spotify: ${track.name}'),
    );
    return;
  }
  var list = queue ?? [track];
  var start =
      queueIndex >= 0 && queueIndex < list.length && list[queueIndex].id == track.id
      ? queueIndex
      : list.indexWhere((entry) => entry.id == track.id);
  if (start < 0) {
    list = [track];
    start = 0;
  }
  playSpotify(ref, [
    for (final (index, entry) in list.indexed)
      SpotifyItem(
        uri: index == start
            ? uri
            : spotifyStreamUri(entry) ??
                  spotifyLookupSource(
                    entry.name,
                    entry.artistName,
                    entry.isrc,
                  ),
        name: entry.name,
        subtitle: entry.artistName,
        image: entry.coverUrl,
        durationMs: entry.duration * 1000,
      ),
  ], start);
}

Future<bool> _playLocalCopy(
  BuildContext context,
  WidgetRef ref,
  Track track, {
  List<Track>? queue,
  int queueIndex = 0,
}) async {
  final historyNotifier = ref.read(downloadHistoryProvider.notifier);
  final playsQueue =
      queue != null &&
      queue.length > 1 &&
      queueIndex >= 0 &&
      queueIndex < queue.length &&
      queue[queueIndex].id == track.id;
  Future<void> playQueue(String path) => ref
      .read(playbackProvider.notifier)
      .playTrackList(queue!, startIndex: queueIndex, startPath: path);

  try {
    DownloadHistoryItem? historyItem = await historyNotifier
        .getBySpotifyIdAsync(track.id);
    final isrc = track.isrc?.trim();
    historyItem ??= (isrc != null && isrc.isNotEmpty)
        ? await historyNotifier.getByIsrcAsync(isrc)
        : null;
    historyItem ??= await historyNotifier.findByTrackAndArtistAsync(
      track.name,
      track.artistName,
    );

    if (historyItem != null) {
      final path = await fileExists(historyItem.filePath)
          ? historyItem.filePath
          : await historyNotifier.settleMissingDownload(historyItem);
      if (path != null && playsQueue) {
        await playQueue(path);
        return true;
      }
      if (path != null) {
        await ref
            .read(playbackProvider.notifier)
            .playLocalPath(
              path: path,
              title: track.name,
              artist: track.artistName,
              album: track.albumName,
              genre: historyItem.genre ?? track.genre,
              coverUrl: track.coverUrl ?? '',
            );
        return true;
      }
    }

    if (!ref.read(settingsProvider).localLibraryEnabled) return false;
    final localItem = await ref
        .read(localLibraryProvider.notifier)
        .findExistingAsync(
          isrc: isrc,
          trackName: track.name,
          artistName: track.artistName,
        );

    if (localItem != null && await fileExists(localItem.filePath)) {
      if (playsQueue) {
        await playQueue(localItem.filePath);
        return true;
      }
      await ref
          .read(playbackProvider.notifier)
          .playLocalPath(
            path: localItem.filePath,
            title: localItem.trackName,
            artist: localItem.artistName,
            album: localItem.albumName,
            genre: localItem.genre ?? track.genre,
            coverUrl: localItem.coverPath ?? track.coverUrl ?? '',
          );
      return true;
    }
  } catch (e) {
    if (context.mounted) showCannotOpenFileSnackBar(context, e);
    return true;
  }

  return false;
}
