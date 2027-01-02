import 'dart:async';
import 'dart:math';

import 'package:audio_service/audio_service.dart' show AudioServiceRepeatMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/services/spotify/spotify_service.dart';
import 'package:mornye/services/spotify/spotify_wave.dart';
import 'package:mornye/widgets/app_snack_bar.dart';

/// "Моя волна" at the top of Home: one button for an endless personal stream.
class WaveCard extends ConsumerStatefulWidget {
  const WaveCard({super.key});

  @override
  ConsumerState<WaveCard> createState() => _WaveCardState();
}

class _WaveCardState extends ConsumerState<WaveCard>
    with SingleTickerProviderStateMixin {
  final _wave = SpotifyWave.instance;
  late final _motion = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 12),
  );
  bool _starting = false;

  @override
  void initState() {
    super.initState();
    unawaited(_wave.loadSettings());
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    if (_starting) return;
    setState(() => _starting = true);
    // The wave outlives this card, so it reads likes from the container.
    final container = ProviderScope.containerOf(context, listen: false);
    final controller = ref.read(musicPlayerControllerProvider);
    try {
      // Refills come from autoplay, which rests while repeat is on.
      container.read(settingsProvider.notifier).setAutoplay(true);
      final songs = await _wave.start(
        () => container.read(libraryCollectionsProvider).allLoved,
      );
      if (songs.isEmpty) {
        if (mounted) {
          showAppSnackBar(
            context,
            content: const Text('Не удалось собрать волну. Проверьте сеть.'),
          );
        }
        return;
      }
      await controller.setRepeatMode(AudioServiceRepeatMode.none);
      await controller.setShuffle(false);
      await controller.playAll(songs);
    } catch (error) {
      if (mounted) {
        showAppSnackBar(context, content: Text('Волна не запустилась: $error'));
      }
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  void _choose() {
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        useRootNavigator: true,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (context) => ListenableBuilder(
          listenable: _wave,
          builder: (context, _) => SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _group(
                    context,
                    'Характер',
                    WaveCharacter.values,
                    _wave.character,
                    (v) => v.label,
                    (v) => _wave.choose(character: v),
                  ),
                  _group(
                    context,
                    'Настроение',
                    WaveMood.values,
                    _wave.mood,
                    (v) => v.label,
                    (v) => _wave.choose(mood: v),
                  ),
                  _group(
                    context,
                    'Язык',
                    WaveLanguage.values,
                    _wave.language,
                    (v) => v.label,
                    (v) => _wave.choose(language: v),
                  ),
                  const SizedBox(height: 20),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: () {
                        Navigator.of(context).pop();
                        unawaited(_start());
                      },
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('Запустить волну'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _group<T>(
    BuildContext context,
    String title,
    List<T> values,
    T selected,
    String Function(T) label,
    void Function(T) pick,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 8),
        child: Text(title, style: Theme.of(context).textTheme.titleMedium),
      ),
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          for (final value in values)
            ChoiceChip(
              label: Text(label(value)),
              selected: value == selected,
              onSelected: (_) => pick(value),
            ),
        ],
      ),
    ],
  );

  String get _summary {
    final chosen = [
      if (_wave.character != WaveCharacter.any) _wave.character.label,
      if (_wave.mood != WaveMood.any) _wave.mood.label,
      if (_wave.language != WaveLanguage.any) _wave.language.label,
    ];
    return chosen.isEmpty ? 'Музыка под ваш вкус' : chosen.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final sounding = ref.watch(playbackPlayingProvider);
    return ListenableBuilder(
      listenable: Listenable.merge([_wave, SpotifyService.instance.loggedIn]),
      builder: (context, _) => _card(context, sounding),
    );
  }

  Widget _card(BuildContext context, bool sounding) {
      if (!SpotifyService.instance.loggedIn.value) {
        return const SizedBox.shrink();
      }
      final playing = _wave.active && sounding;
      // Moves only while the wave plays.
      if (playing && !MediaQuery.disableAnimationsOf(context)) {
        if (!_motion.isAnimating) _motion.repeat();
      } else {
        _motion.stop();
      }
      final scheme = Theme.of(context).colorScheme;
      final text = Theme.of(context).textTheme;
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: Material(
          color: scheme.primaryContainer,
          borderRadius: BorderRadius.circular(32),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: _wave.active
                ? () => unawaited(
                    ref
                        .read(musicPlayerControllerProvider)
                        .togglePlayPause(playing),
                  )
                : () => unawaited(_start()),
            child: CustomPaint(
              painter: _WavePainter(_motion, scheme),
              child: SizedBox(
                height: 168,
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Моя волна',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: text.headlineMedium?.copyWith(
                                fontWeight: FontWeight.w800,
                                color: scheme.onPrimaryContainer,
                              ),
                            ),
                          ),
                          IconButton.filledTonal(
                            tooltip: 'Настроить волну',
                            onPressed: _choose,
                            icon: const Icon(Icons.tune),
                          ),
                        ],
                      ),
                      const Spacer(),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              _summary,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: text.titleSmall?.copyWith(
                                color: scheme.onPrimaryContainer,
                              ),
                            ),
                          ),
                          IconButton.filled(
                            iconSize: 34,
                            tooltip: playing ? 'Пауза' : 'Слушать волну',
                            onPressed: _wave.active
                                ? () => unawaited(
                                    ref
                                        .read(musicPlayerControllerProvider)
                                        .togglePlayPause(playing),
                                  )
                                : () => unawaited(_start()),
                            icon: _starting
                                ? SizedBox.square(
                                    dimension: 34,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 3,
                                      color: scheme.onPrimary,
                                    ),
                                  )
                                : Icon(
                                    playing ? Icons.pause : Icons.play_arrow,
                                  ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
  }
}

class _WavePainter extends CustomPainter {
  _WavePainter(this.time, this.scheme) : super(repaint: time);

  final Animation<double> time;
  final ColorScheme scheme;

  @override
  void paint(Canvas canvas, Size size) {
    final colors = [scheme.tertiary, scheme.primary, scheme.secondary];
    for (final (index, color) in colors.indexed) {
      final phase = time.value * 2 * pi * (index.isEven ? 1 : -1) + index * 2;
      final base = size.height * (0.55 + index * 0.12);
      final path = Path()..moveTo(0, size.height);
      for (var x = 0.0; x <= size.width + 8; x += 8) {
        final at = x / size.width * 2 * pi;
        path.lineTo(
          x,
          base +
              sin(at * (1 + index * 0.5) + phase) * 18 +
              sin(at * 2.3 - phase) * 7,
        );
      }
      path
        ..lineTo(size.width, size.height)
        ..close();
      canvas.drawPath(path, Paint()..color = color.withValues(alpha: 0.22));
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) => old.scheme != scheme;
}
