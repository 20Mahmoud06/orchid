import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// Locates [id] in [items] by the product id returned from [idOf].
///
/// Matching is by id only — never by name or list position.
int indexOfItemId<T>(
  List<T> items,
  String Function(T item) idOf,
  String id,
) {
  return items.indexWhere((item) => idOf(item) == id);
}

/// Reads the optional product id passed as a [Navigator] argument.
///
/// Home product taps pass the raw database id as a [String]. Other callers
/// (View all, bottom nav, etc.) pass nothing, which keeps the listing pages
/// on their existing un-focused behaviour.
String? highlightIdFromArguments(Object? arguments) {
  if (arguments is String && arguments.isNotEmpty) return arguments;
  return null;
}

/// Briefly focuses an existing card when [active] is true: a small upward
/// lift plus a soft neutral shadow.
///
/// Nothing is painted over the card, so its image and colours stay untouched.
/// The lift is a paint-time transform and the shadow is drawn behind the card,
/// so the wrapped widget keeps its exact size, padding and layout position.
///
/// The default constructor is the pointer-hover treatment used by the web
/// listing layouts. [SelectedItemHighlight.mobile] is the touch variant used
/// by the mobile listing grids: there is no hover on touch devices, so the cue
/// leans on the shadow with a very small lift. The two presets share this
/// widget but never share their values, so changing one cannot restyle the
/// other.
class SelectedItemHighlight extends StatelessWidget {
  /// Matches the Home popular-card hover animation (150ms / [Curves.easeOut]).
  static const Duration animationDuration = Duration(milliseconds: 150);

  /// Matches the Home hover lift of 4 logical pixels.
  static const double liftOffset = 4;

  /// Mobile: a slower, softer settle than hover, since the cue is not tied to
  /// a pointer that already explains it.
  static const Duration mobileAnimationDuration = Duration(milliseconds: 250);

  /// Mobile: half the hover lift, so the 3-column grid stays visually steady.
  static const double mobileLiftOffset = 2;

  /// Mobile: a wider, slightly stronger neutral shadow so the cue reads as a
  /// soft glow behind the small card without tinting it.
  static const double mobileBlurRadius = 18;
  static const double mobileShadowOpacity = 0.12;
  static const Offset mobileShadowOffset = Offset(0, 6);

  final bool active;
  final Widget child;
  final double borderRadius;

  /// Whether this instance uses the touch-layout preset.
  final bool mobile;

  const SelectedItemHighlight({
    super.key,
    required this.active,
    required this.child,
    this.borderRadius = 12,
  }) : mobile = false;

  /// Touch-layout preset for the mobile listing grids.
  const SelectedItemHighlight.mobile({
    super.key,
    required this.active,
    required this.child,
    this.borderRadius = 12,
  }) : mobile = true;

  @override
  Widget build(BuildContext context) {
    final lift = mobile ? mobileLiftOffset : liftOffset;
    final blur = mobile ? mobileBlurRadius : 14.0;
    final alpha = mobile ? mobileShadowOpacity : 0.08;
    final shadowOffset = mobile ? mobileShadowOffset : const Offset(0, 4);
    return AnimatedContainer(
      duration: mobile ? mobileAnimationDuration : animationDuration,
      curve: Curves.easeOut,
      transform: Matrix4.translationValues(0, active ? -lift : 0, 0),
      transformAlignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: active ? alpha : 0.0),
            blurRadius: active ? blur : (mobile ? 0 : 8),
            offset: shadowOffset,
          ),
        ],
      ),
      child: child,
    );
  }
}

/// A GridView that:
///  - keeps the normal GridView behaviour when [highlightId] is null/empty,
///  - otherwise locates the item whose **id** matches [highlightId],
///    scrolls it into view from the grid delegate's own layout, and briefly
///    highlights it.
///
/// It waits until the target item is in [items] (catalog may load after the
/// page opens) and the grid has laid out before scrolling. A missing id leaves
/// the page in its normal listing state.
class ScrollToItemGrid<T> extends StatefulWidget {
  static const Duration highlightDuration = Duration(seconds: 1);
  static const Duration scrollDuration = Duration(milliseconds: 350);

  final List<T> items;
  final String Function(T item) idOf;
  final String? highlightId;
  final Widget Function(BuildContext context, T item, bool highlighted)
  itemBuilder;
  final SliverGridDelegate gridDelegate;
  final EdgeInsetsGeometry? padding;
  final ScrollPhysics? physics;
  final bool shrinkWrap;

  const ScrollToItemGrid({
    super.key,
    required this.items,
    required this.idOf,
    required this.highlightId,
    required this.itemBuilder,
    required this.gridDelegate,
    this.padding,
    this.physics,
    this.shrinkWrap = false,
  });

  @override
  State<ScrollToItemGrid<T>> createState() => _ScrollToItemGridState<T>();
}

class _ScrollToItemGridState<T> extends State<ScrollToItemGrid<T>> {
  final ScrollController _controller = ScrollController();
  Timer? _highlightTimer;
  String? _handledId;
  String? _inFlightId;
  bool _highlightActive = false;

  @override
  void initState() {
    super.initState();
    _scheduleScroll(widget.highlightId);
  }

  @override
  void didUpdateWidget(covariant ScrollToItemGrid<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.highlightId != oldWidget.highlightId) {
      _highlightTimer?.cancel();
      _highlightTimer = null;
      _inFlightId = null;
      _handledId = null;
      if (_highlightActive) {
        setState(() => _highlightActive = false);
      }
      _scheduleScroll(widget.highlightId);
      return;
    }
    if (widget.highlightId == null ||
        widget.highlightId!.isEmpty ||
        _handledId == widget.highlightId) {
      return;
    }
    final nowVisible =
        indexOfItemId(widget.items, widget.idOf, widget.highlightId!) >= 0;
    if (nowVisible) {
      _scheduleScroll(widget.highlightId);
    }
  }

  void _scheduleScroll(String? id) {
    if (id == null || id.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToTarget(id));
  }

  Future<void> _scrollToTarget(String id) async {
    if (!mounted || _handledId == id || _inFlightId == id) return;
    if (widget.highlightId != id) return;

    final index = indexOfItemId(widget.items, widget.idOf, id);
    if (index < 0) return;

    _inFlightId = id;
    try {
      if (!mounted) return;
      if (!_controller.hasClients) {
        await WidgetsBinding.instance.endOfFrame;
      }
      if (!mounted || !_controller.hasClients || widget.highlightId != id) {
        return;
      }

      final viewport = _controller.position.viewportDimension;
      final crossAxisExtent = _measureCrossAxisExtent();
      var targetOffset = 0.0;
      try {
        final layout = widget.gridDelegate.getLayout(
          SliverConstraints(
            axisDirection: AxisDirection.down,
            growthDirection: GrowthDirection.forward,
            userScrollDirection: ScrollDirection.idle,
            scrollOffset: 0,
            precedingScrollExtent: 0,
            overlap: 0,
            remainingPaintExtent: viewport,
            crossAxisExtent: crossAxisExtent,
            crossAxisDirection: AxisDirection.right,
            viewportMainAxisExtent: viewport,
            remainingCacheExtent: viewport * 2,
            cacheOrigin: 0,
          ),
        );
        final geo = layout.getGeometryForChildIndex(index);
        targetOffset = geo.scrollOffset + geo.mainAxisExtent / 2 - viewport / 2;
      } catch (_) {
        targetOffset = index * 200.0;
      }

      final maxExtent = _controller.position.maxScrollExtent;
      if (targetOffset < 0) targetOffset = 0;
      if (targetOffset > maxExtent) targetOffset = maxExtent;

      _handledId = id;
      await _controller.animateTo(
        targetOffset,
        duration: ScrollToItemGrid.scrollDuration,
        curve: Curves.easeInOutCubic,
      );

      if (!mounted || widget.highlightId != id) return;
      setState(() => _highlightActive = true);
      _highlightTimer?.cancel();
      _highlightTimer = Timer(ScrollToItemGrid.highlightDuration, () {
        if (!mounted) return;
        setState(() => _highlightActive = false);
      });
    } finally {
      if (_inFlightId == id) _inFlightId = null;
    }
  }

  double _measureCrossAxisExtent() {
    final ctx = _controller.position.context.storageContext;
    final render = ctx.findRenderObject();
    if (render is RenderBox && render.hasSize) {
      return render.size.width;
    }
    return 1000;
  }

  @override
  void dispose() {
    _highlightTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      controller: _controller,
      padding: widget.padding,
      physics: widget.physics,
      shrinkWrap: widget.shrinkWrap,
      gridDelegate: widget.gridDelegate,
      itemCount: widget.items.length,
      itemBuilder: (context, index) {
        final item = widget.items[index];
        final itemId = widget.idOf(item);
        final isHighlighted = _highlightActive && itemId == widget.highlightId;
        return KeyedSubtree(
          key: ValueKey(itemId),
          child: widget.itemBuilder(context, item, isHighlighted),
        );
      },
    );
  }
}
