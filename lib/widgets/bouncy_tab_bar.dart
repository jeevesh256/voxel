import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class BouncyMorphingTabBar extends StatefulWidget {
  final List<String> tabs;
  final int selectedIndex;
  final ValueChanged<int> onTabChanged;
  final TabController? controller;
  final double height;
  final EdgeInsetsGeometry padding;

  const BouncyMorphingTabBar({
    super.key,
    required this.tabs,
    required this.selectedIndex,
    required this.onTabChanged,
    this.controller,
    this.height = 48,
    this.padding = EdgeInsets.zero,
  });

  @override
  State<BouncyMorphingTabBar> createState() => _BouncyMorphingTabBarState();
}

class _BouncyMorphingTabBarState extends State<BouncyMorphingTabBar> {
  late final ValueNotifier<bool> _isDraggingNotifier;
  late final ValueNotifier<double> _dragFractionNotifier;
  late final ValueNotifier<int> _activeTabNotifier;

  @override
  void initState() {
    super.initState();
    _isDraggingNotifier = ValueNotifier<bool>(false);
    final initialFraction = widget.tabs.length > 1
        ? widget.selectedIndex / (widget.tabs.length - 1)
        : 0.0;
    _dragFractionNotifier = ValueNotifier<double>(initialFraction);
    _activeTabNotifier = ValueNotifier<int>(widget.selectedIndex);

    widget.controller?.addListener(_handleControllerChange);
  }

  void _handleControllerChange() {
    if (widget.controller == null || _isDraggingNotifier.value) return;
    final index = widget.controller!.index;
    if (index != _activeTabNotifier.value) {
      _activeTabNotifier.value = index;
      _dragFractionNotifier.value =
          widget.tabs.length > 1 ? index / (widget.tabs.length - 1) : 0.0;
    }
  }

  @override
  void didUpdateWidget(BouncyMorphingTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex &&
        !_isDraggingNotifier.value) {
      _activeTabNotifier.value = widget.selectedIndex;
      _dragFractionNotifier.value = widget.tabs.length > 1
          ? widget.selectedIndex / (widget.tabs.length - 1)
          : 0.0;
    }
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.removeListener(_handleControllerChange);
      widget.controller?.addListener(_handleControllerChange);
    }
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_handleControllerChange);
    _isDraggingNotifier.dispose();
    _dragFractionNotifier.dispose();
    _activeTabNotifier.dispose();
    super.dispose();
  }

  int _getTabFromFraction(double fraction) {
    final count = widget.tabs.length;
    if (count <= 1) return 0;
    final step = 1.0 / count;
    for (int i = 0; i < count; i++) {
      if (fraction <= (i + 1) * step) return i;
    }
    return count - 1;
  }

  void _selectTab(int targetTab) {
    final count = widget.tabs.length;
    _dragFractionNotifier.value =
        count > 1 ? targetTab / (count - 1) : 0.0;
    _activeTabNotifier.value = targetTab;
    widget.controller?.animateTo(targetTab);
    widget.onTabChanged(targetTab);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final count = widget.tabs.length;

    return Padding(
      padding: widget.padding,
      child: Container(
        height: widget.height,
        color: Colors.transparent,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final barWidth = constraints.maxWidth;

            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragStart: (details) {
                _isDraggingNotifier.value = true;
                final fraction =
                    (details.localPosition.dx / barWidth).clamp(0.0, 1.0);
                _dragFractionNotifier.value = fraction;
                final targetIndex = (fraction * (count - 1)).round();
                if (targetIndex != _activeTabNotifier.value) {
                  HapticFeedback.selectionClick();
                  _activeTabNotifier.value = targetIndex;
                }
              },
              onHorizontalDragUpdate: (details) {
                final fraction =
                    (details.localPosition.dx / barWidth).clamp(0.0, 1.0);
                _dragFractionNotifier.value = fraction;
                final targetIndex = (fraction * (count - 1)).round();
                if (targetIndex != _activeTabNotifier.value) {
                  HapticFeedback.selectionClick();
                  _activeTabNotifier.value = targetIndex;
                }
              },
              onHorizontalDragEnd: (details) {
                _isDraggingNotifier.value = false;
                final fraction = _dragFractionNotifier.value;
                final targetIndex = (fraction * (count - 1)).round();
                _selectTab(targetIndex);
              },
              onHorizontalDragCancel: () {
                _isDraggingNotifier.value = false;
                _selectTab(widget.selectedIndex);
              },
              child: Stack(
                children: [
                  // ── Morphing Pill Capsule Background Layer ─────────────────────
                  Positioned.fill(
                    child: ValueListenableBuilder<bool>(
                      valueListenable: _isDraggingNotifier,
                      builder: (context, isDragging, _) {
                        return ValueListenableBuilder<double>(
                          valueListenable: _dragFractionNotifier,
                          builder: (context, fraction, _) {
                            return RepaintBoundary(
                              child: AnimatedAlign(
                                duration: isDragging
                                    ? Duration.zero
                                    : const Duration(milliseconds: 260),
                                curve: isDragging
                                    ? Curves.linear
                                    : Curves.easeOutCubic,
                                alignment: Alignment(
                                  -1.0 + fraction * 2.0,
                                  0.0,
                                ),
                                child: FractionallySizedBox(
                                  widthFactor: 1.0 / count,
                                  heightFactor: 1.0,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 4, vertical: 3),
                                    child: AnimatedContainer(
                                      duration: const Duration(milliseconds: 180),
                                      curve: Curves.easeOutCubic,
                                      decoration: BoxDecoration(
                                        color: scheme.primaryContainer,
                                        borderRadius: BorderRadius.circular(21),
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

                  // ── Tab Titles Layer ─────────────────────────────────────────
                  Positioned.fill(
                    child: ValueListenableBuilder<int>(
                      valueListenable: _activeTabNotifier,
                      builder: (context, activeTab, _) {
                        return Row(
                          children: List.generate(count, (index) {
                            final isSelected = activeTab == index;

                            return Expanded(
                              child: InkWell(
                                onTap: () {
                                  HapticFeedback.lightImpact();
                                  _selectTab(index);
                                },
                                splashColor: Colors.transparent,
                                highlightColor: Colors.transparent,
                                child: Center(
                                  child: AnimatedDefaultTextStyle(
                                    duration: const Duration(milliseconds: 200),
                                    curve: Curves.easeOutCubic,
                                    style: TextStyle(
                                      color: isSelected
                                          ? scheme.onPrimaryContainer
                                          : scheme.onSurfaceVariant
                                              .withValues(alpha: 0.7),
                                      fontWeight: isSelected
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                      fontSize: 14,
                                    ),
                                    child: Text(
                                      widget.tabs[index],
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }),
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
