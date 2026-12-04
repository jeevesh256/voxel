import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Material 3 Expressive (M3E) spring-based scroll physics.
///
/// Uses M3E spatial spring parameters (`stiffness: 380, dampingRatio: 0.9`)
/// for crisp, velocity-preserving overscroll snap-back without GPU-heavy
/// full-viewport stretch layers.
class M3EScrollPhysics extends BouncingScrollPhysics {
  const M3EScrollPhysics({super.parent});

  @override
  M3EScrollPhysics applyTo(ScrollPhysics? ancestor) {
    return M3EScrollPhysics(parent: buildParent(ancestor));
  }

  static final SpringDescription _m3eSpring = SpringDescription.withDampingRatio(
    mass: 1.0,
    stiffness: 380.0,
    ratio: 0.9,
  );

  @override
  SpringDescription get spring => _m3eSpring;
}

/// App-wide [ScrollBehavior] applying [M3EScrollPhysics] uniformly and
/// suppressing platform glow/stretch overscroll layers for maximum frame
/// stability even on low-end devices.
class M3EScrollBehavior extends MaterialScrollBehavior {
  const M3EScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.stylus,
        PointerDeviceKind.invertedStylus,
      };

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    return const M3EScrollPhysics(parent: AlwaysScrollableScrollPhysics());
  }

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    return child;
  }
}

/// Paints a seamless top backdrop behind a [CustomScrollView] hero header
/// only while overscrolling downward (`offset < 0`), preventing background gaps
/// behind transparent app bars with zero overdraw during normal scrolling.
class OverscrollTopBackdrop extends StatelessWidget {
  final ScrollController controller;
  final Color color;

  const OverscrollTopBackdrop({
    super.key,
    required this.controller,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final offset = controller.hasClients ? controller.offset : 0.0;
        if (offset >= 0) return const SizedBox.shrink();
        return Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: (-offset + 24.0).clamp(0.0, 500.0),
          child: IgnorePointer(
            child: ColoredBox(color: color),
          ),
        );
      },
    );
  }
}

/// Lightweight AppBar wrapper that fades only a [ColoredBox] behind [child]
/// based on [controller] offset, so the AppBar and its action buttons are
/// built once and never rebuilt during scrolling.
class ScrollFadeAppBar extends StatefulWidget implements PreferredSizeWidget {
  final ScrollController controller;
  final Color backgroundColor;
  final double fadeDistance;
  final Widget child;
  @override
  final Size preferredSize;

  const ScrollFadeAppBar({
    super.key,
    required this.controller,
    required this.backgroundColor,
    required this.preferredSize,
    required this.child,
    this.fadeDistance = 375.0,
  });

  @override
  State<ScrollFadeAppBar> createState() => _ScrollFadeAppBarState();
}

class _ScrollFadeAppBarState extends State<ScrollFadeAppBar> {
  final ValueNotifier<double> _opacity = ValueNotifier<double>(0.0);

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onScroll);
    _onScroll();
  }

  @override
  void didUpdateWidget(covariant ScrollFadeAppBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onScroll);
      widget.controller.addListener(_onScroll);
      _onScroll();
    }
  }

  void _onScroll() {
    final offset = widget.controller.hasClients ? widget.controller.offset : 0.0;
    final next = (offset / widget.fadeDistance).clamp(0.0, 1.0);
    if ((next - _opacity.value).abs() > 0.005 || next == 0.0 || next == 1.0) {
      if (_opacity.value != next) {
        _opacity.value = next;
      }
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onScroll);
    _opacity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          ValueListenableBuilder<double>(
            valueListenable: _opacity,
            builder: (context, opacity, _) {
              if (opacity <= 0.0) return const SizedBox.shrink();
              return ColoredBox(
                color: widget.backgroundColor.withValues(alpha: opacity),
              );
            },
          ),
          widget.child,
        ],
      ),
    );
  }
}
