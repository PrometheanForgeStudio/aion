import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Keeps a gamepad from getting stranded. Whenever focus falls back to the
/// screen itself (the focused item was removed, a text field closed, the list
/// arrived after the screen did), it moves to the first control inside [child].
/// With nothing to focus it holds focus, so the screen's buttons keep working.
///
/// Place it below the screen's `CallbackShortcuts`.
class FocusKeeper extends StatefulWidget {
  final Widget child;
  const FocusKeeper({super.key, required this.child});

  /// For content that loads by itself, without rebuilding the [FocusKeeper].
  static void recheck(BuildContext context) =>
      context.findAncestorStateOfType<FocusKeeperState>()?.checkAfterFrame();

  @override
  State<FocusKeeper> createState() => FocusKeeperState();
}

class FocusKeeperState extends State<FocusKeeper> {
  final _node = FocusNode(debugLabel: 'FocusKeeper', skipTraversal: true);

  static final _arrows = {
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
  };

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_check);
    checkAfterFrame();
  }

  @override
  void didUpdateWidget(FocusKeeper oldWidget) {
    super.didUpdateWidget(oldWidget);
    checkAfterFrame();
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_check);
    _node.dispose();
    super.dispose();
  }

  /// The microtask lets a child's `autofocus` apply first.
  void checkAfterFrame() => WidgetsBinding.instance.addPostFrameCallback(
    (_) => scheduleMicrotask(_check),
  );

  /// The control to move to: the top-left one on screen, so the highlight is
  /// visible. Lazy lists attach their children in scroll order, not in the
  /// order they are shown.
  FocusNode? _pick({bool fallbacks = false}) {
    final all = _node.traversalDescendants.where((n) {
      final context = n.context;
      return context != null &&
          context.findAncestorStateOfType<EditableTextState>() == null &&
          (fallbacks ||
              context.findAncestorWidgetOfExactType<FocusKeeperFallback>() ==
                  null);
    }).toList();
    all.sort((a, b) {
      final row = a.rect.top.compareTo(b.rect.top);
      return row != 0 ? row : a.rect.left.compareTo(b.rect.left);
    });
    return all.where(_onScreen).firstOrNull ?? all.firstOrNull;
  }

  static bool _onScreen(FocusNode node) {
    final viewport = Scrollable.maybeOf(node.context!)?.context
        .findRenderObject();
    if (viewport is! RenderBox) return true;
    final area = viewport.localToGlobal(Offset.zero) & viewport.size;
    return area.contains(node.rect.center);
  }

  void _focus(FocusNode target) {
    target.requestFocus();
    final context = target.context;
    if (target != _node && context != null && !_onScreen(target)) {
      Scrollable.ensureVisible(context);
    }
  }

  /// Focuses the first control. Does nothing when there is none.
  void focusFirst() {
    final target = _pick();
    if (target != null) _focus(target);
  }

  void _check() {
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    final primary = FocusManager.instance.primaryFocus;
    final stranded =
        primary == null ||
        primary == _node ||
        _node.ancestors.contains(primary);
    if (!stranded) return;
    // Never a fallback here: holding focus on the screen lets content that
    // arrives later still take it.
    final target = _pick() ?? _node;
    if (target != primary) _focus(target);
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _node,
    onKeyEvent: (_, event) {
      if (event is! KeyDownEvent ||
          !_node.hasPrimaryFocus ||
          !_arrows.contains(event.logicalKey)) {
        return KeyEventResult.ignored;
      }
      final target = _pick(fallbacks: true);
      if (target == null) return KeyEventResult.ignored;
      _focus(target);
      return KeyEventResult.handled;
    },
    child: widget.child,
  );
}

/// Marks a control, such as Back, that a [FocusKeeper] moves to only when the
/// D-pad asks and there is nothing else.
class FocusKeeperFallback extends StatelessWidget {
  final Widget child;
  const FocusKeeperFallback({super.key, required this.child});

  @override
  Widget build(BuildContext context) => child;
}
