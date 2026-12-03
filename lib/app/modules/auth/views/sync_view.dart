import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../routes/app_pages.dart';
import '../../../theme/app_theme.dart';
import '../controllers/sync_controller.dart';

const _forest = Color(0xFF102D25);
const _mint = Color(0xFFACEDC9);

class _SetupColors {
  const _SetupColors(this.app, this.scheme);

  factory _SetupColors.of(BuildContext context) =>
      _SetupColors(AppColors.of(context), Theme.of(context).colorScheme);

  final AppColors app;
  final ColorScheme scheme;

  Color get background => app.isDark ? app.bg : const Color(0xFFF4F6F1);
  Color get surface => app.card;
  Color get text => app.isDark ? app.text : const Color(0xFF17382C);
  Color get secondaryText => app.isDark ? app.subtext : const Color(0xFF566E63);
  Color get accent => app.isDark ? scheme.primary : const Color(0xFF1E714B);
  Color get onAccent => app.isDark ? scheme.onPrimary : Colors.white;
  Color get track => app.isDark ? app.textField : const Color(0xFFD9E2D7);
  Color get tint => app.isDark ? scheme.primaryContainer : const Color(0xFFE5EEE1);
  Color get onTint => app.isDark ? scheme.onPrimaryContainer : accent;
  Color get rail => app.isDark ? const Color(0xFF0D2520) : _forest;
}

class SyncView extends GetView<SyncController> {
  const SyncView({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = _SetupColors.of(context);
    final sync = controller;
    final workspace = _Workspace(sync.isCaptain);

    return Scaffold(
      backgroundColor: colors.background,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, window) {
            final wide = window.maxWidth >= 900;
            final roomy = wide && window.maxHeight >= 820;
            final railWidth = (window.maxWidth * .322).clamp(300.0, 480.0);
            return SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: window.maxHeight),
                child: wide
                    ? Stack(
                        children: [
                          PositionedDirectional(
                            start: 0,
                            top: 0,
                            bottom: 0,
                            width: railWidth,
                            child: ColoredBox(color: colors.rail),
                          ),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                width: railWidth,
                                child: _WorkspaceRail(workspace: workspace, roomy: roomy),
                              ),
                              Expanded(
                                child: _SetupPane(
                                  controller: sync,
                                  workspace: workspace,
                                  wide: true,
                                  roomy: roomy,
                                ),
                              ),
                            ],
                          ),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _MobileHeader(workspace: workspace),
                          _SetupPane(
                            controller: sync,
                            workspace: workspace,
                            wide: false,
                            roomy: false,
                          ),
                        ],
                      ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _Workspace {
  const _Workspace(this.isCaptain);

  final bool isCaptain;

  String get role => (isCaptain ? 'sync_captain_role' : 'sync_station_role').tr;
  String get title => (isCaptain ? 'sync_preparing_floor' : 'sync_preparing_station').tr;
  String get intro => (isCaptain ? 'sync_captain_intro' : 'sync_station_intro').tr;

  List<(IconData, String)> get contents => [
    (Icons.table_restaurant_outlined, isCaptain ? 'sync_captain_tables' : 'sync_station_tables'),
    (Icons.menu_book_outlined, isCaptain ? 'sync_captain_menu' : 'sync_station_menu'),
    (Icons.receipt_long_outlined, isCaptain ? 'sync_captain_orders' : 'sync_station_stock'),
  ];
}

class _Brand extends StatelessWidget {
  const _Brand();

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const Icon(Icons.storage_rounded, size: 23, color: _mint),
        const SizedBox(width: 12),
        Expanded(
          child: _Label('sync_workspace'.tr, size: 17, color: Colors.white, bold: true),
        ),
      ],
    );
  }
}

class _MobileHeader extends StatelessWidget {
  const _MobileHeader({required this.workspace});

  final _Workspace workspace;

  @override
  Widget build(BuildContext context) {
    final colors = _SetupColors.of(context);
    return ColoredBox(
      color: colors.rail,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(20, 18, 20, 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const _Brand(),
            const SizedBox(height: 10),
            _Pill(workspace.role, dark: true),
          ],
        ),
      ),
    );
  }
}

class _WorkspaceRail extends StatelessWidget {
  const _WorkspaceRail({required this.workspace, required this.roomy});

  final _Workspace workspace;
  final bool roomy;

  @override
  Widget build(BuildContext context) {
    final padding = roomy ? 48.0 : 28.0;
    return Padding(
      padding: EdgeInsets.all(padding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _Brand(),
          SizedBox(height: roomy ? 28 : 16),
          const Divider(color: Color(0xFF335247)),
          SizedBox(height: roomy ? 77 : 30),
          _Pill(workspace.role, dark: true),
          SizedBox(height: roomy ? 26 : 16),
          Semantics(
            header: true,
            child: _Label(
              (workspace.isCaptain ? 'sync_captain_rail' : 'sync_station_rail').tr,
              size: roomy ? 40 : 27,
              color: Colors.white,
              bold: true,
            ),
          ),
          const SizedBox(height: 20),
          _Label(
            workspace.intro,
            size: roomy ? 16 : 14,
            color: const Color(0xFFB8CEC2),
          ),
          SizedBox(height: roomy ? 54 : 28),
          _Label('sync_workspace_contents'.tr, size: 13, color: const Color(0xFFB8CEC2)),
          const SizedBox(height: 16),
          for (final (icon, label) in workspace.contents)
            Padding(
              padding: EdgeInsets.only(bottom: roomy ? 24 : 16),
              child: Row(
                children: [
                  Icon(icon, size: 20, color: _mint),
                  const SizedBox(width: 14),
                  Expanded(child: _Label(label.tr, size: 15, color: Colors.white)),
                ],
              ),
            ),
          // SizedBox(height: roomy ? 42 : 16),
          // Container(
          //   padding: const EdgeInsets.all(16),
          //   decoration: BoxDecoration(
          //     color: const Color(0xFF1D4034),
          //     borderRadius: BorderRadius.circular(14),
          //   ),
          //   child: Row(
          //     children: [
          //       const Icon(Icons.verified_user_outlined, size: 18, color: _mint),
          //       const SizedBox(width: 12),
          //       Expanded(
          //         child: _Label('sync_device_storage'.tr, size: 13, color: Colors.white),
          //       ),
          //     ],
          //   ),
          // ),
        ],
      ),
    );
  }
}

class _SetupPane extends StatelessWidget {
  const _SetupPane({
    required this.controller,
    required this.workspace,
    required this.wide,
    required this.roomy,
  });

  final SyncController controller;
  final _Workspace workspace;
  final bool wide;
  final bool roomy;

  @override
  Widget build(BuildContext context) {
    final colors = _SetupColors.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: wide ? (roomy ? 48 : 32) : 20,
        vertical: roomy ? 48 : 22,
      ),
      child: Obx(() {
      final stage = controller.stage.value;
      final progress = controller.progress.value.clamp(0.0, 1.0).toDouble();
      final failed = controller.hasError.value;
      final complete = controller.isComplete.value;
      final reconnecting = controller.reconnectingRequests.value > 0;
      final slow = controller.slowRequests.value > 0;
      final seconds = controller.retrySeconds.value;
      final active = !failed && !complete && !reconnecting;
      final (heading, message, icon) = switch ((
        failed,
        complete,
        reconnecting,
        seconds > 0,
      )) {
        (true, _, _, _) => (
          'sync_failed_title'.tr,
          'sync_failed_retry_hint'.tr,
          Icons.error_outline,
        ),
        (_, true, _, _) => (
          'sync_complete'.tr,
          'sync_opening_pos'.tr,
          Icons.check_circle_outline,
        ),
        (_, _, true, true) => (
          'sync_paused_title'.tr,
          'sync_paused_hint'.tr,
          Icons.wifi_off_rounded,
        ),
        (_, _, true, false) => (
          'sync_reconnecting_title'.tr,
          'sync_reconnecting_hint'.tr,
          Icons.sync_rounded,
        ),
        _ => (
          controller.statusMessage.value.tr,
          slow ? 'sync_waiting_for_server'.tr : 'sync_setup_continue'.tr,
          Icons.sync_rounded,
        ),
      };

        final connected = stage != SyncStage.connection && !failed && !reconnecting && !slow;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: [
                _Label('sync_device_setup'.tr, size: 12, color: colors.secondaryText, bold: true),
                if (connected)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.wifi_rounded, size: 17, color: colors.accent),
                      const SizedBox(width: 7),
                      Flexible(
                        child: _Label('sync_server_connected'.tr, size: 13, color: colors.accent),
                      ),
                    ],
                  ),
              ],
            ),
            SizedBox(height: roomy ? 87 : 26),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 600),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(child: _ProgressRing(progress: progress, roomy: roomy, wide: wide)),
                    SizedBox(height: roomy ? 42 : 22),
                    Semantics(
                      header: true,
                      child: _Label(
                        workspace.title,
                        size: roomy ? 34 : wide ? 28 : 24,
                        bold: true,
                        align: TextAlign.center,
                      ),
                    ),
                    if (!wide) ...[
                      const SizedBox(height: 8),
                      _Label(workspace.intro, size: 14, color: colors.secondaryText, align: TextAlign.center),
                    ],
                    SizedBox(height: roomy ? 34 : 20),
                    _StatusCard(
                      heading: heading,
                      message: active && !slow ? null : message,
                      icon: icon,
                      stage: active ? stage : null,
                      countDown: reconnecting ? seconds : 0,
                      retry: failed ? controller.startSync : reconnecting && seconds > 0 ? controller.retryNow : null,
                      canReturn: failed,
                    ),
                    SizedBox(height: roomy ? 44 : 22),
                    _StepTrack(
                      stage: stage,
                      complete: complete,
                      workspace: workspace,
                    ),
                    if (active) ...[
                      SizedBox(height: roomy ? 36 : 20),
                      _Label('sync_setup_continue'.tr, size: 13, color: colors.secondaryText, align: TextAlign.center),
                    ],
                    SizedBox(height: roomy ? 36 : 16),
                    Divider(color: colors.track),
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Row(
                        children: [
                          Icon(Icons.storage_rounded, color: colors.secondaryText, size: 16),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _Label(
                              'keep_app_open_msg'.tr.replaceAll('\n', ' '),
                              size: 12,
                              color: colors.secondaryText,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      }),
    );
  }
}

class _ProgressRing extends StatelessWidget {
  const _ProgressRing({required this.progress, required this.roomy, required this.wide});

  final double progress;
  final bool roomy;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final colors = _SetupColors.of(context);
    final size = roomy ? 210.0 : wide ? 140.0 : 132.0;
    final target = progress.clamp(0.0, 1.0);

    return Semantics(
      label: 'sync_progress_label'.tr,
      value: '${(target * 100).floor()}%', // real value, not the animated one
      excludeSemantics: true,
      child: TweenAnimationBuilder<double>(
        // begin only applies on first build -> ring fills from 0 on entrance;
        // later changes animate from the current value to the new target.
        tween: Tween<double>(begin: 0, end: target),
        duration: const Duration(milliseconds: 700),
        curve: Curves.easeOutCubic,
        builder: (context, value, _) {
          final percent = '${(value * 100).floor()}%';
          final done = value >= 0.999;

          return AnimatedScale(
            scale: done ? 1.04 : 1.0,
            duration: const Duration(milliseconds: 350),
            curve: Curves.easeOutBack,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 400),
              curve: Curves.easeInOut,
              width: size,
              height: size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: colors.accent.withOpacity(0.10 + 0.20 * value),
                    blurRadius: 12 + 20 * value,
                    spreadRadius: done ? 2 : 0,
                  ),
                ],
              ),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  CircularProgressIndicator(
                    value: value,
                    strokeWidth: roomy ? 10 : 8,
                    strokeCap: StrokeCap.round,
                    color: colors.accent,
                    backgroundColor: colors.track,
                  ),
                  Padding(
                    padding: const EdgeInsets.all(18),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _Label(percent, size: roomy ? 52 : 34, bold: true),
                          _Label('sync_progress_label'.tr,
                              size: 12, color: colors.secondaryText),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({
    required this.heading,
    required this.icon,
    required this.message,
    required this.stage,
    required this.countDown,
    required this.retry,
    required this.canReturn,
  });

  final String heading;
  final IconData icon;
  final String? message;
  final SyncStage? stage;
  final int countDown;
  final VoidCallback? retry;
  final bool canReturn;

  @override
  Widget build(BuildContext context) {
    final colors = _SetupColors.of(context);
    final step = stage;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.track),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(color: colors.tint, borderRadius: BorderRadius.circular(12)),
                child: Icon(icon, color: colors.onTint, size: 21),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _Label(heading, size: 16, bold: true),
                      if (message case final description?) ...[
                        const SizedBox(height: 4),
                        _Label(description, size: 13, color: colors.secondaryText),
                      ],
                      if (countDown > 0) ...[
                        const SizedBox(height: 4),
                        _Label('sync_retry_countdown'.trParams({'seconds': '$countDown'}), size: 13, color: colors.secondaryText),
                      ],
                      if (step != null) ...[
                        const SizedBox(height: 6),
                        _Pill('sync_step_counter'.trParams({
                          'step': '${step.index + 1}',
                          'total': '${SyncStage.values.length}',
                        })),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (retry != null) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: colors.accent, foregroundColor: colors.onAccent),
                  onPressed: retry,
                  icon: const Icon(Icons.refresh),
                  label: Text('retry_sync'.tr),
                ),
                if (canReturn)
                  TextButton(
                    style: TextButton.styleFrom(foregroundColor: colors.accent),
                    onPressed: () => Get.offAllNamed(Routes.AUTH),
                    child: Text('back_to_login'.tr),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _StepTrack extends StatelessWidget {
  const _StepTrack({required this.stage, required this.complete, required this.workspace});

  final SyncStage stage;
  final bool complete;
  final _Workspace workspace;

  @override
  Widget build(BuildContext context) {
    final colors = _SetupColors.of(context);
    return LayoutBuilder(
      builder: (context, track) {
        final showLabels =
            track.maxWidth >= 430 && MediaQuery.textScalerOf(context).scale(12) <= 18;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final step in SyncStage.values) ...[
              if (step.index > 0) const SizedBox(width: 8),
              Expanded(child: _step(step, showLabels, colors)),
            ],
          ],
        );
      },
    );
  }

  Widget _step(SyncStage step, bool showLabels, _SetupColors colors) {
    final done = complete || step.index < stage.index;
    final current = !complete && step == stage;
    final color = done || current ? colors.accent : colors.secondaryText;
    final label = switch (step) {
      SyncStage.connection => 'sync_step_connect'.tr,
      SyncStage.tables => 'sync_step_tables'.tr,
      SyncStage.menu => 'sync_step_menu'.tr,
      SyncStage.workspace => (workspace.isCaptain ? 'sync_step_orders' : 'sync_step_stock').tr,
      SyncStage.finalizing => 'sync_step_finish'.tr,
    };
    final status = (done ? 'sync_step_ready' : current ? 'sync_in_progress' : 'sync_step_waiting').tr;

    return Semantics(
      label: label,
      value: status,
      selected: current,
      excludeSemantics: true,
      child: Column(
        children: [
          Container(
            height: 4,
            decoration: BoxDecoration(
              color: done || current ? colors.accent : colors.track,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          const SizedBox(height: 10),
          if (done)
            Icon(Icons.check_rounded, size: 16, color: color)
          else
            _Label('${step.index + 1}'.padLeft(2, '0'), size: 12, color: color, bold: current),
          if (showLabels) ...[
            const SizedBox(height: 4),
            _Label(label, size: 12, color: color, bold: current, align: TextAlign.center),
          ],
        ],
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill(this.label, {this.dark = false});

  final String label;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final colors = _SetupColors.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF294D40) : colors.tint,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: _Label(label, size: 12, color: dark ? _mint : colors.onTint, bold: true),
      ),
    );
  }
}

class _Label extends StatelessWidget {
  const _Label(this.text, {required this.size, this.color, this.bold = false, this.align});

  final String text;
  final double size;
  final Color? color;
  final bool bold;
  final TextAlign? align;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      textAlign: align,
      style: TextStyle(
        color: color ?? _SetupColors.of(context).text,
        fontSize: size,
        height: 1.35,
        fontWeight: bold ? FontWeight.w600 : FontWeight.w400,
      ),
    );
  }
}
