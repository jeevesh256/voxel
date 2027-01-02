import 'dart:ui' show lerpDouble, ImageFilter;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:cached_network_image/cached_network_image.dart';

import 'package:provider/provider.dart';
import 'package:palette_generator/palette_generator.dart';
import 'package:rxdart/rxdart.dart';
import 'dart:math';
import 'dart:io';
import 'dart:async';
import '../services/audio_service.dart';
import '../services/debug_tracer.dart';
import '../services/song_metadata_cache.dart';
import '../models/settings_model.dart';
import '../models/radio_station.dart';
import '../models/song.dart';
import '../widgets/edit_metadata_sheet.dart';
import '../widgets/song_menu_sheet.dart';
import '../widgets/radio_menu_sheet.dart';
import 'queue.dart';
import 'bottom_chrome_metrics.dart';
import 'lyrics.dart';
import 'squishy_action_button.dart';
import '../services/artwork_validator.dart';
import '../widgets/voxel_like_button.dart';
import '../widgets/voxel_play_pause_button.dart';
import 'player_theme_wrapper.dart';
import 'package:m3e_slider/m3e_slider.dart';

class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    return const SizedBox.shrink();
  }
}

class SlidingPlayer extends StatefulWidget {
  final AnimationController controller;
  final void Function(String? playlistId, bool isRadio, String? artistName)? onPlayingFromTap;

  const SlidingPlayer({
    super.key,
    required this.controller,
    this.onPlayingFromTap,
  });

  @override
  State<SlidingPlayer> createState() => _SlidingPlayerState();
}

void _noOp() {}

class _DragSafeButton extends StatefulWidget {
  final Widget child;
  final VoidCallback? onPressed;
  final bool blockVerticalDrag;
  final String debugLabel;

  const _DragSafeButton({
    required this.child,
    this.onPressed,
    this.blockVerticalDrag = false,
    this.debugLabel = 'button',
  });

  @override
  State<_DragSafeButton> createState() => _DragSafeButtonState();
}

class _DragSafeButtonState extends State<_DragSafeButton> {
  Offset? _startPos;
  bool _isCancelled = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {}, // Consumes gesture tap event so parent SlidingPlayer GestureDetector does not expand player
      onVerticalDragStart: widget.blockVerticalDrag
          ? (details) {
              if (DebugTracer.instance.enabled) {
                DebugTracer.instance.log(
                  'INPUT',
                  'DragSafeButton(${widget.debugLabel}) blocked vdrag start pos=(${details.globalPosition.dx.toStringAsFixed(0)},${details.globalPosition.dy.toStringAsFixed(0)})',
                );
              }
            }
          : null,
      onVerticalDragUpdate: widget.blockVerticalDrag ? (_) {} : null,
      onVerticalDragEnd: widget.blockVerticalDrag
          ? (details) {
              if (DebugTracer.instance.enabled) {
                DebugTracer.instance.log(
                  'INPUT',
                  'DragSafeButton(${widget.debugLabel}) blocked vdrag end vy=${(details.primaryVelocity ?? 0).round()}',
                );
              }
            }
          : null,
      behavior: HitTestBehavior.opaque,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) {
          _startPos = event.position;
          _isCancelled = false;
          if (DebugTracer.instance.enabled) {
            DebugTracer.instance.log(
              'INPUT',
              'DragSafeButton(${widget.debugLabel}) down pos=(${event.position.dx.toStringAsFixed(0)},${event.position.dy.toStringAsFixed(0)}) blockV=${widget.blockVerticalDrag}',
            );
          }
        },
        onPointerMove: (event) {
          if (_startPos != null && !_isCancelled) {
            final dy = (event.position.dy - _startPos!.dy).abs();
            final dx = (event.position.dx - _startPos!.dx).abs();
            if (dy > 24.0 || dx > 24.0) {
              _isCancelled = true;
              if (DebugTracer.instance.enabled) {
                DebugTracer.instance.log(
                  'INPUT',
                  'DragSafeButton(${widget.debugLabel}) cancelled dx=${dx.toStringAsFixed(1)} dy=${dy.toStringAsFixed(1)} blockV=${widget.blockVerticalDrag}',
                );
              }
            }
          }
        },
        onPointerUp: (event) {
          if (DebugTracer.instance.enabled) {
            DebugTracer.instance.log(
              'INPUT',
              'DragSafeButton(${widget.debugLabel}) up cancelled=$_isCancelled',
            );
          }
          if (!_isCancelled && widget.onPressed != null) {
            widget.onPressed!();
          }
        },
        onPointerCancel: (event) {
          if (DebugTracer.instance.enabled) {
            DebugTracer.instance.log(
              'INPUT',
              'DragSafeButton(${widget.debugLabel}) pointer cancel',
            );
          }
        },
        child: AbsorbPointer(
          child: widget.child,
        ),
      ),
    );
  }
}

class _SlidingPlayerState extends State<SlidingPlayer>
    with TickerProviderStateMixin {
  // Cache the combined stream so a new broadcast isn't created on every build().
  // asBroadcastStream() creates a new StreamController each call — doing that
  // inside build() would leak subscriptions on every rebuild.
  Stream<(PlayerState, MediaItem?, LoopMode)>? _playerStream;
  AudioPlayerService? _cachedAudioService;
  bool _isUserSwiping = false;
  bool _isVerticalDragging = false;
  bool _isArtworkMorphed = false;
  String? _lastActiveSyncKey;
  final GlobalKey<_SwipeTrackCarouselState> _miniCarouselKey =
      GlobalKey<_SwipeTrackCarouselState>();
  final GlobalKey<_SwipeTrackCarouselState> _artCarouselKey =
      GlobalKey<_SwipeTrackCarouselState>();

  void _scheduleAdjacentArtPrecache(
    BuildContext context,
    AudioPlayerService audioService,
    int sequenceLength,
    int queueIndex,
  ) {
    final decodeWidth =
        (MediaQuery.sizeOf(context).width *
                MediaQuery.devicePixelRatioOf(context))
            .round()
            .clamp(320, 600);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final loopAll = audioService.loopMode == LoopMode.all;
      for (final rawIdx in [queueIndex - 1, queueIndex + 1]) {
        final idx = loopAll
            ? (rawIdx + sequenceLength) % sequenceLength
            : rawIdx;
        if (idx < 0 || idx >= sequenceLength) continue;
        final item = audioService.trackAtIndex(idx);
        final uri = item?.artUri;
        if (uri != null && uri.scheme == 'file') {
          precacheImage(
            ResizeImage(FileImage(File(uri.toFilePath())), width: decodeWidth),
            context,
          );
        }
      }
    });
  }

  void _triggerButtonSkip(int offset) {
    final audioService = _cachedAudioService ?? context.read<AudioPlayerService>();
    final artState = _artCarouselKey.currentState;
    final miniState = _miniCarouselKey.currentState;

    if (offset < 0) {
      final isMidway = audioService.player.position.inSeconds > 3;
      final atQueueStart = audioService.loopMode == LoopMode.off &&
          (audioService.player.currentIndex ?? 0) == 0;
      if (isMidway || atQueueStart) {
        audioService.player.seek(Duration.zero);
        if (atQueueStart && !isMidway) {
          if (artState != null && artState.mounted) {
            artState.triggerBoundaryBounce(offset);
          } else if (miniState != null && miniState.mounted) {
            miniState.triggerBoundaryBounce(offset);
          }
        }
        return;
      }
    }
    if (artState != null && artState.mounted) {
      artState.triggerSkip(offset);
      return;
    }
    if (miniState != null && miniState.mounted) {
      miniState.triggerSkip(offset);
      return;
    }
    audioService.skipBy(offset);
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_handleControllerDismiss);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleControllerDismiss);
    super.dispose();
  }

  void _handleControllerDismiss() {
    if (_isArtworkMorphed && widget.controller.value <= 0.01 && mounted) {
      setState(() => _isArtworkMorphed = false);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final audioService = context.read<AudioPlayerService>();
    if (_cachedAudioService != audioService) {
      _cachedAudioService = audioService;
      _playerStream = Rx.combineLatest3(
        audioService.player.playerStateStream
            .distinct((a, b) => a.playing == b.playing),
        audioService.currentMediaStream,
        audioService.player.loopModeStream,
        (PlayerState state, MediaItem? media, LoopMode loopMode) =>
            (state, media, loopMode),
      ).asBroadcastStream();
    }
  }

  void _handleVerticalDismissDelta(double deltaDy) {
    FocusManager.instance.primaryFocus?.unfocus();
    final screenHeight = MediaQuery.of(context).size.height;
    if (screenHeight > 0) {
      widget.controller.value =
          (widget.controller.value - deltaDy / screenHeight).clamp(0.0, 1.0);
    }
  }

  void _settleVerticalDismiss(double velocity) {
    final value = widget.controller.value;
    final double target;
    if (value > 0.97 && velocity < 450) {
      target = 1.0;
    } else if (value < 0.03 && velocity > -450) {
      target = 0.0;
    } else if (velocity > 120) {
      target = 0.0;
    } else if (velocity < -120) {
      target = 1.0;
    } else if (value < 0.6) {
      target = 0.0;
    } else {
      target = 1.0;
    }
    if (DebugTracer.instance.enabled) {
      DebugTracer.instance.log(
        'INPUT',
        'player settle t=${widget.controller.value.toStringAsFixed(2)} vy=${velocity.round()} -> $target',
      );
    }
    if (target == 0.0) {
      FocusManager.instance.primaryFocus?.unfocus();
      if (_isArtworkMorphed && mounted) {
        setState(() => _isArtworkMorphed = false);
      }
    }
    widget.controller.animateTo(target, curve: Curves.easeOutCubic);
  }

  void _handleDragStart(DragStartDetails details) {
    if (DebugTracer.instance.enabled) {
      DebugTracer.instance.log(
        'INPUT',
        'player vdrag START t=${widget.controller.value.toStringAsFixed(2)} pos=(${details.globalPosition.dx.toStringAsFixed(0)},${details.globalPosition.dy.toStringAsFixed(0)}) swiping=$_isUserSwiping',
      );
    }
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    if (_isUserSwiping) return;
    if (!_isVerticalDragging && DebugTracer.instance.enabled) {
      DebugTracer.instance.log(
        'INPUT',
        'player vdrag ACTIVE t=${widget.controller.value.toStringAsFixed(2)} dy=${details.delta.dy.toStringAsFixed(1)} pos=(${details.globalPosition.dx.toStringAsFixed(0)},${details.globalPosition.dy.toStringAsFixed(0)})',
      );
    }
    _isVerticalDragging = true;
    _handleVerticalDismissDelta(details.delta.dy);
  }

  void _handleDragEnd(DragEndDetails details) {
    final wasDragging = _isVerticalDragging;
    _isVerticalDragging = false;
    if (DebugTracer.instance.enabled) {
      DebugTracer.instance.log(
        'INPUT',
        'player vdrag END t=${widget.controller.value.toStringAsFixed(2)} vy=${(details.primaryVelocity ?? 0).round()} wasDragging=$wasDragging swiping=$_isUserSwiping',
      );
    }
    if (_isUserSwiping || !wasDragging) return;
    _settleVerticalDismiss(details.primaryVelocity ?? 0);
  }

  void _handleDragCancel() {
    if (!_isVerticalDragging) return;
    _isVerticalDragging = false;
    if (DebugTracer.instance.enabled) {
      DebugTracer.instance.log(
        'INPUT',
        'player vertical drag cancelled t=${widget.controller.value.toStringAsFixed(2)} swiping=$_isUserSwiping',
      );
    }
    if (!_isUserSwiping) {
      _settleVerticalDismiss(0.0);
    }
  }

  void _triggerHapticTap() {
    final settings = Provider.of<SettingsModel>(context, listen: false);
    if (settings.hapticsEnabled && settings.hapticsOnButtonTaps) {
      HapticFeedback.lightImpact();
    }
  }

  void _triggerHapticPlayPause() {
    final settings = Provider.of<SettingsModel>(context, listen: false);
    if (settings.hapticsEnabled && settings.hapticsOnButtonTaps) {
      HapticFeedback.mediumImpact();
    }
  }

  void _triggerHapticScrub() {
    final settings = Provider.of<SettingsModel>(context, listen: false);
    if (settings.hapticsEnabled && settings.hapticsOnSliderScrubbing) {
      HapticFeedback.selectionClick();
    }
  }

  void _triggerHapticLike() {
    final settings = Provider.of<SettingsModel>(context, listen: false);
    if (settings.hapticsEnabled && settings.hapticsOnLikes) {
      HapticFeedback.lightImpact();
    }
  }

  @override
  Widget build(BuildContext context) {
    final mediaQuery = MediaQuery.of(context);
    final screenWidth = mediaQuery.size.width;
    final screenHeight = mediaQuery.size.height;
    final topInset = mediaQuery.padding.top;
    final bottomInset = mediaQuery.padding.bottom;
    final metrics = BottomChromeMetrics.of(context);
    final audioService = context.read<AudioPlayerService>();
    final isLiked = context.select<AudioPlayerService, bool>((s) {
      if (!s.isRadioPlaying) return s.isLiked;
      final r = s.currentRadioStation;
      if (r == null) return false;
      return s
          .getPlaylistRadios('favourite_radios')
          .any((item) => item.id == r.id);
    });

    return StreamBuilder<(PlayerState, MediaItem?, LoopMode)>(
      stream: _playerStream,
      builder: (context, snapshot) {
        final isRadio = audioService.isRadioPlaying;
        final radio = audioService.currentRadioStation;
        final isPlaying = snapshot.data?.$1.playing ?? false;
        final loopMode = snapshot.data?.$3 ?? audioService.loopMode;
        final loopAll = loopMode == LoopMode.all;
        final loopOne = loopMode == LoopMode.one;
        final sequence = audioService.player.sequence;
        final queueIndex = (sequence != null && sequence.isNotEmpty)
            ? audioService.activeQueueIndex.clamp(0, sequence.length - 1)
            : 0;
        final hasQueueMultiple =
            !isRadio && sequence != null && sequence.length > 1;
        final canPrevTrack =
            hasQueueMultiple && (loopAll || loopOne || queueIndex > 0);
        final canNextTrack =
            hasQueueMultiple &&
            (loopAll || loopOne || queueIndex < sequence.length - 1);
        final prevIndex = !canPrevTrack
            ? -1
            : loopOne
                ? queueIndex
                : (queueIndex > 0 ? queueIndex - 1 : sequence.length - 1);
        final nextIndex = !canNextTrack
            ? -1
            : loopOne
                ? queueIndex
                : (queueIndex < sequence.length - 1 ? queueIndex + 1 : 0);
        final metadata = (!isRadio && sequence != null && sequence.isNotEmpty)
            ? (audioService.trackAtIndex(queueIndex) ?? snapshot.data?.$2)
            : (snapshot.data?.$2 ?? audioService.currentMedia);

        if (metadata == null && radio == null) {
          return const SizedBox.shrink();
        }

        final activeSyncKey = isRadio && radio != null
            ? 'radio-${radio.id}'
            : 'song-${metadata?.id ?? metadata?.title ?? "unknown"}';
        if (_lastActiveSyncKey != activeSyncKey) {
          _lastActiveSyncKey = activeSyncKey;
          _isArtworkMorphed = false;
          _SyncRegistry.bumpStart(activeSyncKey, DateTime.now());
          if (!isRadio && sequence != null && sequence.length > 1) {
            _scheduleAdjacentArtPrecache(
              context,
              audioService,
              sequence.length,
              queueIndex,
            );
          }
        }

        final String? artPath = isRadio && radio != null
            ? (radio.artworkUrl.isNotEmpty && isValidArtwork(radio.artworkUrl)
                ? radio.artworkUrl
                : null)
            : metadata?.artUri?.scheme == 'file'
                ? metadata?.artUri?.toFilePath()
                : (metadata?.artUri != null && isValidArtwork(metadata!.artUri!.toString())
                    ? metadata!.artUri!.toString()
                    : null);

        // Retrieve fallback color from playlist custom artwork theme or pinned folder theme
        Color? playlistFallbackColor;
        if (!isRadio && metadata?.album != null) {
          final customPlaylist = audioService.getCustomPlaylist(metadata!.album!);
          if (customPlaylist?.artworkColor != null) {
            playlistFallbackColor = Color(customPlaylist!.artworkColor!);
          } else {
            // Check pinned folders from SettingsModel
            final settings = Provider.of<SettingsModel>(context, listen: false);
            final pinned = settings.pinnedFolders.firstWhere(
              (f) => f.name == metadata!.album || f.id == metadata!.album,
              orElse: () => PinnedNetworkFolder(id: '', name: '', type: '', serverId: '', serverName: '', path: ''),
            );
            if (pinned.artworkColor != null) {
              playlistFallbackColor = Color(pinned.artworkColor!);
            }
          }
        }

        return PlayerThemeWrapper(
          artPath: artPath,
          fallbackColor: playlistFallbackColor,
          builder: (context, dynamicScheme, extractedColor) {
            return Theme(
              data: Theme.of(context).copyWith(
                colorScheme: dynamicScheme,
                primaryColor: extractedColor,
              ),
              child: Builder(
                builder: (context) {
                  return AnimatedBuilder(
                    animation: widget.controller,
                    builder: (context, child) {
                      final t = widget.controller.value;

            final collapsedColor = Colors.grey.shade900;

            // Container top rounded corners (0 to 32 depending on progress)
            final radius = BorderRadius.vertical(
              top: Radius.circular(t * 32.0),
            );

            // Artwork Position calculations
            final collapsedSize = metrics.miniPlayerArtworkSize;
            final expandedSize = screenWidth - 48.0;
            final currentSize = collapsedSize + (expandedSize - collapsedSize) * t;

            const miniProgressBarHeight = 3.0;
            final miniContentHeight = metrics.miniPlayerHeight - miniProgressBarHeight;
            final collapsedLeft = metrics.miniPlayerHeight * 0.16;
            final collapsedTop = (miniContentHeight - collapsedSize) / 2;
            final expandedLeft = 24.0;
            final expandedTop = topInset + 80.0;

            final currentLeft = collapsedLeft + (expandedLeft - collapsedLeft) * t;
            final currentTop = collapsedTop + (expandedTop - collapsedTop) * t;

            // MiniPlayer content fades out as t goes to 1.0
            final miniPlayerOpacity = (1.0 - t * 4.0).clamp(0.0, 1.0);
            final showMiniPlayer = miniPlayerOpacity > 0.0;

            // FullScreen content fades in as t goes to 1.0
            final fullScreenOpacity = ((t - 0.4) * 1.67).clamp(0.0, 1.0);
            final showFullScreen = fullScreenOpacity > 0.0;

            return GestureDetector(
              onTap: t < 0.5
                  ? () {
                      _isVerticalDragging = false;
                      _isUserSwiping = false;
                      if (DebugTracer.instance.enabled) {
                        DebugTracer.instance.log(
                          'INPUT',
                          'mini player open tap t=${t.toStringAsFixed(2)}',
                        );
                      }
                      FocusManager.instance.primaryFocus?.unfocus();
                      widget.controller.animateTo(1.0, curve: Curves.easeOutCubic);
                    }
                  : null,
              onVerticalDragStart: _handleDragStart,
              onVerticalDragUpdate: _handleDragUpdate,
              onVerticalDragEnd: _handleDragEnd,
              onVerticalDragCancel: _handleDragCancel,
              behavior: HitTestBehavior.opaque,
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: radius,
                  color: Color.lerp(
                    Theme.of(context).colorScheme.surfaceContainerHighest,
                    Theme.of(context).colorScheme.surfaceContainerHigh,
                    t,
                  ),
                  border: Border(
                    top: BorderSide(
                      color: Theme.of(context)
                          .colorScheme
                          .outlineVariant
                          .withValues(alpha: (1.0 - t) * 0.45),
                      width: 1.0,
                    ),
                  ),
                  boxShadow: t < 0.5
                      ? [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: (1.0 - t * 2.0) * 0.4),
                            blurRadius: 16.0,
                            offset: const Offset(0, -4),
                          ),
                        ]
                      : null,
                ),
                child: ClipRRect(
                  borderRadius: radius,
                  clipBehavior: Clip.antiAlias,
                  child: Stack(
                    children: [
                      // FullScreen background gradient
                      Positioned.fill(
                        child: Opacity(
                          opacity: t,
                          child: RepaintBoundary(
                            child: DynamicBackground(
                              metadata: metadata,
                              fallbackColor: extractedColor,
                              child: const SizedBox.expand(),
                            ),
                          ),
                        ),
                      ),

                      // MiniPlayer controls & details
                      if (showMiniPlayer)
                        Positioned(
                          left: collapsedLeft + collapsedSize + (metrics.miniPlayerHeight * 0.16),
                          right: 0,
                          top: 0,
                          height: miniContentHeight,
                          child: Opacity(
                            opacity: miniPlayerOpacity,
                            child: RepaintBoundary(
                              child: Row(
                                children: [
                                  Expanded(
                                    child: hasQueueMultiple
                                        ? _SwipeTrackCarousel(
                                            key: _miniCarouselKey,
                                            trackKey: 'mini_${queueIndex}_${metadata?.id ?? ""}',
                                            canPrev: canPrevTrack,
                                            canNext: canNextTrack,
                                            isBlocked: () =>
                                                _isVerticalDragging ||
                                                widget.controller.isAnimating,
                                            onDragStateChanged: (active) =>
                                                _isUserSwiping = active,
                                            onCommit: (offset) {
                                              _triggerHapticTap();
                                              audioService.skipBy(offset);
                                            },
                                            onVerticalFallbackUpdate:
                                                _handleVerticalDismissDelta,
                                            onVerticalFallbackEnd:
                                                _settleVerticalDismiss,
                                            prevChild: prevIndex >= 0
                                                ? _buildMiniTitleBlock(
                                                    context,
                                                    metrics,
                                                    sequence[prevIndex].tag
                                                        as MediaItem?,
                                                    animateScroll: false,
                                                  )
                                                : const SizedBox.shrink(),
                                            currentChild: _buildMiniTitleBlock(
                                              context,
                                              metrics,
                                              metadata,
                                              animateScroll: true,
                                            ),
                                            nextChild: nextIndex >= 0
                                                ? _buildMiniTitleBlock(
                                                    context,
                                                    metrics,
                                                    sequence[nextIndex].tag
                                                        as MediaItem?,
                                                    animateScroll: false,
                                                  )
                                                : const SizedBox.shrink(),
                                          )
                                        : Padding(
                                            padding: const EdgeInsets.only(right: 16),
                                            child: Column(
                                              mainAxisAlignment: MainAxisAlignment.center,
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                SizedBox(
                                                  height: metrics.miniPlayerTitleHeight,
                                                  child: AutoScrollText(
                                                    key: ValueKey(metadata?.id ?? 'no_title'),
                                                    isRadio && radio != null
                                                        ? radio.name
                                                        : metadata?.title ?? 'No Track Playing',
                                                    style: TextStyle(
                                                      color: Theme.of(context).colorScheme.onSurface,
                                                      fontSize: 14,
                                                      fontWeight: FontWeight.w500,
                                                    ),
                                                    velocity: 20.0,
                                                    pauseAfterRound: const Duration(milliseconds: 1600),
                                                    syncKey: isRadio && radio != null
                                                        ? 'radio-${radio.id}'
                                                        : 'song-${metadata?.id ?? metadata?.title ?? "unknown"}',
                                                  ),
                                                ),
                                                SizedBox(
                                                  height: metrics.miniPlayerArtistHeight,
                                                  child: Align(
                                                    alignment: Alignment.centerLeft,
                                                    child: Text(
                                                      isRadio && radio != null
                                                          ? (radio.genre)
                                                          : primaryArtist(metadata?.artist),
                                                      style: TextStyle(
                                                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                                                        fontSize: 12,
                                                      ),
                                                      maxLines: 1,
                                                      softWrap: false,
                                                      overflow: TextOverflow.ellipsis,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                  ),
                                  _DragSafeButton(
                                    debugLabel: 'mini_like',
                                    onPressed: () {
                                      _triggerHapticLike();
                                      if (isRadio && radio != null) {
                                        if (audioService
                                            .getPlaylistRadios('favourite_radios')
                                            .any((r) => r.id == radio.id)) {
                                          audioService.removeRadioFromPlaylist(
                                              'favourite_radios', radio);
                                        } else {
                                          audioService.addRadioToPlaylist(
                                              'favourite_radios', radio);
                                        }
                                      } else {
                                        audioService.toggleLike();
                                      }
                                    },
                                    child: VoxelLikeButton(
                                      isLiked: isLiked,
                                      iconSize: 24.0,
                                      color: Colors.white,
                                    ),
                                  ),
                                  _DragSafeButton(
                                    debugLabel: 'mini_play_pause',
                                    onPressed: () {
                                      _triggerHapticPlayPause();
                                      audioService.playPause();
                                    },
                                    child: IconButton(
                                      icon: Icon(isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded),
                                      color: Theme.of(context).colorScheme.onSurface,
                                      iconSize: 30,
                                      onPressed: () {},
                                    ),
                                  ),
                                  SizedBox(width: metrics.miniPlayerHeight * 0.16),
                                ],
                              ),
                            ),
                          ),
                        ),

                      // FullScreen Header
                      if (showFullScreen)
                        Positioned(
                          left: 0,
                          right: 0,
                          top: 0,
                          child: Opacity(
                            opacity: fullScreenOpacity,
                            child: RepaintBoundary(
                              child: _buildHeader(context),
                            ),
                          ),
                        ),

                      // FullScreen Controls
                      if (showFullScreen)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: bottomInset + 16.0,
                          top: expandedTop + expandedSize + 8.0,
                          child: Opacity(
                            opacity: fullScreenOpacity,
                            child: RepaintBoundary(
                              child: GestureDetector(
                                behavior: HitTestBehavior.translucent,
                                onVerticalDragUpdate: _handleDragUpdate,
                                onVerticalDragEnd: _handleDragEnd,
                                onVerticalDragCancel: _handleDragCancel,
                                child: NotificationListener<ScrollNotification>(
                                  onNotification: (notification) {
                                    if (notification is OverscrollNotification &&
                                        notification.overscroll < 0 &&
                                        notification.metrics.pixels <= 0) {
                                      FocusManager.instance.primaryFocus?.unfocus();
                                      widget.controller.animateTo(0.0, curve: Curves.easeOutCubic);
                                    }
                                    return false;
                                  },
                                  child: SingleChildScrollView(
                                    physics: const ClampingScrollPhysics(),
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(
                                        minHeight: (screenHeight -
                                                (expandedTop + expandedSize + 8.0) -
                                                (bottomInset + 16.0))
                                            .clamp(0.0, double.infinity),
                                      ),
                                      child: Center(
                                        child: _buildControls(context, metadata),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),

                      // Artwork — keep _SwipeTrackCarousel mounted across the entire
                      // 0.0..1.0 transition to avoid a widget-tree swap/pop at t=0.96.
                      if (hasQueueMultiple)
                        Positioned(
                          left: 0,
                          right: 0,
                          top: currentTop,
                          height: currentSize,
                          child: _SwipeTrackCarousel(
                            key: _artCarouselKey,
                            trackKey: 'art_${queueIndex}_${metadata?.id ?? ""}',
                            canPrev: canPrevTrack,
                            canNext: canNextTrack,
                            clipOverflow: false,
                            deferHitTest: t < 0.96,
                            isBlocked: () =>
                                t < 0.96 || _isVerticalDragging,
                            onDragStateChanged: (active) =>
                                _isUserSwiping = active,
                            onCommit: (offset) {
                              _triggerHapticTap();
                              audioService.skipBy(offset);
                            },
                            onVerticalFallbackUpdate:
                                _handleVerticalDismissDelta,
                            onVerticalFallbackEnd: _settleVerticalDismiss,
                            prevChild: t > 0.96 && prevIndex >= 0
                                ? _buildExpandedArtCard(
                                    context,
                                    horizontalInset: currentLeft,
                                    borderRadius: t * 15.0 + 5.0,
                                    t: t,
                                    interactive: false,
                                    usePressable: _isArtworkMorphed,
                                    forcedMorphed: _isArtworkMorphed,
                                    metadata: sequence[prevIndex].tag
                                        as MediaItem?,
                                  )
                                : const SizedBox.shrink(),
                            currentChild: _buildExpandedArtCard(
                              context,
                              horizontalInset: currentLeft,
                              rightInset: (screenWidth - currentLeft - currentSize)
                                  .clamp(0.0, screenWidth),
                              borderRadius: t * 15.0 + 5.0,
                              t: t,
                              interactive: t > 0.85,
                              forcedMorphed: _isArtworkMorphed,
                              onMorphChanged: (morphed) {
                                if (mounted && _isArtworkMorphed != morphed) {
                                  setState(() => _isArtworkMorphed = morphed);
                                }
                              },
                              metadata: metadata,
                            ),
                            nextChild: t > 0.96 && nextIndex >= 0
                                ? _buildExpandedArtCard(
                                    context,
                                    horizontalInset: currentLeft,
                                    borderRadius: t * 15.0 + 5.0,
                                    t: t,
                                    interactive: false,
                                    usePressable: _isArtworkMorphed,
                                    forcedMorphed: _isArtworkMorphed,
                                    metadata: sequence[nextIndex].tag
                                        as MediaItem?,
                                  )
                                : const SizedBox.shrink(),
                          ),
                        )
                      else
                        Positioned(
                          left: currentLeft,
                          top: currentTop,
                          width: currentSize,
                          height: currentSize,
                          child: _PressableArtwork(
                            enabled: t > 0.85,
                            borderRadius: t * 15.0 + 5.0,
                            cardColor: Theme.of(context)
                                .colorScheme
                                .surfaceContainerHighest,
                            boxShadow: t > 0.05
                                ? BoxShadow(
                                    color: Colors.black.withOpacity(0.35 * t),
                                    blurRadius: 15.0 * t,
                                    offset: Offset(0, 10.0 * t),
                                  )
                                : null,
                            child: RepaintBoundary(
                              child: _buildArtworkWidget(
                                context,
                                isRadio: isRadio,
                                radio: radio,
                                metadata: metadata,
                              ),
                            ),
                          ),
                        ),

                      // MiniPlayer progress bar
                      if (showMiniPlayer)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          height: 3,
                          child: Opacity(
                            opacity: miniPlayerOpacity,
                            child: RepaintBoundary(
                              child: _buildMiniProgressBar(context, audioService, Theme.of(context)),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    ),
  );
  },
);
},
);
}

  Widget _buildMiniTitleBlock(
    BuildContext context,
    BottomChromeMetrics metrics,
    MediaItem? item, {
    bool animateScroll = true,
  }) {
    final titleText = item?.title ?? 'No Track Playing';
    final titleStyle = TextStyle(
      color: Theme.of(context).colorScheme.onSurface,
      fontSize: 14,
      fontWeight: FontWeight.w500,
    );
    return Padding(
      padding: const EdgeInsets.only(right: 16),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: metrics.miniPlayerTitleHeight,
            child: animateScroll
                ? AutoScrollText(
                    key: ValueKey('mini_t_${item?.id ?? "none"}'),
                    titleText,
                    style: titleStyle,
                    velocity: 20.0,
                    pauseAfterRound: const Duration(milliseconds: 1600),
                    syncKey: 'song-${item?.id ?? item?.title ?? "unknown"}',
                  )
                : Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      titleText,
                      style: titleStyle,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
          ),
          SizedBox(
            height: metrics.miniPlayerArtistHeight,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                primaryArtist(item?.artist),
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  fontSize: 12,
                ),
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildExpandedArtCard(
    BuildContext context, {
    required double horizontalInset,
    double? rightInset,
    required double borderRadius,
    required double t,
    required bool interactive,
    bool usePressable = true,
    bool forcedMorphed = false,
    ValueChanged<bool>? onMorphChanged,
    required MediaItem? metadata,
  }) {
    final shadow = t > 0.05
        ? BoxShadow(
            color: Colors.black.withOpacity(0.28 * t),
            blurRadius: 6.0 * t,
            offset: Offset(0, 6.0 * t),
          )
        : null;
    final art = _buildArtworkWidget(
      context,
      isRadio: false,
      radio: null,
      metadata: metadata,
    );

    return Padding(
      padding: EdgeInsets.only(
        left: horizontalInset,
        right: rightInset ?? horizontalInset,
      ),
      child: usePressable
          ? _PressableArtwork(
              enabled: interactive,
              borderRadius: borderRadius,
              cardColor: Theme.of(context).colorScheme.surfaceContainerHighest,
              boxShadow: shadow,
              forcedMorphed: forcedMorphed,
              onMorphChanged: onMorphChanged,
              child: art,
            )
          : DecoratedBox(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(borderRadius),
                boxShadow: shadow != null ? [shadow] : null,
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(borderRadius),
                child: art,
              ),
            ),
    );
  }

  Widget _buildArtworkWidget(
    BuildContext context, {
      required bool isRadio,
      required RadioStation? radio,
      required MediaItem? metadata,
  }) {
    Widget getFallbackIcon(bool isRadioItem) {
      final scheme = Theme.of(context).colorScheme;
      
      // If playing a song in a custom playlist or pinned folder, use its custom color theme
      Color? playlistColor;
      if (!isRadioItem && metadata?.album != null) {
        final audioService = Provider.of<AudioPlayerService>(context, listen: false);
        final customPlaylist = audioService.getCustomPlaylist(metadata!.album!);
        if (customPlaylist?.artworkColor != null) {
          playlistColor = Color(customPlaylist!.artworkColor!);
        } else {
          // Check pinned folders from SettingsModel
          final settings = Provider.of<SettingsModel>(context, listen: false);
          final pinned = settings.pinnedFolders.firstWhere(
            (f) => f.name == metadata!.album || f.id == metadata!.album,
            orElse: () => PinnedNetworkFolder(id: '', name: '', type: '', serverId: '', serverName: '', path: ''),
          );
          if (pinned.artworkColor != null) {
            playlistColor = Color(pinned.artworkColor!);
          }
        }
      }

      if (playlistColor != null) {
        return Container(
          color: playlistColor.withOpacity(0.12),
          child: Center(
            child: FittedBox(
              fit: BoxFit.contain,
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Icon(
                  Icons.music_note_rounded,
                  size: 80,
                  color: playlistColor,
                ),
              ),
            ),
          ),
        );
      }

      return Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              scheme.primaryContainer,
              scheme.surfaceContainerHighest,
            ],
          ),
        ),
        child: Center(
          child: FittedBox(
            fit: BoxFit.contain,
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: Icon(
                isRadioItem ? Icons.radio_rounded : Icons.music_note_rounded,
                size: 80,
                color: scheme.onPrimaryContainer,
              ),
            ),
          ),
        ),
      );
    }

    final String keyStr = isRadio ? (radio?.id ?? '') : (metadata?.id ?? '');
    Widget artwork;

    if (isRadio && radio != null && radio.artworkUrl.isNotEmpty && isValidArtwork(radio.artworkUrl)) {
      artwork = CachedNetworkImage(
        imageUrl: radio.artworkUrl,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.medium,
        errorWidget: (_, __, ___) => getFallbackIcon(true),
        placeholder: (_, __) => getFallbackIcon(true),
      );
    } else if (metadata?.artUri != null) {
      final artUrlStr = metadata!.artUri!.toString();
      final decodeWidth =
          (MediaQuery.sizeOf(context).width *
                  MediaQuery.devicePixelRatioOf(context))
              .round()
              .clamp(320, 600);
      if (metadata.artUri!.scheme == 'file') {
        artwork = Image.file(
          File(metadata.artUri!.toFilePath()),
          fit: BoxFit.cover,
          cacheWidth: decodeWidth,
          gaplessPlayback: true,
          filterQuality: FilterQuality.low,
          errorBuilder: (_, __, ___) => getFallbackIcon(false),
        );
      } else if (isValidArtwork(artUrlStr)) {
        artwork = Image.network(
          artUrlStr,
          fit: BoxFit.cover,
          cacheWidth: decodeWidth,
          gaplessPlayback: true,
          filterQuality: FilterQuality.low,
          errorBuilder: (_, __, ___) => getFallbackIcon(false),
        );
      } else {
        artwork = getFallbackIcon(isRadio);
      }
    } else {
      artwork = getFallbackIcon(isRadio);
    }

    return SizedBox.expand(
      key: ValueKey(keyStr.isEmpty ? 'placeholder' : keyStr),
      child: artwork,
    );
  }

  Widget _buildHeader(BuildContext context) {
    final audioService = context.read<AudioPlayerService>();
    final playlistName = audioService.currentPlaylistName;
    final isRadio = audioService.isRadioPlaying;
    final topInset = MediaQuery.of(context).padding.top;

    return Stack(
      children: [
        Padding(
          padding: EdgeInsets.only(top: topInset + 4.0),
          child: Row(
            children: [
              SizedBox(
                width: 56,
                child: Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: IconButton(
                    icon: const Icon(Icons.keyboard_arrow_down),
                    iconSize: 36,
                    color: Colors.white.withOpacity(0.9),
                    onPressed: () {
                      _isVerticalDragging = false;
                      _isUserSwiping = false;
                      if (DebugTracer.instance.enabled) {
                        DebugTracer.instance.log(
                          'INPUT',
                          'player close arrow t=${widget.controller.value.toStringAsFixed(2)}',
                        );
                      }
                      FocusManager.instance.primaryFocus?.unfocus();
                      widget.controller.animateTo(0.0, curve: Curves.easeOutCubic);
                    },
                  ),
                ),
              ),
              Expanded(
                child: Center(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () {
                      widget.onPlayingFromTap?.call(
                        audioService.currentPlaylistId,
                        isRadio,
                        audioService.currentArtistName,
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            isRadio ? 'Tuned into' : 'Playing from',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Colors.white.withOpacity(0.7),
                              fontSize: 12,
                            ),
                          ),
                          Text(
                            isRadio ? 'Radio' : (playlistName ?? 'Library'),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Colors.white.withOpacity(0.9),
                              fontSize: 16,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 56),
            ],
          ),
        ),
        Positioned(
          top: topInset + 4.0,
          right: -8,
          child: Padding(
            padding: const EdgeInsets.only(right: 12),
            child: IconButton(
              icon: const Icon(Icons.more_vert),
              iconSize: 32,
              color: Colors.white.withOpacity(0.9),
              onPressed: () => _showCurrentSongMenu(context),
            ),
          ),
        ),
      ],
    );
  }

  Song? _songForCurrentTrack(AudioPlayerService audioService) {
    if (audioService.isRadioPlaying) return null;

    final currentTrack = audioService.currentTrack;
    if (currentTrack == null) return null;

    final artUri = currentTrack.artUri;
    final albumArt = artUri == null
        ? ''
        : artUri.scheme == 'file'
            ? artUri.toFilePath()
            : artUri.toString();

    return Song(
      id: currentTrack.id,
      filePath: currentTrack.id,
      title: currentTrack.title,
      artist: currentTrack.artist ?? 'Unknown Artist',
      album: currentTrack.album ?? '',
      albumArt: albumArt,
      duration: currentTrack.duration ?? Duration.zero,
    );
  }

  void _showCurrentSongMenu(BuildContext context) {
    final audioService = context.read<AudioPlayerService>();
    final accentColor = Theme.of(context).colorScheme.primary;

    if (audioService.isRadioPlaying) {
      final radio = audioService.currentRadioStation;
      if (radio == null) return;
      showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        useRootNavigator: true,
        builder: (ctx) => Theme(
          data: Theme.of(context),
          child: RadioMenuSheet(
            radio: radio,
            accentColor: accentColor,
            audioService: audioService,
          ),
        ),
      );
      return;
    }

    final song = _songForCurrentTrack(audioService);
    if (song == null || song.filePath.isEmpty) {
      return;
    }

    final secondaryColor = Theme.of(context).colorScheme.secondary;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      builder: (ctx) => Theme(
        data: Theme.of(context),
        child: SongMenuSheet(
          song: song,
          accentColor: accentColor,
          options: [
            SongMenuOption(
              icon: Icons.playlist_add_rounded,
              title: 'Add to queue',
              color: Colors.tealAccent.shade400,
              onTap: () {
                final insertIndex = (audioService.player.currentIndex ?? 0) + 1;
                audioService.insertAtQueue(song, insertIndex);
              },
            ),
            SongMenuOption(
              icon: Icons.edit_note_rounded,
              title: 'Edit metadata',
              color: Colors.orange.shade400,
              onTap: () async {
                final result = await EditMetadataSheet.show(
                  context,
                  song,
                  File(song.filePath),
                  accentColor,
                );
                if (result != null) {
                  final editedSong = song.copyWith(
                    title: result['title'] as String,
                    artist: result['artist'] as String,
                    album: result['album'] as String,
                    albumArt: result['albumArt'] as String,
                  );
                  final cache = SongMetadataCache();
                  await cache.saveMetadata(editedSong);
                  await audioService.refreshCurrentMetadata();
                  return editedSong;
                }
                return null;
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildControls(BuildContext context, MediaItem? metadata) {
    final audioService = context.read<AudioPlayerService>();
    final isLiked = context.select<AudioPlayerService, bool>((s) {
      if (!s.isRadioPlaying) return s.isLiked;
      final r = s.currentRadioStation;
      if (r == null) return false;
      return s
          .getPlaylistRadios('favourite_radios')
          .any((item) => item.id == r.id);
    });
    final isRadio = audioService.isRadioPlaying;
    final radio = audioService.currentRadioStation;
    final metrics = BottomChromeMetrics.of(context);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: metrics.fullScreenTitleHeight,
                      child: AutoScrollText(
                        isRadio && radio != null
                            ? (metadata?.title ?? radio.name)
                            : metadata?.title ?? 'No Track Playing',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 22,
                          fontWeight: FontWeight.bold,
                        ),
                        velocity: 30,
                        pauseAfterRound: const Duration(milliseconds: 2000),
                        syncKey: isRadio && radio != null
                            ? 'radio-${radio.id}'
                            : 'song-${metadata?.id ?? metadata?.title ?? "unknown"}',
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  _DragSafeButton(
                    debugLabel: 'fs_like',
                    blockVerticalDrag: true,
                    onPressed: () {
                      _triggerHapticLike();
                      if (isRadio && radio != null) {
                        if (audioService
                            .getPlaylistRadios('favourite_radios')
                            .any((r) => r.id == radio.id)) {
                          audioService.removeRadioFromPlaylist(
                              'favourite_radios', radio);
                        } else {
                          audioService.addRadioToPlaylist(
                              'favourite_radios', radio);
                        }
                      } else {
                        audioService.toggleLike();
                      }
                    },
                    child: VoxelLikeButton(
                      isLiked: isLiked,
                      iconSize: 28.0,
                      color: Colors.white.withOpacity(0.8),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              SizedBox(
                height: metrics.fullScreenArtistHeight,
                child: AutoScrollText(
                  isRadio && radio != null
                      ? (metadata?.artist ?? radio.genre)
                      : metadata?.artist ?? 'Unknown Artist',
                  style: TextStyle(
                    color: Colors.grey.shade300,
                    fontSize: 16,
                  ),
                  velocity: 30,
                  pauseAfterRound: const Duration(milliseconds: 2000),
                  syncKey: isRadio && radio != null
                      ? 'radio-${radio.id}'
                      : 'song-${metadata?.id ?? metadata?.title ?? "unknown"}',
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          const RepaintBoundary(
            child: _PlayerProgressBar(),
          ),
          const SizedBox(height: 20),
          RepaintBoundary(
            child: _PlayerPlaybackControls(
              onPrevious: () => _triggerButtonSkip(-1),
              onNext: () => _triggerButtonSkip(1),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMiniProgressBar(
      BuildContext context, AudioPlayerService audioService, ThemeData globalTheme) {
    return StreamBuilder<(Duration, Duration?)>(
      stream: Rx.combineLatest2(
        audioService.player.positionStream,
        audioService.player.durationStream,
        (position, duration) => (position, duration),
      ).asBroadcastStream(),
      builder: (context, snapshot) {
        if (!snapshot.hasData) return const SizedBox(height: 3);

        final position = snapshot.data!.$1;
        final rawDuration = snapshot.data!.$2 ?? Duration.zero;
        final duration = audioService.effectiveDuration(rawDuration);
        final isRadio = audioService.isRadioPlaying;

        if (isRadio) return const SizedBox.shrink();

        final double value = (duration == Duration.zero)
            ? 0.0
            : (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0);

        return ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(3.0)),
          child: LinearProgressIndicator(
            value: value,
            backgroundColor: globalTheme.colorScheme.primary.withValues(alpha: 0.12),
            valueColor: AlwaysStoppedAnimation(globalTheme.colorScheme.primary),
            minHeight: 3.0,
          ),
        );
      },
    );
  }
}

class CustomTrackShape extends RoundedRectSliderTrackShape {
  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final double trackHeight = sliderTheme.trackHeight!;
    final double trackWidth = parentBox.size.width;
    final double trackLeft = offset.dx;
    final double trackTop =
        offset.dy + (parentBox.size.height - trackHeight) / 2;

    return Rect.fromLTWH(trackLeft, trackTop, trackWidth, trackHeight);
  }
}

/// A small helper widget that auto-scrolls (marquee) the given [text]
/// when it doesn't fit into the available horizontal space.
///
/// - Uses a duplicated text row and translates it left to create a smooth loop.
/// - Honors [MediaQuery.disableAnimations] and will show an ellipsized text when
///   animations are disabled or when the text fits.
// Return the primary artist from the given artist string. Splits on common
// separators like commas or 'feat' markers and returns the first part.
String primaryArtist(String? artist) {
  if (artist == null || artist.trim().isEmpty) return 'Unknown Artist';
  // Split on commas, ampersands, and 'feat' patterns (case-insensitive)
  final parts =
      artist.split(RegExp(r',| & | feat\.? | ft\.? ', caseSensitive: false));
  return parts.first.trim();
}

/// Public helper to request resetting auto-scroll for a given `syncKey`.
/// This bumps the internal sync start and causes any `AutoScrollText`
/// instances sharing that `syncKey` to restart from the initial position.
void resetAutoScrollForKey(String key) =>
    _SyncRegistry.bumpStart(key, DateTime.now());

class AutoScrollText extends StatefulWidget {
  /// Continuous auto-scrolling marquee text.
  ///
  /// - `velocity` is pixels/second for the forward scroll.
  /// - `pauseAfterRound` is the duration to pause at the start/end of a round.
  /// - `syncKey` lets multiple `AutoScrollText` instances synchronize their
  ///   cycle starts (useful for title + artist pairs). If null no syncing is used.
  /// - `enableInitialDelay` adds a small extra delay before this instance
  ///   starts its first round (useful for starting artist slightly after title).
  const AutoScrollText(
    this.text, {
    super.key,
    this.style,
    this.velocity = 20.0, // pixels per second
    this.pauseAfterRound = const Duration(milliseconds: 1200),
    this.syncKey,
    this.enableInitialDelay = false,
    this.gap = 48.0,
  });

  final String text;
  final TextStyle? style;
  final double velocity;
  final Duration pauseAfterRound;
  final String? syncKey;
  final bool enableInitialDelay;

  /// Gap between repeated text copies in pixels (controls spacing between cycles).
  final double gap;

  @override
  State<AutoScrollText> createState() => _AutoScrollMarqueeState();
}

class _AutoScrollMarqueeState extends State<AutoScrollText>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  double _textWidth = 0.0;
  double _containerWidth = 0.0;
  bool _shouldScroll = false;
  bool _isDisposed = false;
  bool _running = false;
  // When true the next start should begin from the initial position (0.0)
  bool _needReset = false;
  // Track the last seen sync generation so external bumps can reset us.
  int _seenSyncGen = 0;
  int _startToken = 0;

  @override
  void initState() {
    super.initState();
    // NOTE: We do NOT add a setState listener to _controller here.
    // Previously `if (_shouldScroll) setState(() {})` was called every animation
    // frame (60fps), running the LayoutBuilder+TextPainter on every tick.
    // Instead, the inner AnimatedBuilder in build() scopes repaints to only
    // the scrolling text Stack, without touching parent layout.
    _controller = AnimationController(vsync: this);
  }

  @override
  void dispose() {
    _isDisposed = true;
    _controller.dispose();
    super.dispose();
  }

  Future<void> _startMarquee() async {
    if (!_shouldScroll || _isDisposed) return;

    // continuous leftward loop with a small gap so text doesn't butt up against itself
    final double gap = widget.gap;
    final loopDistance = _textWidth + gap;
    final loopMs =
        (loopDistance / (widget.velocity <= 0 ? 1.0 : widget.velocity) * 1000)
            .round();
    if (loopMs <= 0) return;

    final token = ++_startToken;
    _running = true;
    _controller.duration = Duration(milliseconds: loopMs);

    bool shouldInitialPause = _needReset;
    if (_needReset) {
      _controller.value = 0.0;
      _needReset = false;
    } else if (widget.syncKey != null) {
      // Align to a shared start time so synced items (title+artist) scroll in-phase
      final start =
          _SyncRegistry.getOrCreateStart(widget.syncKey!, DateTime.now());
      final elapsed = DateTime.now().difference(start).inMilliseconds;
      if (elapsed < 500) {
        _controller.value = 0.0;
        shouldInitialPause = true;
      } else {
        final initialValue =
            ((elapsed % loopMs) / loopMs).clamp(0.0, 1.0).toDouble();
        _controller.value = initialValue;
      }
    } else {
      _controller.value = 0.0;
      shouldInitialPause = true;
    }

    if (shouldInitialPause) {
      await Future.delayed(const Duration(milliseconds: 500));
      if (_isDisposed || !mounted || token != _startToken || !_shouldScroll) {
        return;
      }
      if (widget.syncKey != null) {
        _SyncRegistry.setStart(widget.syncKey!, DateTime.now());
      }
    }

    // start continuous repeating animation
    _controller.repeat();
  }

  @override
  void didUpdateWidget(covariant AutoScrollText oldWidget) {
    super.didUpdateWidget(oldWidget);
    // If the text or sync key changed, stop and reset so build() starts
    // cleanly from 0.0 with the new text's duration.
    if (oldWidget.text != widget.text || oldWidget.syncKey != widget.syncKey) {
      _startToken++;
      _needReset = true;
      if (_running && !_isDisposed) {
        _controller.stop();
        _controller.value = 0.0;
        _running = false;
      } else if (!_isDisposed) {
        _controller.value = 0.0;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : media.size.width;
        final TextStyle textStyle = DefaultTextStyle.of(context).style.merge(widget.style);
        final tp = TextPainter(
          text: TextSpan(text: widget.text, style: textStyle),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        )..layout();
        final textWidth = tp.width;
        final textHeight = tp.height;
        final shouldScrollNow = textWidth > maxWidth - 1.0;

        // Always check for external sync bumps so we can reset even if sizes
        // did not change (important when opening/closing the full screen player).
        if (widget.syncKey != null) {
          final gen = _SyncRegistry.generation(widget.syncKey!);
          if (gen != _seenSyncGen) {
            _seenSyncGen = gen;
            // Schedule reset after build to avoid calling setState during build.
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted || _isDisposed) return;
              if (_running) {
                _controller.stop();
                _controller.value = 0.0;
                _controller.repeat();
              } else {
                _needReset = true;
              }
            });
          }
        }

        if (textWidth != _textWidth ||
            maxWidth != _containerWidth ||
            shouldScrollNow != _shouldScroll) {
          final wasRunning = _running;
          final oldTextWidth = _textWidth;
          _textWidth = textWidth;
          _containerWidth = maxWidth;
          _shouldScroll = shouldScrollNow;

          if (_shouldScroll && !wasRunning) {
            // start marquee in a microtask so layout completes
            Future.microtask(() => _startMarquee());
          } else if (_shouldScroll && wasRunning) {
            // update running animation to match new text width while preserving phase
            final double gap = widget.gap;
            final oldLoop = oldTextWidth + gap;
            final newLoop = _textWidth + gap;
            if (oldLoop > 0 && newLoop > 0) {
              final fraction = _controller.value;
              final newLoopMs = (newLoop /
                      (widget.velocity <= 0 ? 1.0 : widget.velocity) *
                      1000)
                  .round();
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted || _isDisposed) return;
                _controller.duration = Duration(milliseconds: max(1, newLoopMs));
                _controller.value = fraction.clamp(0.0, 1.0);
                _controller.repeat();
              });
              // Check for external bump to the sync start time and reset if seen
              if (widget.syncKey != null) {
                final gen = _SyncRegistry.generation(widget.syncKey!);
                if (gen != _seenSyncGen) {
                  _seenSyncGen = gen;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (!mounted || _isDisposed) return;
                    _controller.stop();
                    _controller.value = 0.0;
                    _controller.repeat();
                  });
                }
              }
            }
          } else if (!_shouldScroll && wasRunning) {
            // stop running animation if it's no longer needed
            _controller.stop();
            _running = false;
          }
        }
        if (!_shouldScroll || media.disableAnimations) {
          return Text(
            widget.text,
            style: widget.style,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
          );
        }
        // Add a soft fade at the left/right edges to mask wrapping and make
        // continuous motion feel more natural. Keep the left edge opaque at
        // the start (offset == 0) so the first letter is crisp, then fade it
        // in smoothly over the first 16px of scroll.
        final double gap = widget.gap;
        final loopDistance = _textWidth + gap;
        final minCopies =
            ((_containerWidth / loopDistance).ceil() + 2).clamp(2, 8);
        final strip = RepaintBoundary(
          child: OverflowBox(
            alignment: Alignment.centerLeft,
            minWidth: 0,
            maxWidth: double.infinity,
            minHeight: textHeight,
            maxHeight: textHeight,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: List.generate(
                minCopies,
                (i) => Padding(
                  padding: EdgeInsets.only(right: gap),
                  child: Text(
                    widget.text,
                    style: widget.style,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.visible,
                  ),
                ),
              ),
            ),
          ),
        );

        return ClipRect(
          child: SizedBox(
            height: textHeight,
            width: _containerWidth,
            child: AnimatedBuilder(
              animation: _controller,
              child: strip,
              builder: (context, child) {
                final scrolledPx = _controller.value * loopDistance;
                final left = -scrolledPx;
                final leftFade = (scrolledPx / 16.0).clamp(0.0, 1.0);
                final leftColor = Color.lerp(
                  Colors.black,
                  Colors.transparent,
                  leftFade,
                )!;

                return ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (rect) => LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: [
                      leftColor,
                      Colors.black,
                      Colors.black,
                      Colors.transparent,
                    ],
                    stops: const [0.0, 0.06, 0.94, 1.0],
                  ).createShader(
                    Rect.fromLTWH(0, 0, _containerWidth, textHeight),
                  ),
                  child: Transform.translate(
                    offset: Offset(left, 0),
                    child: child,
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }
}

/// Registry to coordinate synchronized starts for groups of [AutoScrollText]
/// instances that share a `syncKey`.
class _SyncRegistry {
  static final Map<String, DateTime> _starts = {};
  static final Map<String, int> _gens = {};

  /// Returns the existing start time for [key], or sets it to [proposedStart]
  /// if not present and returns that.
  static DateTime getOrCreateStart(String key, DateTime proposedStart) {
    return _starts.putIfAbsent(key, () => proposedStart);
  }

  /// Set or overwrite the start time for [key].
  static void setStart(String key, DateTime start) => _starts[key] = start;

  /// Increment generation for [key] and set start time; used to notify
  /// listeners that a reset was requested.
  static void bumpStart(String key, DateTime start) {
    _starts[key] = start;
    _gens[key] = (_gens[key] ?? 0) + 1;
  }

  /// Return current generation for a given key (0 if none).
  static int generation(String key) => _gens[key] ?? 0;
}

class DynamicBackground extends StatelessWidget {
  final MediaItem? metadata;
  final Color fallbackColor;
  final Widget child;

  const DynamicBackground({
    super.key,
    required this.metadata,
    required this.fallbackColor,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final primaryColor = fallbackColor;

    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            primaryColor.withOpacity(0.85),
            scheme.surfaceContainerLow.withOpacity(0.95),
            scheme.surface,
          ],
        ),
      ),
      child: child,
    );
  }
}

class _LivePulseDot extends StatefulWidget {
  final Color accentColor;
  const _LivePulseDot({required this.accentColor});

  @override
  State<_LivePulseDot> createState() => _LivePulseDotState();
}

class _LivePulseDotState extends State<_LivePulseDot> with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 1),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          return Container(
            width: 8 + (3 * _controller.value),
            height: 8 + (3 * _controller.value),
            decoration: BoxDecoration(
              color: widget.accentColor,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: widget.accentColor.withOpacity(0.6 * (1.0 - _controller.value)),
                  blurRadius: 6,
                  spreadRadius: 3 * _controller.value,
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _LivePlayingLine extends StatefulWidget {
  final Color color;
  final bool isPlaying;
  final bool reverse;

  const _LivePlayingLine({
    required this.color,
    required this.isPlaying,
    this.reverse = false,
  });

  @override
  State<_LivePlayingLine> createState() => _LivePlayingLineState();
}

class _LivePlayingLineState extends State<_LivePlayingLine> with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    );
    if (widget.isPlaying) {
      _controller.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant _LivePlayingLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPlaying != oldWidget.isPlaying) {
      if (widget.isPlaying) {
        _controller.repeat();
      } else {
        _controller.stop();
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return CustomPaint(
          size: const Size(double.infinity, 12),
          painter: _WavePainter(
            color: widget.color,
            progress: _controller.value,
            reverse: widget.reverse,
            isPlaying: widget.isPlaying,
          ),
        );
      },
    );
  }
}

class _WavePainter extends CustomPainter {
  final Color color;
  final double progress;
  final bool reverse;
  final bool isPlaying;

  _WavePainter({
    required this.color,
    required this.progress,
    required this.reverse,
    required this.isPlaying,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final double midY = size.height / 2;
    const double barHeight = 12.0;

    final Rect rect = Rect.fromLTWH(0, midY - (barHeight / 2), size.width, barHeight);

    // Fade out as the bars approach the central LIVE text
    final shader = LinearGradient(
      colors: reverse
          ? [color.withOpacity(0.0), color]
          : [color, color.withOpacity(0.0)],
    ).createShader(rect);

    final paint = Paint()
      ..shader = shader
      ..style = PaintingStyle.fill;

    final RRect rrect = RRect.fromRectAndRadius(
      rect,
      const Radius.circular(barHeight / 2),
    );
    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(covariant _WavePainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.color != color ||
        oldDelegate.isPlaying != isPlaying;
  }
}

class _M3TrackHeadThumbShape extends SliderComponentShape {
  const _M3TrackHeadThumbShape();

  @override
  Size getPreferredSize(bool isEnabled, bool isInteractive) {
    return const Size(12.0, 34.0);
  }

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final Canvas canvas = context.canvas;
    final Paint paint = Paint()
      ..color = sliderTheme.thumbColor ?? Colors.white
      ..style = PaintingStyle.fill;

    // Beautiful vertical pill shape from Material 3
    final double t = activationAnimation.value;
    const double width = 6.0;
    final double height = 24.0 + (34.0 - 24.0) * t;
    const double radius = 3.0;

    final RRect rrect = RRect.fromRectAndRadius(
      Rect.fromCenter(center: center, width: width, height: height),
      const Radius.circular(radius),
    );
    canvas.drawRRect(rrect, paint);
  }
}

class _M3ExpressiveSliderTrackShape extends SliderTrackShape {
  final double dragFactor;
  const _M3ExpressiveSliderTrackShape({required this.dragFactor});

  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final double trackHeight = sliderTheme.trackHeight ?? 12.0;
    final double trackLeft = offset.dx;
    final double trackTop = offset.dy + (parentBox.size.height - trackHeight) / 2;
    final double trackWidth = parentBox.size.width;
    return Rect.fromLTWH(trackLeft, trackTop, trackWidth, trackHeight);
  }

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required Offset thumbCenter,
    Offset? startThumbCenter,
    Offset? endThumbCenter,
    bool isEnabled = false,
    bool isDiscrete = false,
    required TextDirection textDirection,
    Offset? secondaryOffset,
  }) {
    if (sliderTheme.trackHeight == null || sliderTheme.trackHeight! <= 0) {
      return;
    }

    final Rect trackRect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );

    final Paint activePaint = Paint()
      ..color = sliderTheme.activeTrackColor ?? Colors.blue
      ..style = PaintingStyle.fill;

    final Paint inactivePaint = Paint()
      ..color = sliderTheme.inactiveTrackColor ?? Colors.grey
      ..style = PaintingStyle.fill;

    final double trackHeight = sliderTheme.trackHeight!;
    final double radius = trackHeight / 2;

    // Track gap interpolates from 3.0px (resting) to 6.0px (dragging)
    final double currentGap = 3.0 + (6.0 - 3.0) * dragFactor;
    const double thumbWidth = 4.0;

    // Draw active track
    final double activeRight = thumbCenter.dx - (thumbWidth / 2) - currentGap;

    if (activeRight > trackRect.left) {
      final Rect activeRect = Rect.fromLTRB(
        trackRect.left,
        trackRect.top,
        activeRight,
        trackRect.bottom,
      );
      context.canvas.drawRRect(
        RRect.fromRectAndCorners(
          activeRect,
          topLeft: Radius.circular(radius),
          bottomLeft: Radius.circular(radius),
          topRight: const Radius.circular(2.0),
          bottomRight: const Radius.circular(2.0),
        ),
        activePaint,
      );
    }

    // Draw inactive track
    final double inactiveStart = thumbCenter.dx + (thumbWidth / 2) + currentGap;
    final double inactiveEnd = trackRect.right;

    if (inactiveStart < inactiveEnd) {
      final Rect inactiveRect = Rect.fromLTRB(
        inactiveStart,
        trackRect.top,
        inactiveEnd,
        trackRect.bottom,
      );
      context.canvas.drawRRect(
        RRect.fromRectAndCorners(
          inactiveRect,
          topLeft: const Radius.circular(2.0),
          bottomLeft: const Radius.circular(2.0),
          topRight: Radius.circular(radius),
          bottomRight: Radius.circular(radius),
        ),
        inactivePaint,
      );
    }
  }
}


// ── Pressable Artwork ──────────────────────────────────────────────────────
//
// Pixel-lockscreen-style press interaction: gentle scale-down on tap,
// single-overshoot spring snap-back on release.
//
class _PressableArtwork extends StatefulWidget {
  const _PressableArtwork({
    required this.child,
    required this.borderRadius,
    required this.cardColor,
    this.boxShadow,
    this.enabled = true,
    this.forcedMorphed = false,
    this.onMorphChanged,
  });

  final Widget child;
  final double borderRadius;
  final BoxShadow? boxShadow;
  final Color cardColor;

  /// Only respond to touches when the player is fully open.
  final bool enabled;
  final bool forcedMorphed;
  final ValueChanged<bool>? onMorphChanged;

  @override
  State<_PressableArtwork> createState() => _PressableArtworkState();
}

class _PressableArtworkState extends State<_PressableArtwork>
    with TickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    lowerBound: -0.15,
    upperBound: 1.15,
    value: 0.0,
  );

  late final AnimationController _rotationCtrl = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 30),
  );

  Timer? _pressDelayTimer;
  Timer? _longPressTimer;
  bool _isLockedMorphed = false;
  bool _isDisposed = false;
  Offset? _startOffset;

  @override
  void initState() {
    super.initState();
    if (widget.forcedMorphed) {
      _isLockedMorphed = true;
      _ctrl.value = 1.0;
      _rotationCtrl.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant _PressableArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.forcedMorphed != oldWidget.forcedMorphed &&
        (!widget.forcedMorphed || !widget.enabled)) {
      _isLockedMorphed = widget.forcedMorphed;
      _ctrl.value = widget.forcedMorphed ? 1.0 : 0.0;
      if (widget.forcedMorphed) {
        _rotationCtrl.repeat();
      } else {
        _rotationCtrl.stop();
        _rotationCtrl.value = 0.0;
      }
    }
  }

  double get _scale => lerpDouble(1.0, 0.96, _ctrl.value.clamp(0.0, 1.0))!;

  void _onPointerDown(PointerDownEvent event) {
    if (!widget.enabled || !mounted || _isDisposed) return;
    _startOffset = event.position;
    _pressDelayTimer?.cancel();
    _longPressTimer?.cancel();
    
    if (_isLockedMorphed) {
      // If already morphed, a tap will unlock and reset it
      _isLockedMorphed = false;
      widget.onMorphChanged?.call(false);
      _handleRelease();
      return;
    }
    
    // Delay press-down scale slightly so swipes never invalidate the artwork layer.
    _pressDelayTimer = Timer(const Duration(milliseconds: 90), () {
      if (!mounted || _isDisposed || _startOffset == null) return;
      _ctrl.animateTo(
        0.15,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOutCubic,
      );
    });

    _longPressTimer = Timer(const Duration(milliseconds: 250), () {
      if (!mounted || _isDisposed) return;
      _isLockedMorphed = true;
      widget.onMorphChanged?.call(true);
      final settings = context.read<SettingsModel>();
      if (settings.hapticsEnabled && settings.hapticsOnLongPress) {
        HapticFeedback.lightImpact();
      }
      // Silky-smooth spring morph transition
      const desc = SpringDescription(mass: 1.0, stiffness: 150.0, damping: 20.0);
      _ctrl.animateWith(SpringSimulation(desc, _ctrl.value, 1.0, 0.0));
      _rotationCtrl.repeat();
    });
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (!mounted || _isDisposed || _startOffset == null) return;
    final difference = (event.position - _startOffset!).distance;
    if (difference > 10.0) { // If they moved their finger > 10 pixels, cancel the long press
      _startOffset = null;
      _pressDelayTimer?.cancel();
      _longPressTimer?.cancel();
      if (!_isLockedMorphed) {
        _handleRelease();
      }
    }
  }

  void _onPointerUp(PointerUpEvent _) {
    _startOffset = null;
    if (!mounted || _isDisposed) return;
    // Only release if we didn't complete the long press to lock the morph
    if (!_isLockedMorphed) {
      _handleRelease();
    }
  }

  void _onPointerCancel(PointerCancelEvent _) {
    _startOffset = null;
    if (!mounted || _isDisposed) return;
    if (!_isLockedMorphed) {
      _handleRelease();
    }
  }

  void _handleRelease() {
    _pressDelayTimer?.cancel();
    _longPressTimer?.cancel();
    if (!mounted || _isDisposed) return;
    if (_ctrl.value == 0.0 && _rotationCtrl.value == 0.0) return;
    _rotationCtrl.stop();
    _rotationCtrl.animateTo(0.0, duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
    
    // Silky-smooth spring release transition
    const desc = SpringDescription(mass: 1.0, stiffness: 180.0, damping: 22.0);
    _ctrl.animateWith(SpringSimulation(desc, _ctrl.value, 0.0, 0.0));
  }

  @override
  void dispose() {
    _isDisposed = true;
    _pressDelayTimer?.cancel();
    _longPressTimer?.cancel();
    _ctrl.dispose();
    _rotationCtrl.dispose();
    super.dispose();
  }

  // Pre-calculate path points once per frame using polar superellipse (squircle) math
  Path _generateMorphedPath(Size size, double progress, double rotationAngle) {
    if (progress == 0.0 && rotationAngle == 0.0) {
      return Path()
        ..addRRect(RRect.fromRectAndRadius(
          Offset.zero & size,
          Radius.circular(widget.borderRadius),
        ));
    }

    final double w = size.width;
    final double h = size.height;
    final double cx = w / 2;
    final double cy = h / 2;
    final double maxR = min(w, h) / 2;
    
    // Cookie shape parameters
    final double amp = maxR * 0.065; 
    final double avgR = maxR - amp; 

    final Path path = Path();
    const int totalPoints = 180; // Perfectly uniform sample density

    for (int i = 0; i < totalPoints; i++) {
      final double phi = (i * 2.0 * pi) / totalPoints;
      final double cosPhi = cos(phi);
      final double sinPhi = sin(phi);

      // Squircle (Superellipse) radius: r = 1 / (|cos(phi)/a|^n + |sin(phi)/b|^n)^(1/n)
      // n = 16.0 renders a standard rounded square with subtle corners (matching 20px border radius)
      final double termX = pow((cosPhi / (w / 2)).abs(), 16.0).toDouble();
      final double termY = pow((sinPhi / (h / 2)).abs(), 16.0).toDouble();
      final double rSquircle = 1.0 / pow(termX + termY, 1.0 / 16.0);

      // Cookie radius (7 lobes, rotated dynamically)
      final double rCookie = avgR + amp * cos(7 * (phi - rotationAngle));
      
      // Lerp the radius at the exact same angle to guarantee perfect symmetry and zero distortion
      final double r = lerpDouble(rSquircle, rCookie, progress)!;
      
      final double x = cx + r * cosPhi;
      final double y = cy + r * sinPhi;
      
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    
    path.close();
    return path;
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: widget.enabled ? _onPointerDown : null,
      onPointerMove: widget.enabled ? _onPointerMove : null,
      onPointerUp: widget.enabled ? _onPointerUp : null,
      onPointerCancel: widget.enabled ? _onPointerCancel : null,
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: Listenable.merge([_ctrl, _rotationCtrl]),
          builder: (context, child) {
            final double progress = _ctrl.value.clamp(0.0, 1.0);
            final double morphProgress =
                ((progress - 0.16) / 0.84).clamp(0.0, 1.0);
            final double rotationAngle = _rotationCtrl.value * 2.0 * pi;

            if (morphProgress == 0.0 && rotationAngle == 0.0) {
              final radius = BorderRadius.circular(widget.borderRadius);
              return Transform.scale(
                scale: _scale,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: radius,
                    color: const Color(0xFF121212),
                    boxShadow: widget.boxShadow != null
                        ? [widget.boxShadow!]
                        : null,
                  ),
                  child: ClipRRect(
                    borderRadius: radius,
                    clipBehavior: Clip.antiAlias,
                    child: child!,
                  ),
                ),
              );
            }

            return LayoutBuilder(
              builder: (context, constraints) {
                final Size size = Size(constraints.maxWidth, constraints.maxHeight);
                final Path morphedPath = _generateMorphedPath(size, morphProgress, rotationAngle);
                
                return Transform.scale(
                  scale: _scale,
                  child: CustomPaint(
                    painter: widget.boxShadow != null
                        ? _SharedPathShadowPainter(
                            path: morphedPath,
                            shadow: widget.boxShadow!,
                          )
                        : null,
                    child: ClipPath(
                      clipper: _SharedPathClipper(path: morphedPath),
                      clipBehavior: Clip.antiAlias,
                      child: Container(
                        color: const Color(0xFF121212),
                        child: child!,
                      ),
                    ),
                  ),
                );
              },
            );
          },
          child: widget.child,
        ),
      ),
    );
  }
}

class _SharedPathShadowPainter extends CustomPainter {
  final Path path;
  final BoxShadow shadow;

  _SharedPathShadowPainter({required this.path, required this.shadow});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = shadow.color
      ..isAntiAlias = true
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, shadow.blurRadius);
    
    canvas.save();
    canvas.translate(shadow.offset.dx, shadow.offset.dy);
    canvas.drawPath(path, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SharedPathShadowPainter oldDelegate) {
    return oldDelegate.path != path || oldDelegate.shadow != shadow;
  }
}

class _SharedPathClipper extends CustomClipper<Path> {
  final Path path;

  _SharedPathClipper({required this.path});

  @override
  Path getClip(Size size) => path;

  @override
  bool shouldReclip(covariant _SharedPathClipper oldClipper) {
    return oldClipper.path != path;
  }
}

class _PlayerProgressBar extends StatefulWidget {
  const _PlayerProgressBar();

  @override
  State<_PlayerProgressBar> createState() => _PlayerProgressBarState();
}

class _PlayerProgressBarState extends State<_PlayerProgressBar> {
  double? _dragValue;
  DateTime? _lastSeekTime;
  Stream<(Duration, Duration)>? _progressStream;
  AudioPlayerService? _cachedAudioService;
  String? _lastTrackKey;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final audioService = context.read<AudioPlayerService>();
    if (_cachedAudioService != audioService) {
      _cachedAudioService = audioService;
      _progressStream = Rx.combineLatest2(
        audioService.player.positionStream,
        audioService.stableDurationStream,
        (position, duration) => (position, duration),
      ).asBroadcastStream();
    }
  }

  void _triggerHapticScrub() {
    final settings = Provider.of<SettingsModel>(context, listen: false);
    if (settings.hapticsEnabled && settings.hapticsOnSliderScrubbing) {
      HapticFeedback.selectionClick();
    }
  }

  String _formatDuration(Duration duration) {
    String twoDigits(int n) => n.toString().padLeft(2, '0');
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60);
    final seconds = duration.inSeconds.remainder(60);

    if (hours > 0) {
      return '$hours:${twoDigits(minutes)}:${twoDigits(seconds)}';
    }
    return '$minutes:${twoDigits(seconds)}';
  }

  @override
  Widget build(BuildContext context) {
    final audioService = context.watch<AudioPlayerService>();
    final isRadio = audioService.isRadioPlaying;
    final trackKey =
        '${audioService.activeQueueIndex}_${audioService.currentTrack?.id ?? ""}';
    if (_lastTrackKey != trackKey) {
      _lastTrackKey = trackKey;
      _dragValue = null;
    }

    return StreamBuilder<(Duration, Duration)>(
      stream: _progressStream,
      builder: (context, snapshot) {
        if (!snapshot.hasData) return const SizedBox(height: 48);

        final rawPosition = snapshot.data!.$1;
        final rawDuration = snapshot.data!.$2;
        final duration = audioService.effectiveDuration(rawDuration);
        final position = (duration != Duration.zero && rawPosition > duration)
            ? duration
            : rawPosition;

        if (isRadio || duration == Duration.zero) {
          final theme = Theme.of(context);
          final trackColor = theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.35);
          final isPlaying = audioService.player.playing;
          return Container(
            height: 48,
            alignment: Alignment.center,
            child: Row(
              children: [
                Expanded(
                  child: _LivePlayingLine(
                    color: trackColor,
                    isPlaying: isPlaying,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    'LIVE',
                    style: TextStyle(
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.8),
                      fontSize: 13,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.5,
                    ),
                  ),
                ),
                Expanded(
                  child: _LivePlayingLine(
                    color: trackColor,
                    isPlaying: isPlaying,
                    reverse: true,
                  ),
                ),
              ],
            ),
          );
        }

        final double value = min<double>(
          (_dragValue ?? position.inMilliseconds.toDouble()),
          duration.inMilliseconds.toDouble(),
        );

        final percent = duration.inMilliseconds > 0 ? value / duration.inMilliseconds : 0.0;
        final isPlaying = audioService.player.playing;

        return Column(
          children: [
            M3ESlider(
              value: value.clamp(0.0, duration.inMilliseconds.toDouble()),
              min: 0.0,
              max: duration.inMilliseconds.toDouble(),
              onChanged: duration.inMilliseconds > 0
                  ? (val) {
                      final maxVal = duration.inMilliseconds.toDouble();
                      final threshold = (maxVal * 0.025).clamp(1000.0, 3000.0);
                      double adjustedVal = val;
                      if (val <= threshold) {
                        adjustedVal = 0.0;
                      } else if (maxVal - val <= threshold) {
                        adjustedVal = maxVal;
                      }

                      final prevVal = _dragValue ?? position.inMilliseconds.toDouble();
                      final step = (duration.inMilliseconds / 10).clamp(5000.0, 30000.0);
                      final prevStepIndex = (prevVal / step).floor();
                      final currentStepIndex = (adjustedVal / step).floor();
                      if (currentStepIndex != prevStepIndex) {
                        _triggerHapticScrub();
                      }
                      setState(() => _dragValue = adjustedVal);
                    }
                  : null,
              onChangeEnd: duration.inMilliseconds > 0
                  ? (value) {
                      final targetVal = _dragValue ?? value;
                      final maxVal = duration.inMilliseconds.toDouble();
                      final threshold = (maxVal * 0.025).clamp(1000.0, 3000.0);
                      double adjustedVal = targetVal;
                      if (targetVal <= threshold) {
                        adjustedVal = 0.0;
                      } else if (maxVal - targetVal <= threshold) {
                        adjustedVal = maxVal;
                      }

                      audioService.player.seek(
                        audioService.seekPositionFromDisplay(
                          Duration(milliseconds: adjustedVal.round()),
                        ),
                      );
                      setState(() {
                        _dragValue = null;
                        _lastSeekTime = null;
                      });
                    }
                  : null,
              decoration: M3ESliderDecoration(
                trackHeight: 12.0,
                thumbWidth: 4.0,
                thumbHeight: 24.0,
                haptic: M3EHapticFeedback.light,
                colors: M3ESliderDefaults.colors(context).copyWith(
                  activeTrackColor: Theme.of(context).colorScheme.primary,
                  inactiveTrackColor: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.3),
                  thumbColor: Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  _formatDuration(Duration(milliseconds: value.round())),
                  style: TextStyle(color: Colors.grey.shade400),
                ),
                Text(
                  _formatDuration(duration),
                  style: TextStyle(color: Colors.grey.shade400),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _PlayerPlaybackControls extends StatelessWidget {
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;

  const _PlayerPlaybackControls({
    this.onPrevious,
    this.onNext,
  });

  void _triggerHapticTap(BuildContext context) {
    final settings = Provider.of<SettingsModel>(context, listen: false);
    if (settings.hapticsEnabled && settings.hapticsOnButtonTaps) {
      HapticFeedback.lightImpact();
    }
  }

  void _triggerHapticPlayPause(BuildContext context) {
    final settings = Provider.of<SettingsModel>(context, listen: false);
    if (settings.hapticsEnabled && settings.hapticsOnButtonTaps) {
      HapticFeedback.mediumImpact();
    }
  }

  @override
  Widget build(BuildContext context) {
    final audioService = context.watch<AudioPlayerService>();
    final settings = context.watch<SettingsModel>();
    final isRadio = audioService.isRadioPlaying;

    return StreamBuilder<PlayerState>(
      stream: audioService.player.playerStateStream,
      initialData: audioService.player.playerState,
      builder: (context, snapshot) {
        final playing = snapshot.data?.playing ?? audioService.player.playing;
        return Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _DragSafeButton(
                  debugLabel: 'fs_shuffle',
                  blockVerticalDrag: true,
                  onPressed: isRadio
                      ? null
                      : () {
                          _triggerHapticTap(context);
                          audioService.toggleShuffle();
                        },
                  child: VoxelPlayerControlButton(
                    isActive: !isRadio && audioService.isShuffling,
                    onPressed: () {},
                    child: Padding(
                      padding: const EdgeInsets.all(12.0),
                      child: Icon(
                        Icons.shuffle,
                        color: isRadio
                            ? Colors.grey.shade600
                            : audioService.isShuffling
                                ? Theme.of(context).colorScheme.primary
                                : Colors.grey.shade400,
                        size: 28,
                      ),
                    ),
                  ),
                ),
                // Central grouped controls
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _DragSafeButton(
                      debugLabel: 'fs_prev',
                      blockVerticalDrag: true,
                      onPressed: isRadio
                          ? null
                          : () {
                              _triggerHapticTap(context);
                              if (onPrevious != null) {
                                onPrevious!();
                              } else {
                                audioService.skipToPrevious();
                              }
                            },
                      child: const VoxelPlayerControlButton(
                        onPressed: _noOp,
                        child: Padding(
                          padding: EdgeInsets.symmetric(horizontal: 8.0, vertical: 12.0),
                          child: Icon(
                            Icons.skip_previous,
                            color: Colors.white,
                            size: 36,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onVerticalDragStart: (details) {
                        if (DebugTracer.instance.enabled) {
                          DebugTracer.instance.log(
                            'INPUT',
                            'VoxelPlayPauseButton blocked vdrag start pos=(${details.globalPosition.dx.toStringAsFixed(0)},${details.globalPosition.dy.toStringAsFixed(0)})',
                          );
                        }
                      },
                      onVerticalDragUpdate: (_) {},
                      onVerticalDragEnd: (details) {
                        if (DebugTracer.instance.enabled) {
                          DebugTracer.instance.log(
                            'INPUT',
                            'VoxelPlayPauseButton blocked vdrag end vy=${(details.primaryVelocity ?? 0).round()}',
                          );
                        }
                      },
                      child: VoxelPlayPauseButton(
                        isPlaying: playing,
                        isCookieEnabled: settings.cookiePlayPauseEnabled,
                        size: 72.0,
                        onPressed: () {
                          _triggerHapticPlayPause(context);
                          audioService.playPause();
                        },
                      ),
                    ),
                    const SizedBox(width: 16),
                    _DragSafeButton(
                      debugLabel: 'fs_next',
                      blockVerticalDrag: true,
                      onPressed: isRadio
                          ? null
                          : () {
                              _triggerHapticTap(context);
                              if (onNext != null) {
                                onNext!();
                              } else {
                                audioService.skipToNext();
                              }
                            },
                      child: const VoxelPlayerControlButton(
                        onPressed: _noOp,
                        child: Padding(
                          padding: EdgeInsets.symmetric(horizontal: 8.0, vertical: 12.0),
                          child: Icon(
                            Icons.skip_next,
                            color: Colors.white,
                            size: 36,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                _DragSafeButton(
                  debugLabel: 'fs_repeat',
                  blockVerticalDrag: true,
                  onPressed: isRadio
                      ? null
                      : () {
                          _triggerHapticTap(context);
                          audioService.cycleRepeatMode();
                        },
                  child: VoxelPlayerControlButton(
                    isActive: !isRadio && audioService.loopMode != LoopMode.off,
                    onPressed: () {},
                    child: Padding(
                      padding: const EdgeInsets.all(12.0),
                      child: Icon(
                        audioService.loopMode == LoopMode.one
                            ? Icons.repeat_one
                            : Icons.repeat,
                        color: isRadio
                            ? Colors.grey.shade600
                            : audioService.loopMode != LoopMode.off
                                ? Theme.of(context).colorScheme.primary
                                : Colors.grey.shade400,
                        size: 28,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 28),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 48.0),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onVerticalDragStart: (details) {
                    if (DebugTracer.instance.enabled) {
                      DebugTracer.instance.log(
                        'INPUT',
                        'ExpressiveButtonRow blocked vdrag start pos=(${details.globalPosition.dx.toStringAsFixed(0)},${details.globalPosition.dy.toStringAsFixed(0)})',
                      );
                    }
                  },
                  onVerticalDragUpdate: (_) {},
                  onVerticalDragEnd: (details) {
                    if (DebugTracer.instance.enabled) {
                      DebugTracer.instance.log(
                        'INPUT',
                        'ExpressiveButtonRow blocked vdrag end vy=${(details.primaryVelocity ?? 0).round()}',
                      );
                    }
                  },
                  child: ExpressiveButtonRow(
                  height: 44.0,
                  left: SquishyButtonParams(
                    icon: const Icon(Icons.music_note_rounded),
                    label: const Text('Lyrics'),
                    backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
                    foregroundColor: Theme.of(context).colorScheme.onSurface,
                    onTap: () {
                      _triggerHapticTap(context);
                      Navigator.push(
                        context,
                        PageRouteBuilder(
                          opaque: false,
                          barrierColor: Colors.black54,
                          barrierDismissible: false,
                          transitionDuration: const Duration(milliseconds: 300),
                          reverseTransitionDuration:
                              const Duration(milliseconds: 250),
                          pageBuilder: (context, animation, secondaryAnimation) {
                            return const FullScreenLyricsView();
                          },
                          transitionsBuilder:
                              (context, animation, secondaryAnimation, child) {
                            return SlideTransition(
                              position: Tween<Offset>(
                                begin: const Offset(0, 1),
                                end: Offset.zero,
                              ).animate(CurvedAnimation(
                                parent: animation,
                                curve: Curves.easeOutCubic,
                                reverseCurve: Curves.easeInCubic,
                              )),
                              child: child,
                            );
                          },
                        ),
                      );
                    },
                  ),
                  right: SquishyButtonParams(
                    icon: const Icon(Icons.queue_music_rounded),
                    label: const Text('Queue'),
                    backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
                    foregroundColor: Theme.of(context).colorScheme.onSurface,
                    onTap: () {
                      _triggerHapticTap(context);
                      showModalBottomSheet(
                        context: context,
                        isScrollControlled: true,
                        useRootNavigator: true,
                        enableDrag: true,
                        backgroundColor: Colors.transparent,
                        elevation: 0,
                        barrierColor: Colors.black.withValues(alpha: 0.5),
                        builder: (ctx) => const DraggableQueueSheet(),
                      );
                    },
                  ),
                ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Pure-GPU 3-slot horizontal spring carousel (prev / current / next) with zero
/// PageView/ScrollPosition overhead and velocity-matched [SpringSimulation].
class _SwipeTrackCarousel extends StatefulWidget {
  final String trackKey;
  final bool canPrev;
  final bool canNext;
  final bool clipOverflow;
  final bool deferHitTest;
  final bool Function()? isBlocked;
  final ValueChanged<bool> onDragStateChanged;
  final ValueChanged<int> onCommit;
  final ValueChanged<double>? onVerticalFallbackUpdate;
  final ValueChanged<double>? onVerticalFallbackEnd;
  final Widget prevChild;
  final Widget currentChild;
  final Widget nextChild;

  const _SwipeTrackCarousel({
    super.key,
    required this.trackKey,
    required this.canPrev,
    required this.canNext,
    this.clipOverflow = true,
    this.deferHitTest = false,
    this.isBlocked,
    required this.onDragStateChanged,
    required this.onCommit,
    this.onVerticalFallbackUpdate,
    this.onVerticalFallbackEnd,
    required this.prevChild,
    required this.currentChild,
    required this.nextChild,
  });

  @override
  State<_SwipeTrackCarousel> createState() => _SwipeTrackCarouselState();
}

class _SwipeTrackCarouselState extends State<_SwipeTrackCarousel>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController.unbounded(
    vsync: this,
    value: 0.0,
  );
  bool _dragging = false;
  bool _awaitingTrackChange = false;
  bool _verticalDominant = false;
  bool _handedOffToVertical = false;
  Offset? _pointerStart;
  double _lastPointerY = 0.0;
  int _lastPointerTimeUs = 0;
  double _lastVerticalVel = 0.0;
  double _totalDx = 0.0;
  double _totalDy = 0.0;
  int _gestureToken = 0;
  int _pendingOffset = 0;
  final List<int> _queuedSkips = <int>[];
  bool _isAnimatingButtonSkip = false;
  bool _boundaryHapticFired = false;
  Timer? _commitFallbackTimer;
  double _width = 1.0;

  @override
  void didUpdateWidget(covariant _SwipeTrackCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Do not reset _ctrl.value while an active drag or in-flight skip slide
    // is running, so rapid button clicks never cancel the slide mid-flight.
    if (oldWidget.trackKey != widget.trackKey &&
        !_dragging &&
        !_isAnimatingButtonSkip &&
        _pendingOffset == 0) {
      _awaitingTrackChange = false;
      _commitFallbackTimer?.cancel();
      _ctrl.value = 0.0;
    }
  }

  @override
  void dispose() {
    _gestureToken++;
    _commitFallbackTimer?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> triggerBoundaryBounce(int offset) async {
    if (_dragging || offset == 0) return;
    _queuedSkips.clear();
    await _playBoundaryNudge(offset);
  }

  Future<void> triggerSkip(int offset) async {
    if (_dragging || offset == 0) {
      if (DebugTracer.instance.enabled && _dragging) {
        DebugTracer.instance.log(
          'INPUT',
          'triggerSkip($offset) ignored while dragging',
        );
      }
      return;
    }
    if (DebugTracer.instance.enabled) {
      DebugTracer.instance.log(
        'INPUT',
        'triggerSkip($offset) queued=${_queuedSkips.length} anim=$_isAnimatingButtonSkip canPrev=${widget.canPrev} canNext=${widget.canNext}',
      );
    }
    if ((offset > 0 && !widget.canNext) || (offset < 0 && !widget.canPrev)) {
      _queuedSkips.clear();
      await _playBoundaryNudge(offset);
      return;
    }
    if (_isAnimatingButtonSkip) {
      if (_queuedSkips.length < 12) {
        _queuedSkips.add(offset);
      }
      return;
    }
    _queuedSkips.clear();
    _isAnimatingButtonSkip = true;
    try {
      int pendingDelta = offset;
      await _runSingleButtonSkip(offset, isRapidFollowUp: false);
      while (mounted && _queuedSkips.isNotEmpty) {
        final nextOffset = _queuedSkips.removeAt(0);
        // Only apply boundary guard if we haven't already stepped away from it.
        if (pendingDelta == 0 &&
            ((nextOffset > 0 && !widget.canNext) ||
                (nextOffset < 0 && !widget.canPrev))) {
          _queuedSkips.clear();
          await _playBoundaryNudge(nextOffset);
          break;
        }
        pendingDelta += nextOffset;
        _ctrl.value = 0.0;
        await _runSingleButtonSkip(nextOffset, isRapidFollowUp: true);
      }
    } finally {
      _isAnimatingButtonSkip = false;
    }
  }

  Future<void> _runSingleButtonSkip(
    int offset, {
    required bool isRapidFollowUp,
  }) async {
    final token = ++_gestureToken;
    _awaitingTrackChange = false;
    _commitFallbackTimer?.cancel();
    _ctrl.stop();
    if (_ctrl.value != 0.0 && !isRapidFollowUp) {
      _ctrl.value = 0.0;
    }
    _pendingOffset = offset;
    final targetX = offset > 0 ? -_width : _width;
    final isRapid = isRapidFollowUp || _queuedSkips.isNotEmpty;
    // Material 3 Emphasized Decelerate: fast launch with a silky, deterministic settle.
    const m3eDecelerate = Cubic(0.05, 0.7, 0.1, 1.0);
    await _ctrl.animateTo(
      targetX,
      duration: Duration(milliseconds: isRapid ? 110 : 200),
      curve: m3eDecelerate,
    );
    if (!mounted || token != _gestureToken) return;
    _ctrl.value = targetX;
    _pendingOffset = 0;
    widget.onDragStateChanged(false);
    _awaitingTrackChange = true;
    _commitFallbackTimer?.cancel();
    _commitFallbackTimer = Timer(const Duration(milliseconds: 180), () {
      if (mounted && _awaitingTrackChange && !_isAnimatingButtonSkip) {
        _awaitingTrackChange = false;
        if (!_dragging) _ctrl.value = 0.0;
      }
    });
    widget.onCommit(offset);
  }

  Future<void> _playBoundaryNudge(int offset) async {
    final token = ++_gestureToken;
    _awaitingTrackChange = false;
    _pendingOffset = 0;
    _commitFallbackTimer?.cancel();
    _ctrl.stop();

    final dir = offset > 0 ? -1.0 : 1.0;
    final maxBounce = (_width * 0.14).clamp(24.0, 44.0);
    final peakTarget = (_width * 0.11).clamp(20.0, 38.0);
    final startX = _ctrl.value.clamp(-maxBounce, maxBounce);
    // Keep a strong outward kick even when tapped rapidly mid-rebound.
    final velocity = dir * peakTarget * 34.0;

    HapticFeedback.selectionClick();
    const spring = SpringDescription(
      mass: 1.0,
      stiffness: 280.0,
      damping: 19.0,
    );
    await _ctrl.animateWith(SpringSimulation(spring, startX, 0.0, velocity));
    if (mounted && token == _gestureToken) {
      _ctrl.value = 0.0;
    }
  }

  Future<void> _settleAndCommit(int offset, {double velocity = 0.0}) async {
    final token = ++_gestureToken;
    _pendingOffset = offset;
    final targetX = offset == 0 ? 0.0 : (offset > 0 ? -_width : _width);
    final remainingPx = (targetX - _ctrl.value).abs();
    final remainingFrac = (remainingPx / _width).clamp(0.0, 1.0);
    final absVel = velocity.abs();
    final int settleMs;
    if (offset == 0) {
      settleMs = (remainingFrac * 200).round().clamp(90, 200);
    } else if (absVel > 350.0) {
      settleMs = (remainingPx / absVel * 1000.0).round().clamp(80, 175);
    } else {
      settleMs = (remainingFrac * 220).round().clamp(90, 220);
    }
    const m3eDecelerate = Cubic(0.05, 0.7, 0.1, 1.0);
    await _ctrl.animateTo(
      targetX,
      duration: Duration(milliseconds: settleMs),
      curve: m3eDecelerate,
    );
    if (!mounted || token != _gestureToken) return;
    _ctrl.value = targetX;
    _pendingOffset = 0;
    widget.onDragStateChanged(false);
    if (offset != 0) {
      _awaitingTrackChange = true;
      _commitFallbackTimer?.cancel();
      _commitFallbackTimer = Timer(const Duration(milliseconds: 180), () {
        if (mounted && _awaitingTrackChange) {
          _awaitingTrackChange = false;
          if (!_dragging) _ctrl.value = 0.0;
        }
      });
      widget.onCommit(offset);
    }
  }

  void _onDragStart(DragStartDetails _) {
    final blocked = widget.isBlocked?.call() == true;
    if (_verticalDominant) {
      _dragging = false;
      if (widget.onVerticalFallbackUpdate != null && !_handedOffToVertical) {
        _handedOffToVertical = true;
        if (DebugTracer.instance.enabled) {
          DebugTracer.instance.log(
            'INPUT',
            'swipe -> vertical handoff at start dx=${_totalDx.toStringAsFixed(1)} dy=${_totalDy.toStringAsFixed(1)}',
          );
        }
        widget.onVerticalFallbackUpdate!.call(_totalDy);
      }
      return;
    }
    if (blocked) {
      if (DebugTracer.instance.enabled) {
        DebugTracer.instance.log(
          'INPUT',
          'swipe blocked isBlocked=true',
        );
      }
      _dragging = false;
      return;
    }
    _gestureToken++;
    _queuedSkips.clear();
    _isAnimatingButtonSkip = false;
    if (_pendingOffset != 0) {
      final pending = _pendingOffset;
      _pendingOffset = 0;
      widget.onCommit(pending);
    }
    _awaitingTrackChange = false;
    _boundaryHapticFired = false;
    _commitFallbackTimer?.cancel();
    _ctrl.stop();
    if (_ctrl.value != 0.0) {
      _ctrl.value = 0.0;
    }
    _dragging = true;
    widget.onDragStateChanged(true);
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (!_dragging) return;
    final maxOverscroll = (_width * 0.14).clamp(24.0, 44.0);
    double next = _ctrl.value;
    final dx = details.delta.dx;
    if ((!widget.canPrev && (next > 0 || (next == 0 && dx > 0))) ||
        (!widget.canNext && (next < 0 || (next == 0 && dx < 0)))) {
      final tension = (1.0 - (next.abs() / maxOverscroll)).clamp(0.12, 1.0);
      next += dx * 0.36 * tension;
      if (!_boundaryHapticFired && next.abs() > 8.0) {
        _boundaryHapticFired = true;
        HapticFeedback.selectionClick();
      }
      _ctrl.value = !widget.canPrev
          ? next.clamp(0.0, maxOverscroll)
          : next.clamp(-maxOverscroll, 0.0);
      return;
    }
    next += dx;
    if (!widget.canPrev && next > 0) next = next.clamp(0.0, maxOverscroll);
    if (!widget.canNext && next < 0) next = next.clamp(-maxOverscroll, 0.0);
    _ctrl.value = next.clamp(-_width, _width);
  }

  Future<void> _onDragEnd(DragEndDetails details) async {
    if (!_dragging) return;
    _dragging = false;
    final dx = _ctrl.value;
    final vx = details.primaryVelocity ?? 0.0;
    int offset = 0;
    if (!_verticalDominant) {
      if (widget.canNext &&
          (dx <= -_width * 0.22 || (dx <= -24.0 && vx <= -300.0))) {
        offset = 1;
      } else if (widget.canPrev &&
          (dx >= _width * 0.22 || (dx >= 24.0 && vx >= 300.0))) {
        offset = -1;
      }
    }
    if (DebugTracer.instance.enabled) {
      DebugTracer.instance.log(
        'INPUT',
        'swipe end dx=${dx.toStringAsFixed(1)} vx=${vx.round()} -> offset=$offset (vertical=$_verticalDominant)',
      );
    }
    await _settleAndCommit(offset, velocity: vx);
  }

  Future<void> _onDragCancel() async {
    if (!_dragging) return;
    _dragging = false;
    _pendingOffset = 0;
    widget.onDragStateChanged(false);
    final token = ++_gestureToken;
    await _ctrl.animateTo(
      0.0,
      duration: const Duration(milliseconds: 140),
      curve: const Cubic(0.05, 0.7, 0.1, 1.0),
    );
    if (mounted && token == _gestureToken) {
      _ctrl.value = 0.0;
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _width = constraints.maxWidth > 0 ? constraints.maxWidth : 1.0;
        final flow = Flow(
          delegate: _CarouselFlowDelegate(
            offset: _ctrl,
            canPrev: widget.canPrev,
            canNext: widget.canNext,
          ),
          children: [
            RepaintBoundary(child: widget.prevChild),
            RepaintBoundary(child: widget.currentChild),
            RepaintBoundary(child: widget.nextChild),
          ],
        );
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (e) {
            _pointerStart = e.position;
            _lastPointerY = e.position.dy;
            _lastPointerTimeUs = e.timeStamp.inMicroseconds;
            _lastVerticalVel = 0.0;
            _totalDx = 0.0;
            _totalDy = 0.0;
            _verticalDominant = false;
            _handedOffToVertical = false;
          },
          onPointerMove: (e) {
            if (_pointerStart == null) return;
            final nowUs = e.timeStamp.inMicroseconds;
            final dtUs = nowUs - _lastPointerTimeUs;
            final dyStep = e.position.dy - _lastPointerY;
            if (dtUs > 0) {
              _lastVerticalVel = (dyStep / dtUs) * 1000000.0;
            }
            _lastPointerY = e.position.dy;
            _lastPointerTimeUs = nowUs;

            _totalDx = e.position.dx - _pointerStart!.dx;
            _totalDy = e.position.dy - _pointerStart!.dy;

            if (_handedOffToVertical) {
              widget.onVerticalFallbackUpdate?.call(dyStep);
              return;
            }

            if (!_verticalDominant &&
                _totalDy.abs() > 14.0 &&
                _totalDy.abs() > _totalDx.abs() * 1.05) {
              _verticalDominant = true;
              if (_dragging && _ctrl.value.abs() < 32.0) {
                _dragging = false;
                widget.onDragStateChanged(false);
                _ctrl.animateTo(
                  0.0,
                  duration: const Duration(milliseconds: 120),
                  curve: const Cubic(0.05, 0.7, 0.1, 1.0),
                );
                if (widget.onVerticalFallbackUpdate != null) {
                  _handedOffToVertical = true;
                  if (DebugTracer.instance.enabled) {
                    DebugTracer.instance.log(
                      'INPUT',
                      'swipe -> vertical handoff dx=${_totalDx.toStringAsFixed(1)} dy=${_totalDy.toStringAsFixed(1)}',
                    );
                  }
                  widget.onVerticalFallbackUpdate!.call(_totalDy);
                }
              }
            }
          },
          onPointerUp: (_) {
            if (_handedOffToVertical) {
              _handedOffToVertical = false;
              widget.onVerticalFallbackEnd?.call(_lastVerticalVel);
            }
            _pointerStart = null;
          },
          onPointerCancel: (_) {
            if (_handedOffToVertical) {
              _handedOffToVertical = false;
              widget.onVerticalFallbackEnd?.call(0.0);
            }
            _pointerStart = null;
          },
          child: GestureDetector(
            behavior: widget.deferHitTest
                ? HitTestBehavior.deferToChild
                : HitTestBehavior.opaque,
            onHorizontalDragStart: _onDragStart,
            onHorizontalDragUpdate: _onDragUpdate,
            onHorizontalDragEnd: _onDragEnd,
            onHorizontalDragCancel: _onDragCancel,
            child: widget.clipOverflow ? ClipRect(child: flow) : flow,
          ),
        );
      },
    );
  }
}

class _CarouselFlowDelegate extends FlowDelegate {
  final Animation<double> offset;
  final bool canPrev;
  final bool canNext;

  _CarouselFlowDelegate({
    required this.offset,
    required this.canPrev,
    required this.canNext,
  }) : super(repaint: offset);

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) {
    return BoxConstraints.tight(constraints.biggest);
  }

  @override
  void paintChildren(FlowPaintingContext context) {
    final width = context.size.width;
    if (width <= 0) return;
    final x = offset.value;

    if (x > 0.5 && canPrev) {
      context.paintChild(
        0,
        transform: Matrix4.translationValues(x - width, 0, 0),
      );
    }
    context.paintChild(1, transform: Matrix4.translationValues(x, 0, 0));
    if (x < -0.5 && canNext) {
      context.paintChild(
        2,
        transform: Matrix4.translationValues(x + width, 0, 0),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _CarouselFlowDelegate oldDelegate) {
    return oldDelegate.offset != offset ||
        oldDelegate.canPrev != canPrev ||
        oldDelegate.canNext != canNext;
  }
}
