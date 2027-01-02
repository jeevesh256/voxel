import 'dart:ui' show lerpDouble;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../models/settings_model.dart';

class SquishyButtonParams {
  final Widget? icon;
  final Widget? label;
  final Color backgroundColor;
  final Color foregroundColor;
  final VoidCallback? onTap;

  const SquishyButtonParams({
    this.icon,
    this.label,
    required this.backgroundColor,
    required this.foregroundColor,
    this.onTap,
  });
}

/// A layout widget containing multiple connected squishy buttons that interact
/// physically: pressing any button expands it while squishing its neighbors
/// and morphing adjacent corner radii in sync.
class ExpressiveButtonGroup extends StatefulWidget {
  final List<SquishyButtonParams> items;
  final double height;
  final int? selectedIndex;
  final List<double>? flexWeights;

  const ExpressiveButtonGroup({
    super.key,
    required this.items,
    this.height = 46.0,
    this.selectedIndex,
    this.flexWeights,
  });

  @override
  State<ExpressiveButtonGroup> createState() => _ExpressiveButtonGroupState();
}

class _ExpressiveButtonGroupState extends State<ExpressiveButtonGroup>
    with TickerProviderStateMixin {
  late List<AnimationController> _ctrls;
  late List<bool> _downs;
  late List<Offset> _downPositions;

  @override
  void initState() {
    super.initState();
    _initControllers(widget.items.length);
  }

  void _initControllers(int count) {
    _ctrls = List.generate(
      count,
      (_) => AnimationController(
        vsync: this,
        lowerBound: -0.20,
        upperBound: 1.20,
      ),
    );
    _downs = List.filled(count, false);
    _downPositions = List.filled(count, Offset.zero);
  }

  @override
  void didUpdateWidget(covariant ExpressiveButtonGroup oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.items.length != widget.items.length) {
      for (final c in _ctrls) {
        c.dispose();
      }
      _initControllers(widget.items.length);
    }
  }

  @override
  void dispose() {
    for (final c in _ctrls) {
      c.dispose();
    }
    super.dispose();
  }

  void _triggerHaptic(BuildContext context) {
    try {
      final settings = context.read<SettingsModel>();
      if (settings.hapticsEnabled && settings.hapticsOnButtonTaps) {
        HapticFeedback.lightImpact();
      }
    } catch (_) {
      HapticFeedback.lightImpact();
    }
  }

  void _springBack(AnimationController ctrl) {
    const desc = SpringDescription(mass: 0.8, stiffness: 450.0, damping: 20.0);
    ctrl.animateWith(SpringSimulation(desc, ctrl.value, 0.0, 0.0));
  }

  bool _isRouteDismissing(BuildContext context) {
    final route = ModalRoute.of(context);
    if (route == null) return false;
    return !route.isCurrent ||
        route.animation?.status == AnimationStatus.reverse;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    return AnimatedBuilder(
      animation: Listenable.merge(_ctrls),
      builder: (context, _) {
        final count = widget.items.length;
        final t = List<double>.generate(
          count,
          (i) => _ctrls[i].value.clamp(0.0, 1.0),
        );
        final pillR = widget.height / 2;
        const double innerBaseR = 5.0;

        return Row(
          children: List.generate(count, (i) {
            final item = widget.items[i];
            final isFirst = i == 0;
            final isLast = i == count - 1;
            final isSelected = widget.selectedIndex == i;

            final leftNeighborT = i > 0 ? t[i - 1] : 0.0;
            final rightNeighborT = i < count - 1 ? t[i + 1] : 0.0;
            final selfT = t[i];

            final baseFlex = (widget.flexWeights != null &&
                    i < widget.flexWeights!.length)
                ? widget.flexWeights![i]
                : 1.0;
            final flex = (baseFlex +
                    (selfT * 0.45) -
                    (leftNeighborT * 0.18) -
                    (rightNeighborT * 0.18))
                .clamp(0.6, 2.5);

            final leftSeamT = selfT > leftNeighborT ? selfT : leftNeighborT;
            final rightSeamT = selfT > rightNeighborT ? selfT : rightNeighborT;

            final double baseLeftR =
                isFirst ? pillR : (isSelected ? pillR * 0.72 : innerBaseR);
            final double baseRightR =
                isLast ? pillR : (isSelected ? pillR * 0.72 : innerBaseR);

            final leftR = isFirst
                ? lerpDouble(pillR, 12.0, selfT)!
                : lerpDouble(baseLeftR, 2.0, leftSeamT)!;
            final rightR = isLast
                ? lerpDouble(pillR, 12.0, selfT)!
                : lerpDouble(baseRightR, 2.0, rightSeamT)!;

            final br = BorderRadius.horizontal(
              left: Radius.circular(leftR),
              right: Radius.circular(rightR),
            );

            return Expanded(
              flex: (flex * 1000).round(),
              child: Padding(
                padding: EdgeInsets.only(
                  left: isFirst ? 0 : 1.0,
                  right: isLast ? 0 : 1.0,
                ),
                child: Listener(
                  onPointerDown: (e) {
                    if (_isRouteDismissing(context)) return;
                    _downs[i] = true;
                    _downPositions[i] = e.position;
                    _ctrls[i].animateTo(
                      1.0,
                      duration: const Duration(milliseconds: 90),
                      curve: Curves.easeOutCubic,
                    );
                  },
                  onPointerMove: (e) {
                    if (_downs[i] &&
                        (e.position - _downPositions[i]).distance > 12.0) {
                      _downs[i] = false;
                      _springBack(_ctrls[i]);
                    }
                  },
                  onPointerUp: (_) {
                    if (_downs[i]) {
                      _downs[i] = false;
                      _springBack(_ctrls[i]);
                      _triggerHaptic(context);
                      item.onTap?.call();
                    }
                  },
                  onPointerCancel: (_) {
                    if (_downs[i]) {
                      _downs[i] = false;
                      _springBack(_ctrls[i]);
                    }
                  },
                  child: Container(
                    height: widget.height,
                    decoration: BoxDecoration(
                      color: item.backgroundColor,
                      borderRadius: br,
                    ),
                    clipBehavior: Clip.antiAlias,
                    alignment: Alignment.center,
                    child: IconTheme(
                      data: IconThemeData(
                        color: item.foregroundColor,
                        size: 20,
                      ),
                      child: DefaultTextStyle.merge(
                        style: TextStyle(
                          color: item.foregroundColor,
                          fontWeight: FontWeight.w700,
                          fontSize: 13.5,
                        ),
                        child: item.icon != null && item.label != null
                            ? Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  item.icon!,
                                  const SizedBox(width: 6),
                                  item.label!,
                                ],
                              )
                            : (item.icon ??
                                item.label ??
                                const SizedBox.shrink()),
                      ),
                    ),
                  ),
                ),
              ),
            );
          }),
        );
      },
    );
  }
}

/// A layout widget containing two squishy action buttons that interact physically.
/// When one button is pressed, it expands dynamically in width, and the neighbor
/// button's adjacent corners morph in sync to create a unified fluid surface.
class ExpressiveButtonRow extends StatefulWidget {
  final SquishyButtonParams left;
  final SquishyButtonParams right;
  final double leftFlex;
  final double rightFlex;
  final double height;

  const ExpressiveButtonRow({
    super.key,
    required this.left,
    required this.right,
    this.leftFlex = 1.0,
    this.rightFlex = 1.0,
    this.height = 54.0,
  });

  @override
  State<ExpressiveButtonRow> createState() => _ExpressiveButtonRowState();
}

class _ExpressiveButtonRowState extends State<ExpressiveButtonRow>
    with TickerProviderStateMixin {
  late final AnimationController _leftCtrl = AnimationController(
    vsync: this,
    lowerBound: -0.20,
    upperBound: 1.20,
  );

  late final AnimationController _rightCtrl = AnimationController(
    vsync: this,
    lowerBound: -0.20,
    upperBound: 1.20,
  );

  bool _leftDown = false;
  bool _rightDown = false;
  Offset _leftDownPos = Offset.zero;
  Offset _rightDownPos = Offset.zero;

  @override
  void dispose() {
    _leftCtrl.dispose();
    _rightCtrl.dispose();
    super.dispose();
  }

  void _triggerHaptic(BuildContext context) {
    try {
      final settings = context.read<SettingsModel>();
      if (settings.hapticsEnabled && settings.hapticsOnButtonTaps) {
        HapticFeedback.lightImpact();
      }
    } catch (_) {
      HapticFeedback.lightImpact();
    }
  }

  void _springBack(AnimationController ctrl) {
    const desc = SpringDescription(mass: 0.8, stiffness: 450.0, damping: 20.0);
    ctrl.animateWith(SpringSimulation(desc, ctrl.value, 0.0, 0.0));
  }

  bool _isRouteDismissing(BuildContext context) {
    final route = ModalRoute.of(context);
    if (route == null) return false;
    return !route.isCurrent || route.animation?.status == AnimationStatus.reverse;
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([_leftCtrl, _rightCtrl]),
      builder: (context, _) {
        final double tLeft = _leftCtrl.value.clamp(0.0, 1.0);
        final double tRight = _rightCtrl.value.clamp(0.0, 1.0);

        // Reduced flex shift: pressed button expands less significantly
        final double currentLeftFlex = widget.leftFlex + (tLeft * 0.4) - (tRight * 0.25);
        final double currentRightFlex = widget.rightFlex + (tRight * 0.4) - (tLeft * 0.25);

        // Morph corner radius properties
        final double pillR = widget.height / 2;
        const double pressedR = 12.0;
        const double pillInnerR = 5.0;
        const double pressedInnerR = 0.0;

        final double leftOuterR = lerpDouble(pillR, pressedR, tLeft)!;
        final double rightOuterR = lerpDouble(pillR, pressedR, tRight)!;

        final double maxT = tLeft > tRight ? tLeft : tRight;
        final double innerR = lerpDouble(pillInnerR, pressedInnerR, maxT)!;

        final leftBr = BorderRadius.only(
          topLeft: Radius.circular(leftOuterR),
          bottomLeft: Radius.circular(leftOuterR),
          topRight: Radius.circular(innerR),
          bottomRight: Radius.circular(innerR),
        );

        final rightBr = BorderRadius.only(
          topLeft: Radius.circular(innerR),
          bottomLeft: Radius.circular(innerR),
          topRight: Radius.circular(rightOuterR),
          bottomRight: Radius.circular(rightOuterR),
        );

        return Row(
          children: [
            // Left Button
            Expanded(
              flex: (currentLeftFlex * 1000).toInt().clamp(100, 10000),
              child: Listener(
                onPointerDown: (event) {
                  if (!mounted) return;
                  _triggerHaptic(context);
                  setState(() => _leftDown = true);
                  _leftDownPos = event.position;
                  _leftCtrl.animateTo(1.0, duration: const Duration(milliseconds: 90), curve: Curves.easeOutCubic);
                },
                onPointerUp: (event) {
                  if (!mounted) return;
                  if (_leftDown) {
                    setState(() => _leftDown = false);
                    _springBack(_leftCtrl);
                    if (_isRouteDismissing(context)) return;
                    final diff = (event.position - _leftDownPos).distance;
                    if (diff < 15.0) {
                      widget.left.onTap?.call();
                    }
                  }
                },
                onPointerCancel: (_) {
                  if (!mounted) return;
                  setState(() => _leftDown = false);
                  _springBack(_leftCtrl);
                },
                child: Transform.scale(
                  scale: lerpDouble(1.0, 0.96, tLeft)!,
                  child: Container(
                    height: widget.height,
                    decoration: BoxDecoration(
                      color: widget.left.backgroundColor,
                      borderRadius: leftBr,
                    ),
                    child: ClipRRect(
                      borderRadius: leftBr,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Center(child: _buildButtonContent(widget.left)),
                          _buildPressOverlay(_leftDown),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 3), // The subtle seam between merged buttons
            // Right Button
            Expanded(
              flex: (currentRightFlex * 1000).toInt().clamp(100, 10000),
              child: Listener(
                onPointerDown: (event) {
                  if (!mounted) return;
                  _triggerHaptic(context);
                  setState(() => _rightDown = true);
                  _rightDownPos = event.position;
                  _rightCtrl.animateTo(1.0, duration: const Duration(milliseconds: 90), curve: Curves.easeOutCubic);
                },
                onPointerUp: (event) {
                  if (!mounted) return;
                  if (_rightDown) {
                    setState(() => _rightDown = false);
                    _springBack(_rightCtrl);
                    if (_isRouteDismissing(context)) return;
                    final diff = (event.position - _rightDownPos).distance;
                    if (diff < 15.0) {
                      widget.right.onTap?.call();
                    }
                  }
                },
                onPointerCancel: (_) {
                  if (!mounted) return;
                  setState(() => _rightDown = false);
                  _springBack(_rightCtrl);
                },
                child: Transform.scale(
                  scale: lerpDouble(1.0, 0.96, tRight)!,
                  child: Container(
                    height: widget.height,
                    decoration: BoxDecoration(
                      color: widget.right.backgroundColor,
                      borderRadius: rightBr,
                    ),
                    child: ClipRRect(
                      borderRadius: rightBr,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Center(child: _buildButtonContent(widget.right)),
                          _buildPressOverlay(_rightDown),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildButtonContent(SquishyButtonParams params) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (params.icon != null)
          IconTheme(
            data: IconThemeData(color: params.foregroundColor, size: 22),
            child: params.icon!,
          ),
        if (params.icon != null && params.label != null)
          const SizedBox(width: 8),
        if (params.label != null)
          Flexible(
            child: DefaultTextStyle(
              style: TextStyle(
                color: params.foregroundColor,
                fontSize: 14.5,
                fontWeight: FontWeight.w600,
                height: 1.1,
              ),
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
              child: params.label!,
            ),
          ),
      ],
    );
  }

  Widget _buildPressOverlay(bool isDown) {
    return Positioned.fill(
      child: AnimatedOpacity(
        opacity: isDown ? 1.0 : 0.0,
        duration: isDown ? const Duration(milliseconds: 0) : const Duration(milliseconds: 100),
        child: Container(
          color: Colors.black.withValues(alpha: 0.18),
        ),
      ),
    );
  }
}

/// A pill-shaped action button with spring-animated corner morphing,
/// press scale-down, and haptic feedback.
class SquishyActionButton extends StatefulWidget {
  const SquishyActionButton({
    super.key,
    this.icon,
    this.label,
    required this.backgroundColor,
    required this.foregroundColor,
    this.onTap,
    this.isFirst = true,
    this.isLast = true,
    this.height = 54.0,
    this.neighborNotifier,
  }) : assert(icon != null || label != null,
            'Provide at least an icon or a label.');

  final Widget? icon;
  final Widget? label;
  final Color backgroundColor;
  final Color foregroundColor;
  final VoidCallback? onTap;
  final bool isFirst;
  final bool isLast;
  final double height;
  final ValueNotifier<double>? neighborNotifier;

  @override
  State<SquishyActionButton> createState() => _SquishyActionButtonState();
}

class _SquishyActionButtonState extends State<SquishyActionButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    lowerBound: -0.20,
    upperBound: 1.20,
  );

  bool _isDown = false;
  Offset _downPos = Offset.zero;

  double get _pillR => widget.height / 2;
  static const double _pressedR = 14.0;

  double get _t => _ctrl.value.clamp(0.0, 1.0);
  double get _scale => lerpDouble(1.0, 0.96, _t)!;

  BorderRadius get _br {
    final o = lerpDouble(_pillR, _pressedR, _t)!;
    return BorderRadius.circular(o);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _tapDown(PointerDownEvent event) {
    try {
      final settings = context.read<SettingsModel>();
      if (settings.hapticsEnabled && settings.hapticsOnButtonTaps) {
        HapticFeedback.lightImpact();
      }
    } catch (_) {
      HapticFeedback.lightImpact();
    }
    setState(() {
      _isDown = true;
      _downPos = event.position;
    });
    _ctrl.animateTo(
      1.0,
      duration: const Duration(milliseconds: 90),
      curve: Curves.easeOutCubic,
    );
  }

  void _tapUp(PointerUpEvent event) {
    if (_isDown) {
      setState(() => _isDown = false);
      _springBack();
      if (_isRouteDismissing(context)) return;
      final diff = (event.position - _downPos).distance;
      if (diff < 15.0) {
        widget.onTap?.call();
      }
    }
  }

  void _tapCancel(PointerCancelEvent _) {
    setState(() => _isDown = false);
    _springBack();
  }

  bool _isRouteDismissing(BuildContext context) {
    final route = ModalRoute.of(context);
    if (route == null) return false;
    return !route.isCurrent || route.animation?.status == AnimationStatus.reverse;
  }

  void _springBack() {
    const desc = SpringDescription(mass: 0.8, stiffness: 450.0, damping: 20.0);
    _ctrl.animateWith(SpringSimulation(desc, _ctrl.value, 0.0, 0.0));
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: _tapDown,
      onPointerUp: _tapUp,
      onPointerCancel: _tapCancel,
      child: AnimatedBuilder(
        animation: _ctrl,
        builder: (_, __) {
          final br = _br;
          return Transform.scale(
            scale: _scale,
            child: Container(
              height: widget.height,
              decoration: BoxDecoration(
                color: widget.backgroundColor,
                borderRadius: br,
              ),
              child: ClipRRect(
                borderRadius: br,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Center(
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (widget.icon != null)
                            IconTheme(
                              data: IconThemeData(
                                color: widget.foregroundColor,
                                size: 20,
                              ),
                              child: widget.icon!,
                            ),
                          if (widget.icon != null && widget.label != null)
                            const SizedBox(width: 6),
                          if (widget.label != null)
                            Flexible(
                              child: DefaultTextStyle(
                                style: TextStyle(
                                  color: widget.foregroundColor,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                  height: 1.1,
                                ),
                                overflow: TextOverflow.ellipsis,
                                maxLines: 1,
                                child: widget.label!,
                              ),
                            ),
                        ],
                      ),
                    ),
                    Positioned.fill(
                      child: AnimatedOpacity(
                        opacity: _isDown ? 1.0 : 0.0,
                        duration: _isDown
                            ? const Duration(milliseconds: 0)
                            : const Duration(milliseconds: 100),
                        child: Container(
                          color: Colors.black.withValues(alpha: 0.18),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

