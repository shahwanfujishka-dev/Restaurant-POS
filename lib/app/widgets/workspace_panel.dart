import 'package:flutter/material.dart';

/// Slides a fixed-size panel over its content, then docks it once at rest.
class WorkspacePanel extends StatefulWidget {
  const WorkspacePanel({
    super.key,
    required this.visible,
    required this.axis,
    required this.extent,
    required this.duration,
    required this.panel,
    required this.contentBuilder,
    this.keepPanelMounted = false,
  });

  final bool visible;
  final Axis axis;
  final double extent;
  final Duration duration;
  final Widget panel;
  final Widget Function(double inset) contentBuilder;
  final bool keepPanelMounted;

  @override
  State<WorkspacePanel> createState() => _WorkspacePanelState();
}

class _WorkspacePanelState extends State<WorkspacePanel> {
  late bool _settledOpen = widget.visible;
  late bool _reduceMotion;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_reduceMotion) _settledOpen = widget.visible;
  }

  @override
  void didUpdateWidget(WorkspacePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible != widget.visible) {
      _settledOpen = _reduceMotion && widget.visible;
    }
  }

  void _dockPanel() {
    if (widget.visible && !_settledOpen) {
      setState(() => _settledOpen = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final vertical = widget.axis == Axis.vertical;
    final docked = widget.visible && _settledOpen;
    final inset = docked ? widget.extent : 0.0;
    final trailing = Directionality.of(context) == TextDirection.rtl
        ? -1.0
        : 1.0;

    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(child: widget.contentBuilder(inset)),
          PositionedDirectional(
            top: 0,
            bottom: vertical ? null : 0,
            start: vertical ? 0 : null,
            end: 0,
            width: vertical ? null : widget.extent,
            height: vertical ? widget.extent : null,
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: widget.visible ? 1.0 : 0.0),
              duration: _reduceMotion ? Duration.zero : widget.duration,
              curve: Curves.easeOutCubic,
              onEnd: _reduceMotion ? null : _dockPanel,
              builder: (context, progress, child) {
                if (_reduceMotion) progress = widget.visible ? 1 : 0;
                final offstage = !widget.visible && progress == 0;
                if (offstage && !widget.keepPanelMounted) {
                  return const SizedBox.shrink();
                }

                final remaining = 1 - progress;
                return Offstage(
                  offstage: offstage,
                  child: TickerMode(
                    enabled: !offstage,
                    child: FractionalTranslation(
                      translation: vertical
                          ? Offset(0, -remaining)
                          : Offset(remaining * trailing, 0),
                      child: child,
                    ),
                  ),
                );
              },
              child: ExcludeFocus(
                excluding: !docked,
                child: ExcludeSemantics(
                  excluding: !docked,
                  child: IgnorePointer(
                    ignoring: !docked,
                    child: RepaintBoundary(child: widget.panel),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
