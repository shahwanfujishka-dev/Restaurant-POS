import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:get/get.dart' hide ScreenType;
import 'package:package_info_plus/package_info_plus.dart';
import '../../../../../helper/screen_type.dart';
import '../../../../data/services/database_helper.dart';
import '../../../../data/services/sync_service.dart';
import '../../../../data/utils/AppState.dart';
import '../../../../theme/app_theme.dart';
import '../../../../theme/app_typography.dart';
import '../../../../widgets/backup_health_view.dart';
import '../../controller/settings_controller.dart';
import 'backup_files_view.dart';

class SettingsView extends GetView<SettingsController> {
  const SettingsView({super.key});

  static final _packageInfo = PackageInfo.fromPlatform();

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final isCaptain = AppState.isCaptain;
    final isMobile = ScreenType.isMobile();
    return Scaffold(
      backgroundColor: colors.bg,
      appBar: isMobile
          ? AppBar(
              title: Text('settings'.tr),
              backgroundColor: colors.bg,
              foregroundColor: colors.text,
            )
          : null,
      body: SafeArea(
        top: !isMobile,
        child: Align(
          alignment: Alignment.topCenter,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
            children: [
              _section(context, 'operation_mode'.tr, _buildOperationModeCard(context)),
              Obx(() {
                if (!controller.isLocalMode) return const SizedBox.shrink();
                return Column(
                  children: [
                    _section(
                      context,
                      (isCaptain ? 'main_cashier_connection' : 'local_hub').tr,
                      _buildLocalHubCard(context),
                    ),
                    _section(context, 'order_visibility'.tr, _buildOrderVisibilityCard(context)),
                    if (controller.isHost)
                      _section(context, 'token_reset'.tr, _buildOpeningTimeCard(context)),
                  ],
                );
              }),
              if (!isCaptain)
                Obx(() {
                  if (controller.isLocalMode && controller.isClient) {
                    return const SizedBox.shrink();
                  }
                  return _section(
                    context,
                    'settings_live_status'.tr,
                    controller.isOnlineMode
                        ? _settingsCard(context, [_buildSalesStatus(context)])
                        : _buildSyncPreferencesCard(context),
                  );
                }),
              if (!isCaptain)
                Obx(() {
                  if (controller.isLocalMode && controller.isClient) {
                    return const SizedBox.shrink();
                  }
                  return _section(
                    context,
                    'settings_backup_recovery'.tr,
                    _buildBackupCard(context),
                  );
                }),
              _section(
                context,
                'about_app'.tr,
                _settingsCard(
                  context,
                  [
                    FutureBuilder<PackageInfo>(
                      future: _packageInfo,
                      builder: (context, snapshot) {
                        final info = snapshot.data;
                        final version = info == null
                            ? '—'
                            : info.buildNumber.isEmpty
                            ? info.version
                            : '${info.version}';
                        return _buildInfoTile(
                          context,
                          Icons.info_outline,
                          'version'.tr,
                          version,
                        );
                      },
                    ),
                    Divider(height: 1, color: colors.border),
                    _buildInfoTile(
                      context,
                      Icons.storefront_outlined,
                      'branch'.tr,
                      AppState.branchDisName.toUpperCase(),
                    ),
                  ],
                ),
              ),
              _section(context, 'account'.tr, _buildAccountCard(context)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _section(BuildContext context, String title, Widget content) {
    final colors = AppColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: AppTypography.cardTitle.copyWith(
              color: colors.text,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          content,
        ],
      ),
    );
  }

  Widget _settingsCard(BuildContext context, List<Widget> children) {
    final colors = AppColors.of(context);
    return Material(
      color: colors.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: children),
    );
  }

  Widget _buildBackupCard(BuildContext context) {
    final colors = AppColors.of(context);
    return _settingsCard(context, [
      if (DatabaseHelper.supportsRecovery) ...[
        const BackupHealthTile(),
        Divider(height: 1, color: colors.border),
      ],
      Obx(() {
        final checking = controller.isCheckingOrderBackup.value;
        return ListTile(
          leading: checking
              ? const SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(Icons.verified_outlined, color: colors.subtext),
          title: Text('settings_check_backup'.tr),
          subtitle: Text(checking ? 'settings_checking_backup'.tr : 'settings_view_archive'.tr),
          trailing: checking ? null : const Icon(Icons.chevron_right),
          onTap: checking ? null : controller.checkOrderBackup,
        );
      }),
      if (DatabaseHelper.supportsRecovery) ...[
        // Divider(height: 1, color: colors.border),
        // ListTile(
        //   leading: Icon(Icons.folder_outlined, color: colors.subtext),
        //   title: Text('backup_support_files'.tr),
        //   subtitle: Text('backup_support_hint'.tr),
        //   trailing: const Icon(Icons.chevron_right),
        //   onTap: () => Navigator.of(context).push(
        //     MaterialPageRoute<void>(builder: (_) => const BackupFilesView()),
        //   ),
        // ),
        Divider(height: 1, color: colors.border),
        ListTile(
          leading: Icon(Icons.settings_backup_restore, color: colors.subtext),
          title: Text('settings_restore_backup'.tr),
          subtitle: Text('settings_restore_backup_desc'.tr),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _requestDatabaseRecovery(context),
        ),
        Divider(height: 1, color: colors.border),
        ListTile(
          leading: Icon(Icons.fact_check_outlined, color: colors.subtext),
          title: Text('settings_review_recovered_sales'.tr),
          subtitle: Text('settings_review_recovered_sales_desc'.tr),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _reviewRecoveredSales(context),
        ),
      ],
    ]);
  }

  Future<void> _reviewRecoveredSales(
    BuildContext context, {
    bool openSingleSale = false,
  }) async {
    final database = DatabaseHelper.instance;
    try {
      final sales = await database.getRecoveredOrdersForReview();
      if (!context.mounted) return;
      var selected = openSingleSale && sales.length == 1 ? sales.single : null;
      selected ??= await showDialog<Map<String, Object?>>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('settings_review_recovered_sales'.tr),
          constraints: const BoxConstraints(maxWidth: 560),
          scrollable: true,
          content: sales.isEmpty
              ? Text('settings_no_recovered_sales'.tr)
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('settings_review_sales_instructions'.tr),
                    for (final sale in sales)
                      ListTile(
                        title: Text(_recoveredSaleReference(sale)),
                        subtitle: Text([
                          'settings_sale_local_id'.trParams({'id': '${sale['uuid']}'}),
                          if (sale['server_id'] != null) 'settings_sale_server_id'.trParams({'id': '${sale['server_id']}'}),
                          if (sale['created_at'] != null) '${sale['created_at']}',
                          'settings_pending_payments'.trParams({'count': '${sale['pending_payments']}'}),
                        ].join('\n')),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => Navigator.pop(dialogContext, sale),
                      ),
                  ],
                ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text('close'.tr),
            ),
          ],
        ),
      );
      final sale = selected;
      if (sale == null || !context.mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          constraints: const BoxConstraints(maxWidth: 560),
          title: Text('settings_release_sale'.trParams({'ref': _recoveredSaleReference(sale)})),
          content: Text('settings_release_sale_instructions'.tr),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text('settings_keep_sale_on_hold'.tr),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text('settings_confirm_sale_sync'.tr),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
      await controller.releaseRecoveredSale(
        sale['uuid'] as String,
        onReviewRecoveredSales: () {
          if (context.mounted) {
            _reviewRecoveredSales(context, openSingleSale: true);
          }
        },
      );
    } catch (error) {
      debugPrint('Could not review recovered sales: $error');
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('settings_recovered_sales_failed'.tr)),
      );
    }
  }

  String _recoveredSaleReference(Map<String, Object?> sale) =>
      [sale['branch_inv'], sale['inv_no'], sale['uuid']]
          .whereType<String>()
          .firstWhere((value) => value.isNotEmpty && value != '0');

  Future<void> _requestDatabaseRecovery(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('settings_restore_backup'.tr),
        content: Text('settings_restore_next_launch_instructions'.tr),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text('cancel'.tr),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('settings_recovery_next_launch'.tr),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await AppState.requestDatabaseRecovery();
      messenger.showSnackBar(SnackBar(
        content: Text('settings_reopen_for_recovery'.tr),
      ));
    } catch (_) {
      messenger.showSnackBar(SnackBar(
        content: Text('settings_schedule_recovery_failed'.tr),
      ));
    }
  }

  Widget _buildOperationModeCard(BuildContext context) {
    final colors = AppColors.of(context);
    return Container(
      decoration: BoxDecoration(
        color: colors.card,
        borderRadius: BorderRadius.circular(12.r),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: colors.isDark ? 0.2 : 0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Obx(() {
        final switching = controller.isChangingRole.value;
        return Column(
          children: [
            if (switching) const LinearProgressIndicator(),
            ListTile(
              onTap: switching ? null : () => controller.changeOperationMode(false),
              leading: CircleAvatar(
                backgroundColor: !controller.isLocalMode
                    ? AppTheme.primaryGreen.withValues(alpha:0.1)
                    : colors.textField,
                child: Icon(
                  Icons.cloud_outlined,
                  color: !controller.isLocalMode
                      ? AppTheme.primaryGreen
                      : colors.subtext,
                ),
              ),
              title: Text(
                'online_mode'.tr,
                style: TextStyle(
                  color: colors.text,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                'online_mode_desc'.tr,
                style: TextStyle(color: colors.subtext),
              ),
              trailing: Radio<bool>(
                value: false,
                groupValue: controller.isLocalMode,
                onChanged: switching ? null : (_) => controller.changeOperationMode(false),
                activeColor: AppTheme.primaryGreen,
              ),
            ),
            Divider(height: 1, color: colors.border),
            ListTile(
              onTap: switching ? null : () => controller.changeOperationMode(true),
              leading: CircleAvatar(
                backgroundColor: controller.isLocalMode
                    ? AppTheme.primaryGreen.withOpacity(0.1)
                    : colors.textField,
                child: Icon(
                  Icons.wifi,
                  color: controller.isLocalMode
                      ? AppTheme.primaryGreen
                      : colors.subtext,
                ),
              ),
              title: Text(
                'local_hub_mode'.tr,
                style: TextStyle(
                  color: colors.text,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                'local_hub_mode_desc'.tr,
                style: TextStyle(color: colors.subtext),
              ),
              trailing: Radio<bool>(
                value: true,
                groupValue: controller.isLocalMode,
                onChanged: switching ? null : (_) => controller.changeOperationMode(true),
                activeColor: AppTheme.primaryGreen,
              ),
            ),
            if (controller.isLocalMode && controller.isHost) ...[
              Divider(height: 1, color: colors.border),
              ListTile(
                leading: Icon(
                  Icons.cloud_download_outlined,
                  color: colors.subtext,
                ),
                title: Text('local_mode_retry_orders'.tr),
                subtitle: Text('local_mode_retry_orders_desc'.tr),
                onTap: switching ? null : controller.retryLocalOrderDownload,
              ),
            ],
            Divider(height: 1, color: colors.border),
            SwitchListTile(
              secondary: CircleAvatar(
                backgroundColor: colors.textField,
                child: Icon(Icons.print_outlined, color: colors.subtext),
              ),
              title: Text(
                'require_order_printing'.tr,
                style: TextStyle(
                  color: colors.text,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                (controller.isLocalMode
                        ? 'require_order_printing_local_desc'
                        : 'require_order_printing_online_desc')
                    .tr,
                style: TextStyle(color: colors.subtext),
              ),
              value: controller.requireOrderPrinting.value,
              onChanged: controller.setRequireOrderPrinting,
            ),
          ],
        );
      }),
    );
  }

  Widget _buildOpeningTimeCard(BuildContext context) {
    final colors = AppColors.of(context);
    return Container(
      decoration: BoxDecoration(
        color: colors.card,
        borderRadius: BorderRadius.circular(12.r),
      ),
      child: Obx(() {
        final t = controller.openingTime.value;
        return ListTile(
          onTap: () => controller.pickOpeningTime(context),
          leading: CircleAvatar(
            backgroundColor: AppTheme.primaryGreen.withOpacity(0.1),
            child: const Icon(Icons.access_time, color: AppTheme.primaryGreen),
          ),
          title: Text(
            'opening_time'.tr,
            style: TextStyle(color: colors.text, fontWeight: FontWeight.w600),
          ),
          subtitle: Text(
            t == null
                ? 'opening_time_not_set'.tr
                : 'opening_time_desc'.trParams({'time': t.format(context)}),
            style: TextStyle(color: colors.subtext),
          ),
          trailing: t == null
              ? Icon(Icons.edit_outlined, color: colors.subtext)
              : IconButton(
                  icon: Icon(Icons.close, color: colors.subtext),
                  onPressed: controller.clearOpeningTime,
                ),
        );
      }),
    );
  }

  Widget _buildConnectedDevicesTile(BuildContext context) {
    final colors = AppColors.of(context);
    return Obx(() {
      final devices = controller.connectedDevices;
      return ExpansionTile(
        leading: Icon(Icons.devices_other, color: colors.subtext),
        title: Text('connected_devices'.tr, style: TextStyle(color: colors.text)),
        subtitle: Text(
          devices.isEmpty
              ? 'no_clients_connected'.tr
              : 'settings_clients_connected'.trParams({'count': '${devices.length}'}),
        style: TextStyle(color: colors.subtext),
        ),
        children: devices.isEmpty
            ? [
                Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: 16.w,
                    vertical: 8.h,
                  ),
                  child: Text(
                    'waiting_for_clients'.tr,
                    style: TextStyle(color: colors.subtext),
                  ),
                ),
              ]
            : devices.map((d) {
                return ListTile(
                  dense: true,
                  leading: Icon(
                    Icons.smartphone,
                    color: colors.subtext,
                    size: 20.sp,
                  ),
                  title: Text(
                    d['deviceName']?.toString() ?? 'unnamed_device'.tr,
                    style: TextStyle(color: colors.text),
                  ),
                  subtitle: (d['userName']?.toString().isNotEmpty ?? false)
                      ? Text(
                          d['userName'].toString(),
                          style: TextStyle(color: colors.subtext),
                        )
                      : null,
                );
              }).toList(),
      );
    });
  }

  Widget _buildLocalHubCard(BuildContext context) {
    final colors = AppColors.of(context);
    return Container(
      decoration: BoxDecoration(
        color: colors.card,
        borderRadius: BorderRadius.circular(12.r),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(colors.isDark ? 0.2 : 0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Obx(
        () => Column(
          children: [
            if (AppState.isCaptain)
              ListTile(
                leading: Icon(Icons.wifi, color: colors.subtext),
                title: Text('captain_hub_instructions'.tr),
              )
            else ...[
              ListTile(
                onTap: controller.isChangingRole.value
                    ? null
                    : () => controller.becomeHost(),
                leading: CircleAvatar(
                  backgroundColor: controller.isHost
                      ? AppTheme.primaryGreen.withOpacity(0.1)
                      : colors.textField,
                  child: Icon(
                    Icons.dns_outlined,
                    color: controller.isHost
                        ? AppTheme.primaryGreen
                        : colors.subtext,
                  ),
                ),
                title: Text(
                  'host_this_device'.tr,
                  style: TextStyle(
                    color: colors.text,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Text(
                  'host_desc'.tr,
                  style: TextStyle(color: colors.subtext),
                ),
                trailing: controller.isChangingRole.value
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Radio<bool>(
                        value: true,
                        groupValue: controller.isHost,
                        onChanged: (_) => controller.becomeHost(),
                        activeColor: AppTheme.primaryGreen,
                      ),
              ),
              Divider(height: 1, color: colors.border),
              ListTile(
                onTap: controller.isChangingRole.value
                    ? null
                    : () => controller.becomeClient(),
                leading: CircleAvatar(
                  backgroundColor: controller.isClient
                      ? AppTheme.primaryGreen.withOpacity(0.1)
                      : colors.textField,
                  child: Icon(
                    Icons.smartphone,
                    color: controller.isClient
                        ? AppTheme.primaryGreen
                        : colors.subtext,
                  ),
                ),
                title: Text(
                  'connect_as_client'.tr,
                  style: TextStyle(
                    color: colors.text,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Text(
                  'client_desc'.tr,
                  style: TextStyle(color: colors.subtext),
                ),
                trailing: controller.isChangingRole.value
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Radio<bool>(
                        value: true,
                        groupValue: controller.isClient,
                        onChanged: (_) => controller.becomeClient(),
                        activeColor: AppTheme.primaryGreen,
                      ),
              ),
              Divider(height: 1, color: colors.border),
            ],

            if (controller.isHost) ...[
              Divider(height: 1, color: colors.border),
              ListTile(
                leading: Icon(Icons.router_outlined, color: colors.subtext),
                title: Text(
                  'hub_address'.tr,
                  style: TextStyle(color: colors.text),
                ),
                subtitle: Text(
                  controller.hostIp.value?.isNotEmpty == true
                    ? controller.hubUrl
                    : 'settings_not_configured'.tr,
                  style: TextStyle(
                    color: colors.subtext,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                trailing: IconButton(
                  icon: Icon(Icons.copy_outlined, color: colors.subtext),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: controller.hubUrl));
                    Get.snackbar(
                      'copied'.tr,
                      'hub_address_copied'.tr,
                      snackPosition: SnackPosition.BOTTOM,
                    );
                  },
                ),
              ),
              Divider(height: 1, color: colors.border),
              ListTile(
                leading: Icon(Icons.settings_ethernet, color: colors.subtext),
                title: Text(
                  'server_port'.tr,
                  style: TextStyle(color: colors.text),
                ),
                subtitle: Text(
                  controller.hostPort.value.toString(),
                  style: TextStyle(color: colors.subtext),
                ),
              ),
              Divider(height: 1, color: colors.border),
              _buildHubStatusTile(context, isHost: true),
              Divider(height: 1, color: colors.border),
              _buildConnectedDevicesTile(context),
            ],

            if (controller.isClient) ...[
              Divider(height: 1, color: colors.border),
              ListTile(
                leading: Icon(Icons.router_outlined, color: colors.subtext),
                title: Text(
                  'main_cashier_ip'.tr,
                  style: TextStyle(color: colors.text),
                ),
                subtitle: Text(
                  controller.hostIp.value ?? 'hub_address_not_set'.tr,
                  style: TextStyle(color: colors.subtext),
                ),
                trailing: Icon(Icons.edit_outlined, color: colors.subtext),
                onTap: controller.isTestingHubConnection.value
                    ? null
                    : () => _showHostIpDialog(context),
              ),
              Divider(height: 1, color: colors.border),
              ListTile(
                leading: Icon(Icons.settings_ethernet, color: colors.subtext),
                title: Text('hub_port'.tr, style: TextStyle(color: colors.text)),
                subtitle: Text(
                  controller.hostPort.value.toString(),
                  style: TextStyle(color: colors.subtext),
                ),
                trailing: Icon(Icons.edit_outlined, color: colors.subtext),
                onTap: controller.isTestingHubConnection.value
                    ? null
                    : () => _showHostPortDialog(context),
              ),
              Divider(height: 1, color: colors.border),
              _buildHubStatusTile(context, isHost: false),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildHubStatusTile(BuildContext context, {required bool isHost}) {
    final colors = AppColors.of(context);
    return ListTile(
      leading: Obx(() {
        final bool connected = isHost
            ? controller.isHubServerRunning.value
            : controller.isHubConnected.value;
        return CircleAvatar(
          backgroundColor: connected
              ? AppTheme.primaryGreen.withOpacity(0.1)
              : Colors.orange.withOpacity(0.1),
          child: Icon(
            connected ? Icons.check_circle_outline : Icons.wifi_off,
            color: connected ? AppTheme.primaryGreen : Colors.orange,
          ),
        );
      }),
      title: Text('hub_status'.tr, style: TextStyle(color: colors.text)),
      subtitle: Obx(
        () => Text(
          isHost
              ? (controller.isHubServerRunning.value
                    ? 'server_running'.tr
                    : 'server_stopped'.tr)
              : (controller.isHubConnected.value
                    ? 'connected'.tr
                    : 'not_connected'.tr),
          style: TextStyle(color: colors.subtext),
        ),
      ),
      trailing: isHost
          ? IconButton(
              icon: const Icon(Icons.refresh),
              onPressed: () => controller.startLocalServer(),
            )
          : Obx(
              () => TextButton(
                onPressed: controller.isTestingHubConnection.value
                    ? null
                    : () => controller.testHubConnection(),
                child: controller.isTestingHubConnection.value
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text('connect_to_hub'.tr),
              ),
            ),
    );
  }

  Widget _buildOrderVisibilityCard(BuildContext context) {
    final colors = AppColors.of(context);
    return Container(
      decoration: BoxDecoration(
        color: colors.card,
        borderRadius: BorderRadius.circular(12.r),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(colors.isDark ? 0.2 : 0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Obx(
        () => Column(
          children: [
            ListTile(
              onTap: () => controller.toggleOrderVisibility(false),
              leading: CircleAvatar(
                backgroundColor: !controller.showMyOrdersOnly.value
                    ? AppTheme.primaryGreen.withOpacity(0.1)
                    : colors.textField,
                child: Icon(
                  Icons.groups_outlined,
                  color: !controller.showMyOrdersOnly.value
                      ? AppTheme.primaryGreen
                      : colors.subtext,
                ),
              ),
              title: Text(
                'all_orders'.tr,
                style: TextStyle(
                  color: colors.text,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                'all_orders_desc'.tr,
                style: TextStyle(color: colors.subtext),
              ),
              trailing: Radio<bool>(
                value: false,
                groupValue: controller.showMyOrdersOnly.value,
                onChanged: (_) => controller.toggleOrderVisibility(false),
                activeColor: AppTheme.primaryGreen,
              ),
            ),
            Divider(height: 1, color: colors.border),
            ListTile(
              onTap: () => controller.toggleOrderVisibility(true),
              leading: CircleAvatar(
                backgroundColor: controller.showMyOrdersOnly.value
                    ? AppTheme.primaryGreen.withOpacity(0.1)
                    : colors.textField,
                child: Icon(
                  Icons.person_outline,
                  color: controller.showMyOrdersOnly.value
                      ? AppTheme.primaryGreen
                      : colors.subtext,
                ),
              ),
              title: Text(
                'my_orders_only'.tr,
                style: TextStyle(
                  color: colors.text,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                'my_orders_only_desc'.tr,
                style: TextStyle(color: colors.subtext),
              ),
              trailing: Radio<bool>(
                value: true,
                groupValue: controller.showMyOrdersOnly.value,
                onChanged: (_) => controller.toggleOrderVisibility(true),
                activeColor: AppTheme.primaryGreen,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSalesStatus(BuildContext context) {
    return Obx(() {
      final ready = controller.pendingCountReady.value;
      final count = controller.pendingCount.value;
      final syncing = controller.isSyncingOrders.value || controller.orderProgress != null;
      if (ready == null || syncing) {
        return ListTile(
          leading: const Icon(Icons.sync),
          title: Text((syncing ? 'sync_in_progress' : 'settings_live_reading').tr),
        );
      }
      if (!ready) {
        return ListTile(
          leading: const Icon(Icons.error_outline),
          title: Text('settings_live_unavailable'.tr),
          trailing: const Icon(Icons.refresh),
          onTap: controller.refreshPendingCount,
        );
      }
      if (count == 0) {
        return ListTile(
          leading: const Icon(Icons.cloud_done_outlined, color: AppTheme.primaryGreen),
          title: Text('settings_live_clear'.tr),
        );
      }
      return ListTile(
        leading: const Icon(Icons.cloud_upload_outlined),
        title: Text('settings_live_waiting'.trParams({'count': '$count'})),
        subtitle: Text('sync_pending_orders'.tr),
        trailing: const Icon(Icons.sync),
        onTap: () => controller.syncOrdersToLive(
          onReviewRecoveredSales: () {
            if (context.mounted) _reviewRecoveredSales(context, openSingleSale: true);
          },
        ),
      );
    });
  }

  Widget _buildSyncPreferencesCard(BuildContext context) {
    final colors = AppColors.of(context);
    return Container(
      decoration: BoxDecoration(
        color: colors.card,
        borderRadius: BorderRadius.circular(12.r),
      ),
      child: Column(
        children: [
          Obx(() {
            final count = controller.pendingCount.value;
            if (controller.pendingCountReady.value != true ||
                (count == 0 && !controller.isSyncingOrders.value && controller.orderProgress == null)) {
              return _buildSalesStatus(context);
            }
            final progress = controller.orderProgress;
            final isSyncing = controller.isSyncingOrders.value || progress != null;
            final fraction = progress == null || progress.total == 0
                ? null
                : progress.done / progress.total;
            return ListTile(
              onTap: (isSyncing || count == 0)
                  ? null
                  : () => controller.syncOrdersToLive(
                        onReviewRecoveredSales: () {
                          if (context.mounted) {
                            _reviewRecoveredSales(context, openSingleSale: true);
                          }
                        },
                      ),
              leading: CircleAvatar(
                backgroundColor: Colors.blue.withOpacity(0.1),
                child: isSyncing
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(
                        Icons.cloud_upload_outlined,
                        color: Colors.blue,
                      ),
              ),
              title: Text(
                'sync_pending_orders'.tr,
                style: TextStyle(color: colors.text),
              ),
              subtitle: progress == null
                  ? Text(
                      isSyncing
                          ? 'syncing_orders'.trParams({'count': '$count'})
                          : controller.uploadPaused && count > 0
                              ? controller.pausedUploadMessage(count)
                              : 'pending_orders_msg'.trParams({'count': '$count'}),
                      style: TextStyle(color: colors.subtext),
                    )
                  : Padding(
                      padding: const EdgeInsets.only(top: 6, bottom: 6),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            fraction == null
                                ? progress.stage.tr
                                : '${progress.stage.tr} · ${progress.done}/${progress.total} '
                                    '(${(fraction * 100).floor()}%)',
                            style: TextStyle(color: colors.subtext),
                          ),
                          const SizedBox(height: 6),
                          LinearProgressIndicator(
                            value: fraction,
                            color: Colors.blue,
                            minHeight: 5,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ],
                      ),
                    ),
            );
          }),
          Obx(() {
            final last = controller.lastSuccessfulLiveSync;
            final formats = MaterialLocalizations.of(context);
            final time = last == null
                ? 'settings_no_live_sync'.tr
                : '${formats.formatFullDate(last)} · ${formats.formatTimeOfDay(
                    TimeOfDay.fromDateTime(last),
                    alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
                  )}';
            return ListTile(
              leading: const CircleAvatar(
                backgroundColor: Colors.transparent,
                child: Icon(Icons.history_rounded),
              ),
              title: Text('settings_last_live_sync'.tr,
                  style: TextStyle(color: colors.text)),
              subtitle: Text(time, style: TextStyle(color: colors.subtext)),
            );
          }),
          if (DatabaseHelper.supportsRecovery)
            Obx(() {
              final count = controller.recoveredSalesCount.value;
              if (count == 0) return const SizedBox.shrink();
              return ListTile(
                leading: const Icon(Icons.fact_check_outlined),
                title: Text('settings_recovered_sales_need_review'.tr),
                subtitle: Text(
                  'settings_recovered_sales_sync_count'
                      .trParams({'count': '$count'}),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _reviewRecoveredSales(
                  context,
                  openSingleSale: true,
                ),
              );
            }),
          Obx(() {
            final issues = controller.syncIssues;
            if (issues.isEmpty) return const SizedBox.shrink();
            return ListTile(
              leading: const Icon(Icons.error_outline),
              title: Text('settings_sync_issues'.tr),
              subtitle: Text('settings_sync_issues_count'.trParams({'count': '${issues.length}'})),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showDialog<void>(
                context: context,
                builder: (dialogContext) => AlertDialog(
                  title: Text('settings_sync_issues'.tr),
                  content: SizedBox(
                    width: 440,
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final issue in issues)
                          ListTile(
                            title: Text(
                              [
                                'settings_order_reference'.trParams({'ref': issue.reference}),
                                if (issue.table.isNotEmpty) issue.table,
                              ].join(' · '),
                            ),
                            subtitle: Text(issue.localizedReason),
                            trailing: Text('settings_review_order'.tr),
                            onTap: () {
                              Navigator.of(dialogContext).pop();
                              controller.viewSyncIssue(issue);
                            },
                          ),
                      ],
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(dialogContext).pop(),
                      child: Text('close'.tr),
                    ),
                  ],
                ),
              ),
            );
          }),
          Divider(height: 1, color: colors.border),
          Obx(
            () => ListTile(
              onTap: controller.isMasterSyncing.value
                  ? null
                  : controller.performManualMasterSync,
              leading: CircleAvatar(
                backgroundColor: AppTheme.primaryGreen.withOpacity(0.1),
                child: controller.isMasterSyncing.value
                    ? CircularProgressIndicator(
                        strokeWidth: 2,
                        value: controller.masterSyncProgress.value > 0
                            ? controller.masterSyncProgress.value
                            : null,
                      )
                    : const Icon(
                        Icons.cloud_download_outlined,
                        color: AppTheme.primaryGreen,
                      ),
              ),
              title: Text(
                'manual_data_sync'.tr,
                style: TextStyle(color: colors.text),
              ),
              subtitle: Text(
                controller.isMasterSyncing.value
                    ? 'syncing'.tr
                    : 'download_data'.tr,
                style: TextStyle(color: colors.subtext),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showHostIpDialog(BuildContext context) async {
    final address = await _showHubInputDialog(
      context,
      title: 'main_cashier_ip'.tr,
      label: 'host_ip'.tr,
      initialValue: controller.hostIp.value ?? '',
      hint: '192.168.x.x',
      keyboardType: TextInputType.url,
      validate: (value) => value.isEmpty || SettingsController.isValidHostIp(value)
          ? null
          : 'settings_invalid_host_ip'.tr,
    );
    if (address != null && context.mounted) {
      await controller.setHostIp(address);
    }
  }

  Future<void> _showHostPortDialog(BuildContext context) async {
    final value = await _showHubInputDialog(
      context,
      title: 'hub_port'.tr,
      label: 'port'.tr,
      initialValue: controller.hostPort.value.toString(),
      hint: '8080',
      keyboardType: TextInputType.number,
      validate: (value) {
        final port = int.tryParse(value);
        return port != null && port >= 1 && port <= 65535
            ? null
            : 'settings_invalid_hub_port'.tr;
      },
    );
    if (value != null && context.mounted) {
      await controller.setHostPort(int.parse(value));
    }
  }

  Future<String?> _showHubInputDialog(
    BuildContext context, {
    required String title,
    required String label,
    required String initialValue,
    required String hint,
    required TextInputType keyboardType,
    required String? Function(String) validate,
  }) {
    final colors = AppColors.of(context);
    final form = GlobalKey<FormState>();
    var value = initialValue.trim();
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        scrollable: true,
        content: Form(
          key: form,
          child: TextFormField(
            initialValue: initialValue,
            keyboardType: keyboardType,
            onChanged: (text) => value = text.trim(),
            validator: (text) => validate(text?.trim() ?? ''),
            decoration: InputDecoration(
              hintText: hint,
              labelText: label,
              filled: true,
              fillColor: colors.textField,
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text('cancel'.tr),
          ),
          ElevatedButton(
            onPressed: () {
              if (form.currentState?.validate() == true) {
                Navigator.of(dialogContext).pop(value);
              }
            },
            child: Text('save'.tr),
          ),
        ],
      ),
    );
  }

  Widget _buildInfoTile(
    BuildContext context,
    IconData icon,
    String title,
    String value,
  ) {
    final colors = AppColors.of(context);
    return ListTile(
      leading: Icon(icon, color: colors.subtext),
      title: Text(title, style: TextStyle(color: colors.text)),
      subtitle: Text(value, style: TextStyle(color: colors.subtext)),
    );
  }

  Widget _buildAccountCard(BuildContext context) => _settingsCard(context, [
    _logoutTile('logout', Icons.logout, AppState.logout),
    if (!AppState.isCaptain && AppState.branchToken.isNotEmpty) ...[
      Divider(height: 1, color: AppColors.of(context).border),
      _logoutTile(
        'branch_logout',
        Icons.storefront_outlined,
        AppState.logoutBranch,
      ),
    ],
  ]);

  Widget _logoutTile(
    String label,
    IconData icon,
    Future<void> Function() logout,
  ) {
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: const Color(0xFFFEE2E2),
        child: Icon(icon, color: Colors.red),
      ),
      title: Text(label.tr, style: const TextStyle(color: Colors.red)),
      onTap: logout,
    );
  }
}
