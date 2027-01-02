import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import '../services/audio_service.dart';
import '../models/settings_model.dart';
import 'bottom_chrome_metrics.dart';
import 'player.dart';

class PersistentOverlay extends StatefulWidget {
  final Widget child;
  final int currentIndex;
  final Function(int) onTabChanged;
  final bool hideOfflineIndicator;
  final void Function(String? playlistId, bool isRadio, String? artistName)? onPlayingFromTap;
  final VoidCallback? onPlayerStateChanged;

  const PersistentOverlay({
    super.key,
    required this.child,
    required this.currentIndex,
    required this.onTabChanged,
    this.hideOfflineIndicator = false,
    this.onPlayingFromTap,
    this.onPlayerStateChanged,
  });

  @override
  State<PersistentOverlay> createState() => PersistentOverlayState();
}

class PersistentOverlayState extends State<PersistentOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _playerController;
  bool _hasNetwork = true;
  bool _wasCollapsed = true;
  double _stableBottomInset = 0.0;

  @override
  void initState() {
    super.initState();
    _playerController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 450),
    );
    _playerController.addListener(() {
      if (_playerController.value > 0.0) {
        final primaryFocus = FocusManager.instance.primaryFocus;
        if (primaryFocus != null && primaryFocus.hasFocus) {
          primaryFocus.unfocus();
        }
      }
      if (_playerController.value > 0.0 && _wasCollapsed) {
        _wasCollapsed = false;
        widget.onPlayerStateChanged?.call();
      } else if (_playerController.value == 0.0 && !_wasCollapsed) {
        _wasCollapsed = true;
        widget.onPlayerStateChanged?.call();
      }
    });
    _checkInitialConnection();
    Connectivity().onConnectivityChanged.listen((List<ConnectivityResult> results) {
      if (mounted) {
        setState(() {
          _hasNetwork = results.any((r) => r != ConnectivityResult.none);
        });
      }
    });
  }

  Future<void> _checkInitialConnection() async {
    final results = await Connectivity().checkConnectivity();
    if (mounted) {
      setState(() {
        _hasNetwork = results.any((r) => r != ConnectivityResult.none);
      });
    }
  }

  @override
  void dispose() {
    _playerController.dispose();
    super.dispose();
  }

  bool handleBack() {
    debugPrint('PersistentOverlay: handleBack called. PlayerController.value: ${_playerController.value}');
    if (_playerController.value > 0.0) {
      _playerController.animateTo(0.0, curve: Curves.easeOutCubic);
      return true;
    }
    return false;
  }

  bool get isExpanded => _playerController.value > 0.0;

  double _lerp(double a, double b, double t) => a + (b - a) * t;

  @override
  Widget build(BuildContext context) {
    final metrics = BottomChromeMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final isOffline = !_hasNetwork;
    final topInset = MediaQuery.of(context).padding.top;
    final rawBottomInset = MediaQuery.of(context).padding.bottom;
    if (rawBottomInset > 0) {
      _stableBottomInset = rawBottomInset;
    }
    final bottomInset = _stableBottomInset;
    // Use context.select to scope rebuilds to only isMiniPlayerVisible changes.
    // Previously context.watch<AudioPlayerService>() caused the entire overlay
    // (including nav bar and all children) to rebuild on every audio service change.
    final isPlayerVisible = context.select<AudioPlayerService, bool>(
      (s) => s.isMiniPlayerVisible,
    );
    if (!isPlayerVisible && _playerController.value > 0.0) {
      _playerController.value = 0.0;
    }
    final isKeyboardOpen = MediaQuery.of(context).viewInsets.bottom > 0;

    final customNavBar = _DraggableNavBar(
      currentIndex: widget.currentIndex,
      onTabChanged: widget.onTabChanged,
      metrics: metrics,
      bottomInset: bottomInset,
    );

    return Scaffold(
      resizeToAvoidBottomInset: false,
      backgroundColor: scheme.surface,
      body: Stack(
        children: [
          // Body Content Area
            Positioned.fill(
              child: MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  padding: MediaQuery.of(context).padding.copyWith(
                    bottom: isKeyboardOpen
                        ? MediaQuery.of(context).viewInsets.bottom
                        : bottomInset +
                            metrics.navBarHeight +
                            (isPlayerVisible ? metrics.miniPlayerHeight : 0.0),
                  ),
                ),
                child: widget.child,
              ),
            ),

            // Offline Indicator
            if (isOffline && !widget.hideOfflineIndicator)
              Positioned(
                top: topInset + 8,
                right: 12,
                child: IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHigh.withOpacity(0.85),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                          color: scheme.outlineVariant, width: 0.6),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.wifi_off_rounded,
                            size: 12, color: scheme.onSurfaceVariant),
                        const SizedBox(width: 6),
                        Text(
                          'Offline',
                          style: TextStyle(
                            color: scheme.onSurfaceVariant,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.2,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

            // Bottom Navigation Bar Layer
            if (!isKeyboardOpen)
              AnimatedBuilder(
                animation: _playerController,
                builder: (context, child) {
                  final t = _playerController.value;

                  // Move nav bar fully out of screen boundary on player expand
                  final offset = _lerp(0.0, metrics.navBarHeight + bottomInset, t);
                  return Positioned(
                    left: 0,
                    right: 0,
                    bottom: -offset,
                    child: customNavBar,
                  );
                },
              ),

            // Mini Player / Full Screen Sliding Player Sheet overlay
            if (isPlayerVisible && !isKeyboardOpen)
              AnimatedBuilder(
                animation: _playerController,
                builder: (context, child) {
                  final t = _playerController.value;
                  final screenHeight = MediaQuery.of(context).size.height;
                  
                  // Position mini player directly above active navBar (metrics.navBarHeight + bottomInset)
                  final currentNavBarHeight = _lerp(metrics.navBarHeight + bottomInset, 0.0, t);
                  
                  final playerHeight = _lerp(metrics.miniPlayerHeight, screenHeight, t);

                  return Positioned(
                    left: 0,
                    right: 0,
                    bottom: currentNavBarHeight,
                    height: playerHeight,
                    child: SlidingPlayer(
                      controller: _playerController,
                      onPlayingFromTap: widget.onPlayingFromTap,
                    ),
                  );
                },
              ),
          ],
        ),
    );
  }
}

class _DraggableNavBar extends StatefulWidget {
  final int currentIndex;
  final ValueChanged<int> onTabChanged;
  final BottomChromeMetrics metrics;
  final double bottomInset;

  const _DraggableNavBar({
    required this.currentIndex,
    required this.onTabChanged,
    required this.metrics,
    required this.bottomInset,
  });

  @override
  State<_DraggableNavBar> createState() => _DraggableNavBarState();
}

class _DraggableNavBarState extends State<_DraggableNavBar> {
  late final ValueNotifier<bool> _isDraggingNotifier;
  late final ValueNotifier<double> _dragFractionNotifier;
  late final ValueNotifier<int> _activeTabNotifier;
  Offset? _dragStartOffset;
  bool _hasStartedHorizontalDrag = false;

  @override
  void initState() {
    super.initState();
    _isDraggingNotifier = ValueNotifier<bool>(false);
    _dragFractionNotifier = ValueNotifier<double>(widget.currentIndex / 3.0);
    _activeTabNotifier = ValueNotifier<int>(widget.currentIndex);
  }

  @override
  void didUpdateWidget(_DraggableNavBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentIndex != widget.currentIndex && !_isDraggingNotifier.value) {
      _dragFractionNotifier.value = widget.currentIndex / 3.0;
      _activeTabNotifier.value = widget.currentIndex;
    }
  }

  @override
  void dispose() {
    _isDraggingNotifier.dispose();
    _dragFractionNotifier.dispose();
    _activeTabNotifier.dispose();
    super.dispose();
  }

  int _getTabFromFraction(double fraction) {
    if (fraction <= 0.166) return 0;
    if (fraction <= 0.500) return 1;
    if (fraction <= 0.833) return 2;
    return 3;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final destinations = [
      (icon: Symbols.home_rounded, selectedIcon: Symbols.home_rounded, label: 'Home', usesFill: true),
      (icon: Icons.search_rounded, selectedIcon: Icons.search_rounded, label: 'Search', usesFill: false),
      (icon: Icons.library_music_outlined, selectedIcon: Icons.library_music_rounded, label: 'Library', usesFill: false),
      (icon: Icons.settings_outlined, selectedIcon: Icons.settings_rounded, label: 'Settings', usesFill: false),
    ];

    final settings = Provider.of<SettingsModel>(context);
    final hidePillWhenActive = settings.hideNavBarPillWhenActive;
    final swipeEnabled = settings.navBarSwipeEnabled;

    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        border: Border(
          top: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.35),
            width: 1.0,
          ),
        ),
      ),
      padding: EdgeInsets.only(bottom: widget.bottomInset),
      child: SizedBox(
        height: widget.metrics.navBarHeight,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final barWidth = constraints.maxWidth;

            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragStart: swipeEnabled
                  ? (details) {
                      _dragStartOffset = details.localPosition;
                      _hasStartedHorizontalDrag = false;
                    }
                  : null,
              onHorizontalDragUpdate: swipeEnabled
                  ? (details) {
                      if (_dragStartOffset != null && !_hasStartedHorizontalDrag) {
                        final dx = (details.localPosition.dx - _dragStartOffset!.dx).abs();
                        final dy = (details.localPosition.dy - _dragStartOffset!.dy).abs();

                        // Ignore horizontal nav bar drag if movement is predominantly vertical (e.g. swiping UP to open player)
                        if (dy > dx * 0.8 && dy > 4.0) {
                          return;
                        }

                        if (dx > 8.0) {
                          _hasStartedHorizontalDrag = true;
                          _isDraggingNotifier.value = true;
                        }
                      }

                      if (_hasStartedHorizontalDrag) {
                        final fraction = (details.localPosition.dx / barWidth).clamp(0.0, 1.0);
                        final newTab = _getTabFromFraction(fraction);
                        if (newTab != _activeTabNotifier.value) {
                          HapticFeedback.selectionClick();
                          _activeTabNotifier.value = newTab;
                        }
                        _dragFractionNotifier.value = fraction;
                      }
                    }
                  : null,
              onHorizontalDragEnd: swipeEnabled
                  ? (details) {
                      if (_hasStartedHorizontalDrag) {
                        _isDraggingNotifier.value = false;
                        _hasStartedHorizontalDrag = false;
                        final velocity = details.primaryVelocity ?? 0.0;
                        int targetTab = _activeTabNotifier.value;

                        if (targetTab == widget.currentIndex) {
                          if (velocity > 400 && targetTab < 3) {
                            targetTab++;
                          } else if (velocity < -400 && targetTab > 0) {
                            targetTab--;
                          }
                        }

                        _dragFractionNotifier.value = targetTab / 3.0;
                        _activeTabNotifier.value = targetTab;

                        HapticFeedback.mediumImpact();
                        widget.onTabChanged(targetTab);
                      } else {
                        _isDraggingNotifier.value = false;
                        _dragFractionNotifier.value = widget.currentIndex / 3.0;
                        _activeTabNotifier.value = widget.currentIndex;
                      }
                    }
                  : null,
              onHorizontalDragCancel: swipeEnabled
                  ? () {
                      _isDraggingNotifier.value = false;
                      _hasStartedHorizontalDrag = false;
                      _dragFractionNotifier.value = widget.currentIndex / 3.0;
                      _activeTabNotifier.value = widget.currentIndex;
                    }
                  : null,
              child: Stack(
                children: [
                  // ── M3E Bouncy Morphing Pill Capsule Layer ─────────────────
                  Positioned.fill(
                    child: ValueListenableBuilder<bool>(
                      valueListenable: _isDraggingNotifier,
                      builder: (context, isDragging, _) {
                        return ValueListenableBuilder<double>(
                          valueListenable: _dragFractionNotifier,
                          builder: (context, fraction, _) {
                            final pillOpacity = (!hidePillWhenActive || isDragging) ? 1.0 : 0.0;

                            return RepaintBoundary(
                              child: AnimatedOpacity(
                                duration: const Duration(milliseconds: 200),
                                opacity: pillOpacity,
                                child: AnimatedAlign(
                                  duration: isDragging
                                      ? Duration.zero
                                      : const Duration(milliseconds: 260),
                                  curve: isDragging ? Curves.linear : Curves.easeOutCubic,
                                  alignment: Alignment(
                                    -1.0 + fraction * 2.0,
                                    0.0,
                                  ),
                                  child: FractionallySizedBox(
                                    widthFactor: 1.0 / destinations.length,
                                    child: Center(
                                      child: AnimatedContainer(
                                        duration: const Duration(milliseconds: 180),
                                        curve: Curves.easeOutCubic,
                                        width: isDragging ? 86 : 78,
                                        height: isDragging ? 52 : 48,
                                        decoration: BoxDecoration(
                                          color: scheme.primaryContainer,
                                          borderRadius: BorderRadius.circular(isDragging ? 26 : 24),
                                          boxShadow: isDragging
                                              ? [
                                                  BoxShadow(
                                                    color: scheme.primaryContainer.withValues(alpha: 0.4),
                                                    blurRadius: 12,
                                                    spreadRadius: 1,
                                                  ),
                                                ]
                                              : null,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        );
                      },
                    ),
                  ),

                  // ── Destination Icons & Labels Layer ────────────────────────
                  Positioned.fill(
                    child: ValueListenableBuilder<bool>(
                      valueListenable: _isDraggingNotifier,
                      builder: (context, isDragging, _) {
                        return ValueListenableBuilder<int>(
                          valueListenable: _activeTabNotifier,
                          builder: (context, activeTab, _) {
                            return Row(
                              children: List.generate(destinations.length, (index) {
                                final isSelected = activeTab == index;
                                final item = destinations[index];
                                final color = isSelected
                                    ? (hidePillWhenActive && !isDragging
                                        ? scheme.primary
                                        : scheme.onPrimaryContainer)
                                    : scheme.onSurfaceVariant.withValues(alpha: 0.65);

                                return Expanded(
                                  child: InkWell(
                                    onTap: () {
                                      HapticFeedback.lightImpact();
                                      _dragFractionNotifier.value = index / 3.0;
                                      _activeTabNotifier.value = index;
                                      widget.onTabChanged(index);
                                    },
                                    splashColor: Colors.transparent,
                                    highlightColor: Colors.transparent,
                                    child: Column(
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      children: [
                                        AnimatedScale(
                                          scale: isSelected ? 1.04 : 1.0,
                                          duration: const Duration(milliseconds: 200),
                                          curve: Curves.easeOutCubic,
                                          child: Icon(
                                            isSelected ? item.selectedIcon : item.icon,
                                            color: color,
                                            size: widget.metrics.navIconSize,
                                            fill: (isSelected && item.usesFill) ? 1.0 : 0.0,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        AnimatedDefaultTextStyle(
                                          duration: const Duration(milliseconds: 200),
                                          curve: Curves.easeOutCubic,
                                          style: TextStyle(
                                            color: color,
                                            fontSize: widget.metrics.navLabelFontSize,
                                            fontWeight:
                                                isSelected ? FontWeight.w700 : FontWeight.w500,
                                          ),
                                          child: Text(item.label),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              }),
                            );
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
