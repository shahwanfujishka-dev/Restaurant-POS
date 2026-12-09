import 'dart:io';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../../helper/snackbar_helper.dart';
import '../../../../data/utils/AppState.dart';
import '../../../../theme/app_theme.dart';
import '../../controller/dashboard_controller.dart';
import '../../controller/printer_controller.dart';

class PrintersPage extends GetView<PrinterController> {
  const PrintersPage({super.key});

  @override
  Widget build(BuildContext context) {
    final dashboard = Get.find<DashboardController>();
    final colors = AppColors.of(context);
    return ColoredBox(
      color: colors.bg,
      child: LayoutBuilder(
        builder: (context, viewport) {
          final wide = viewport.maxWidth >= 800;
          return Obx(() {
            final stations = _stations(dashboard, controller);
            final receipt = controller.receiptPrinter.value;
            final fallback = controller.effectiveReceiptAssignment;
            final assigned = stations
                .where((station) => station.assignment != null)
                .length;
            final devices = controller.allPrinters;
            final offline = <(String, PrinterModel)>[];
            for (final station in stations) {
              final device = _assignedDevice(station.assignment);
              if (device != null && _online(controller, device) == false) {
                offline.add((station.name, device));
              }
            }
            final receiptDevice = _assignedDevice(receipt);
            if (receiptDevice != null &&
                _online(controller, receiptDevice) == false &&
                !offline.any(
                  (entry) => _deviceKey(entry.$2) == _deviceKey(receiptDevice),
                )) {
              offline.add(('receipt_printer'.tr, receiptDevice));
            }

            return SingleChildScrollView(
              key: const PageStorageKey('printer-settings'),
              padding: EdgeInsets.all(wide ? 28 : 16),
              child: Center(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _PageHeader(
                      title: 'printers'.tr,
                      subtitle: AppState.branchName,
                      actions: [
                        if (wide)
                          // _Action(
                          //   'printer_manual_ip'.tr,
                          //   icon: Icons.add,
                          //   onPressed: () =>
                          //       _addManualPrinter(context, controller),
                          // ),
                        _ScanAction(controller),
                      ],
                    ),
                    _BluetoothPermissionNotice(controller),
                    if (offline.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      for (final (name, device) in offline)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _Notice(
                            icon: Icons.print_disabled_outlined,
                            title: 'printer_offline_warning'.trParams({
                              'name': name,
                            }),
                            message: 'printer_offline_help'.tr,
                            action: _Action(
                              'printer_retry'.tr,
                              icon: Icons.sync,
                              onPressed: _busy(controller)
                                  ? null
                                  : () => _check(controller, device),
                            ),
                          ),
                        ),
                    ],
                    const SizedBox(height: 24),
                    _SectionHeading(
                      'printer_kitchen'.tr,
                      detail: 'printer_assigned_count'.trParams({
                        'count': '$assigned',
                        'total': '${stations.length}',
                      }),
                    ),
                    const SizedBox(height: 10),
                    if (stations.isEmpty)
                      _Panel(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: dashboard.isFetchingAllCategories.value
                              ? const LinearProgressIndicator()
                              : _Label('no_token_ids_msg'.tr, muted: true),
                        ),
                      )
                    else if (wide)
                      _Panel(
                        child: Column(
                          children: [
                            _StationColumns(
                              station: _Label(
                                'printer_station'.tr,
                                muted: true,
                              ),
                              device: _Label(
                                'printer_assigned_device'.tr,
                                muted: true,
                              ),
                              status: _Label(
                                'printer_connection'.tr,
                                muted: true,
                              ),
                              actions: Align(
                                alignment: AlignmentDirectional.centerEnd,
                                child: _Label(
                                  'printer_actions'.tr,
                                  muted: true,
                                ),
                              ),
                            ),
                            for (final station in stations) ...[
                              Divider(height: 1, color: colors.border),
                              _stationRow(context, station, wide: true),
                            ],
                          ],
                        ),
                      )
                    else
                      for (final station in stations)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _Panel(
                            child: _stationRow(context, station, wide: false),
                          ),
                        ),
                    const SizedBox(height: 22),
                    _SectionHeading('receipt_printer'.tr),
                    const SizedBox(height: 10),
                    _receiptCard(context, receipt, fallback),
                    // const SizedBox(height: 20),
                    // _SectionHeading(
                    //   'printer_devices_here'.tr,
                    //   detail: controller.currentWifiName.value.replaceAll(
                    //     '"',
                    //     '',
                    //   ),
                    // ),
                    // const SizedBox(height: 8),
                    // Wrap(
                    //   spacing: 8,
                    //   runSpacing: 8,
                    //   children: [
                    //     for (final type in _transports)
                    //       _Tag(
                    //         '${type.tr} · ${devices.where((device) => device.type == type).length}',
                    //         icon: _transportIcon(type),
                    //       ),
                    //     if (!wide)
                    //       _Action(
                    //         'printer_manual_ip'.tr,
                    //         icon: Icons.add,
                    //         onPressed: () =>
                    //             _addManualPrinter(context, controller),
                    //       ),
                    //   ],
                    // ),
                    // if (Platform.isAndroid &&
                    //     controller.isBluetoothPermissionGranted.value) ...[
                    //   const SizedBox(height: 12),
                    //   Align(
                    //     alignment: AlignmentDirectional.centerStart,
                    //     child: _Action(
                    //       'printer_bluetooth_settings'.tr,
                    //       icon: Icons.bluetooth,
                    //       onPressed: controller.openBluetoothSettings,
                    //     ),
                    //   ),
                    //   if (controller.bluetoothPrinters.isEmpty &&
                    //       !controller.scanningBluetooth.value) ...[
                    //     const SizedBox(height: 8),
                    //     _Label('printer_bluetooth_pair_help'.tr, muted: true),
                    //   ],
                    // ],
                    // for (final device in controller.bluetoothPrinters)
                    //   Padding(
                    //     padding: const EdgeInsets.only(top: 8),
                    //     child: _DeviceInfo(device),
                    //   ),
                  ],
                ),
              ),
            );
          });
        },
      ),
    );
  }

  Widget _stationRow(
    BuildContext context,
    _Station station, {
    required bool wide,
  }) {
    final device = _assignedDevice(station.assignment);
    final online = device == null ? null : _online(controller, device);
    final identity = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Label(station.name, size: 17, strong: true),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            _Tag(_token(station.id)),
            _Tag(
              (device == null ? 'printer_unassigned' : 'printer_assigned').tr,
            ),
          ],
        ),
      ],
    );
    final deviceInfo = device == null
        ? _Label('printer_no_selection'.tr, muted: true)
        : _DeviceInfo(device);
    final status = device == null
        ? const _Label('—', muted: true)
        : _Connection(online);
    final actions = Wrap(
      alignment: wide ? WrapAlignment.end : WrapAlignment.start,
      spacing: 8,
      runSpacing: 6,
      children: [
        if (device != null)
          _Action(
            (online == false ? 'printer_retry' : 'printer_test').tr,
            icon: online == false ? Icons.sync : Icons.print_outlined,
            onPressed: _busy(controller)
                ? null
                : () => online == false
                      ? _check(controller, device)
                      : _test(controller, device),
          ),
        _Action(
          (device == null ? 'printer_assign' : 'change').tr,
          icon: device == null ? Icons.add : null,
          primary: device == null,
          onPressed: () => _openPicker(context, controller, station: station),
        ),
      ],
    );
    if (wide) {
      return _StationColumns(
        station: identity,
        device: deviceInfo,
        status: status,
        actions: actions,
      );
    }
    return Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          identity,
          const SizedBox(height: 12),
          deviceInfo,
          if (device != null) ...[const SizedBox(height: 6), status],
          const SizedBox(height: 12),
          actions,
        ],
      ),
    );
  }

  Widget _receiptCard(
    BuildContext context,
    TokenPrinterAssignment? explicit,
    TokenPrinterAssignment? effective,
  ) {
    final device = _assignedDevice(effective);
    return _Panel(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: _PageHeader(
          title: explicit == null || device == null
              ? 'receipt_printer_not_set'.tr
              : _deviceName(device),
          titleSize: 16,
          subtitle: explicit != null && device != null
              ? _deviceDetail(device)
              : (device == null
                        ? 'printer_no_receipt_fallback'
                        : 'printer_receipt_fallback')
                    .tr,
          detail: device == null
              ? null
              : Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (explicit == null) ...[
                      _Tag('printer_fallback'.tr),
                      _Label(_deviceName(device), muted: true),
                    ],
                    _Connection(_online(controller, device)),
                  ],
                ),
          actions: [
            if (device != null)
              _Action(
                'printer_test'.tr,
                icon: Icons.print_outlined,
                onPressed: _busy(controller)
                    ? null
                    : () => _test(controller, device),
              ),
            _Action(
              'choose_printer'.tr,
              onPressed: () => _openPicker(context, controller),
            ),
          ],
        ),
      ),
    );
  }
}

const _transports = ['wifi', 'bluetooth', 'windows'];

typedef _DeviceKey = (String, String);

class _Station {
  const _Station(this.id, this.name, this.assignment);

  final int id;
  final String name;
  final TokenPrinterAssignment? assignment;
}

List<_Station> _stations(
  DashboardController dashboard,
  PrinterController controller,
) {
  final categories = <int, Set<String>>{};
  for (final category in dashboard.allCategoriesForPrinters) {
    if (category.tokenPrinterId <= 0) continue;
    final names = categories.putIfAbsent(category.tokenPrinterId, () => {});
    if (category.name.trim().isNotEmpty) names.add(category.name.trim());
  }
  final assignments = {
    for (final assignment in controller.tokenPrinterAssignments)
      if (assignment.printerAddress.value.isNotEmpty)
        assignment.tokenPrinterId: assignment,
  };
  final ids = {...categories.keys, ...assignments.keys}.toList()..sort();
  return [
    for (final id in ids)
      _Station(id, switch (categories[id]) {
        final names? when names.length == 1 => names.single,
        _ => 'printer_station_fallback'.trParams({'id': '$id'}),
      }, assignments[id]),
  ];
}

String _token(int id) =>
    'printer_token_badge'.trParams({'id': '$id'.padLeft(2, '0')});
String _deviceName(PrinterModel device) =>
    device.name.trim().isEmpty ? device.address : device.name;
String _deviceDetail(PrinterModel device) => device.type == 'windows'
    ? device.type.tr
    : '${device.type.tr} · ${device.address}';
_DeviceKey _deviceKey(PrinterModel device) => (device.type, device.address);
bool? _online(PrinterController controller, PrinterModel device) =>
    controller.printerConnections[_deviceKey(device)];
bool _busy(PrinterController controller) =>
    controller.isCheckingConnection.value || controller.printingTest.value;

PrinterModel? _assignedDevice(TokenPrinterAssignment? assignment) {
  if (assignment == null || assignment.printerAddress.value.isEmpty) {
    return null;
  }
  return PrinterModel(
    name: assignment.printerName.value,
    address: assignment.printerAddress.value,
    type: assignment.printerType.value,
  );
}

IconData _transportIcon(String type) => switch (type) {
  'bluetooth' => Icons.bluetooth,
  'windows' => Icons.desktop_windows_outlined,
  _ => Icons.wifi,
};

Future<void> _check(PrinterController controller, PrinterModel device) async {
  if (_busy(controller)) return;
  final connected = await controller.checkPrinterConnection(device);
  final reason = device.type == 'bluetooth'
      ? controller.bluetoothConnectionError
      : null;
  showSafeSnackbar(
    (connected ? 'connected_status' : 'offline').tr,
    connected ? _deviceName(device) : reason ?? 'printer_offline_help'.tr,
  );
}

Future<void> _test(PrinterController controller, PrinterModel device) async {
  if (_busy(controller)) return;
  try {
    final result = await controller.printTestPage(device);
    showSafeSnackbar(
      (result.ok ? 'printer_test' : 'error').tr,
      result.ok
          ? 'printer_test_sent'.trParams({'name': _deviceName(device)})
          : result.error,
    );
  } catch (_) {
    showSafeSnackbar('error'.tr, 'printer_operation_failed'.tr);
  }
}

Future<PrinterModel?> _addManualPrinter(
  BuildContext context,
  PrinterController controller,
) async {
  final address = await showDialog<String>(
    context: context,
    builder: (_) => const _ManualAddressDialog(),
  );
  if (address == null) return null;
  controller.addManualWifiPrinter(address);
  return controller.selectedWifiPrinter.value;
}

Future<void> _openPicker(
  BuildContext context,
  PrinterController controller, {
  _Station? station,
}) async {
  if (MediaQuery.sizeOf(context).width < 720) {
    await Navigator.of(context, rootNavigator: true).push<void>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) =>
            _PrinterPicker(controller, station: station, fullscreen: true),
      ),
    );
  } else {
    await showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        clipBehavior: Clip.antiAlias,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: AppColors.of(context).border),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760, maxHeight: 850),
          child: _PrinterPicker(
            controller,
            station: station,
            fullscreen: false,
          ),
        ),
      ),
    );
  }
}

class _PrinterPicker extends StatefulWidget {
  const _PrinterPicker(
    this.controller, {
    required this.station,
    required this.fullscreen,
  });

  final PrinterController controller;
  final _Station? station;
  final bool fullscreen;

  @override
  State<_PrinterPicker> createState() => _PrinterPickerState();
}

class _PrinterPickerState extends State<_PrinterPicker> {
  PrinterModel? _selected;
  String? _filter;
  bool _saving = false;

  PrinterController get controller => widget.controller;
  int? get tokenId => widget.station?.id;
  String get targetName => widget.station?.name ?? 'receipt_printer'.tr;

  TokenPrinterAssignment? get _current => tokenId == null
      ? controller.receiptPrinter.value
      : controller.tokenPrinterAssignments.firstWhereOrNull(
          (assignment) => assignment.tokenPrinterId == tokenId,
        );

  Future<void> _save(PrinterModel device) async {
    if (_saving || _busy(controller)) return;
    setState(() => _saving = true);
    try {
      final id = tokenId;
      final ({bool saved, String message}) result;
      if (id == null) {
        result = await controller.setReceiptPrinter(device);
      } else {
        final assignment = await controller.updateTokenPrinter(id, device);
        result = (saved: assignment.saved, message: assignment.message);
      }
      if (!mounted) return;
      if (result.saved) Navigator.of(context).pop();
      showSafeSnackbar(
        (result.saved ? 'saved' : 'not_saved').tr,
        result.message,
      );
    } catch (_) {
      if (mounted) {
        showSafeSnackbar('not_saved'.tr, 'printer_operation_failed'.tr);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _unassign() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('printer_unassign'.tr),
        content: Text(
          'printer_unassign_confirm'.trParams({'name': targetName}),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text('cancel'.tr),
          ),
          _Action(
            'printer_unassign'.tr,
            onPressed: () => Navigator.of(context).pop(true),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true || _saving || _busy(controller)) return;
    setState(() => _saving = true);
    try {
      final id = tokenId;
      if (id == null) {
        await controller.clearReceiptPrinter();
      } else {
        await controller.removeTokenPrinterAssignment(id);
      }
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) showSafeSnackbar('error'.tr, 'printer_operation_failed'.tr);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final padding = widget.fullscreen ? 16.0 : 22.0;
    return Obx(() {
      final current = _assignedDevice(_current);
      final discovery = controller.allPrinters;
      final dashboard = Get.find<DashboardController>();
      final stations = _stations(dashboard, controller);
      final knownDevices = [
        ...discovery,
        ...stations.map((station) => _assignedDevice(station.assignment)),
        current,
        _selected,
      ];
      final devices = {
        for (final device in knownDevices.nonNulls) _deviceKey(device): device,
      }.values.toList();
      final visible = devices
          .where((device) => _filter == null || device.type == _filter)
          .toList();
      final selected = _selected;
      final busy = _saving || _busy(controller);
      final unchanged =
          selected != null &&
          current != null &&
          _deviceKey(selected) == _deviceKey(current);
      final close = busy ? null : () => Navigator.of(context).pop();

      return PopScope(
        canPop: !busy,
        child: Scaffold(
          backgroundColor: colors.bg,
          appBar: AppBar(
            automaticallyImplyLeading: false,
            backgroundColor: colors.bg,
            foregroundColor: colors.text,
            centerTitle: widget.fullscreen,
            title: _Label(
              (current != null ? 'printer_change' : 'printer_assign').tr,
              size: 20,
              strong: true,
            ),
            leading: widget.fullscreen
                ? IconButton(
                    onPressed: close,
                    tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                    icon: const BackButtonIcon(),
                  )
                : null,
            actions: [
              IconButton(
                onPressed: close,
                tooltip: 'cancel'.tr,
                icon: const Icon(Icons.close),
              ),
              const SizedBox(width: 6),
            ],
          ),
          body: SafeArea(
            top: false,
            child: Column(
              children: [
                Expanded(
                  child: ListView(
                    padding: EdgeInsets.all(padding),
                    children: [
                      _Panel(
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: _PageHeader(
                            title: targetName,
                            titleSize: 17,
                            subtitle: current == null
                                ? 'printer_no_selection'.tr
                                : '${'printer_current'.tr} · ${_deviceName(current)}',
                            detail: tokenId == null
                                ? null
                                : _Tag(_token(tokenId!)),
                            actions: [
                              if (current != null)
                                _Connection(_online(controller, current)),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      _PageHeader(
                        title: 'printer_pick_device'.tr,
                        titleSize: 17,
                        subtitle: 'printer_device_count'.trParams({
                          'count': '${devices.length}',
                        }),
                        actions: [
                          _ScanAction(controller, primary: false),
                          if (Platform.isAndroid &&
                              controller.isBluetoothPermissionGranted.value)
                            _Action(
                              'printer_bluetooth_settings'.tr,
                              icon: Icons.bluetooth,
                              onPressed: controller.openBluetoothSettings,
                            ),
                        ],
                      ),
                      _BluetoothPermissionNotice(controller),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          _filterChip(null, devices.length),
                          for (final type in _transports)
                            _filterChip(
                              type,
                              devices
                                  .where((device) => device.type == type)
                                  .length,
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (visible.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 20),
                          child: _Label(
                            (devices.isEmpty
                                    ? 'printer_no_devices'
                                    : 'printer_filter_empty')
                                .tr,
                            muted: true,
                          ),
                        ),
                      for (final device in visible)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _DeviceChoice(
                            key: ValueKey(_deviceKey(device)),
                            device: device,
                            online: _online(controller, device),
                            selected:
                                selected != null &&
                                _deviceKey(device) == _deviceKey(selected),
                            note: _deviceNote(device, current, stations),
                            onPressed: busy
                                ? null
                                : () => setState(() => _selected = device),
                          ),
                        ),
                      // _Action(
                      //   'printer_manual_ip'.tr,
                      //   icon: Icons.add,
                      //   onPressed: busy
                      //       ? null
                      //       : () async {
                      //           final device = await _addManualPrinter(
                      //             context,
                      //             controller,
                      //           );
                      //           if (!mounted || device == null) return;
                      //           setState(() {
                      //             _filter = 'wifi';
                      //             _selected = device;
                      //           });
                      //         },
                      // ),
                    ],
                  ),
                ),
                Container(
                  decoration: BoxDecoration(
                    color: colors.card,
                    border: Border(top: BorderSide(color: colors.border)),
                  ),
                  padding: EdgeInsets.symmetric(
                    horizontal: padding,
                    vertical: 10,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _PageHeader(
                        title: selected == null
                            ? 'printer_pick_prompt'.tr
                            : _deviceName(selected),
                        titleSize: 15,
                        subtitle: selected == null
                            ? ''
                            : 'printer_save_hint'.tr,
                        actions: [
                          if (selected != null)
                            _Action(
                              'printer_test'.tr,
                              icon: Icons.print_outlined,
                              onPressed: busy
                                  ? null
                                  : () => _test(controller, selected),
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          if (current != null)
                            _Action(
                              'printer_unassign'.tr,
                              icon: Icons.link_off,
                              onPressed: busy ? null : _unassign,
                            ),
                          _Action(
                            'printer_assign'.tr,
                            icon: _saving ? null : Icons.check,
                            primary: true,
                            onPressed: selected == null || unchanged || busy
                                ? null
                                : () => _save(selected),
                          ),
                        ],
                      ),
                      if (_saving || controller.printingTest.value)
                        const LinearProgressIndicator(),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    });
  }

  Widget _filterChip(String? type, int count) => ChoiceChip(
    showCheckmark: false,
    // color: WidgetStatePropertyAll(AppTheme.white),
    label: Text('${(type ?? 'printer_all').tr} · $count'),
    selected: type == _filter,
    onSelected: (_) => setState(() => _filter = type),
  );

  bool _matchesAssignment(
    TokenPrinterAssignment? assignment,
    PrinterModel device,
  ) {
    final assigned = _assignedDevice(assignment);
    return assigned != null && _deviceKey(assigned) == _deviceKey(device);
  }

  String? _deviceNote(
    PrinterModel device,
    PrinterModel? current,
    List<_Station> stations,
  ) {
    if (current != null && _deviceKey(current) == _deviceKey(device)) {
      return 'printer_current'.tr;
    }
    final shared = [
      for (final station in stations)
        if (station.id != tokenId &&
            _matchesAssignment(station.assignment, device))
          station.name,
    ];
    return shared.isEmpty
        ? null
        : 'printer_used_by'.trParams({'stations': shared.join(', ')});
  }
}

class _ManualAddressDialog extends StatefulWidget {
  const _ManualAddressDialog();

  @override
  State<_ManualAddressDialog> createState() => _ManualAddressDialogState();
}

class _ManualAddressDialogState extends State<_ManualAddressDialog> {
  final _form = GlobalKey<FormState>();
  final _address = TextEditingController();

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  void _submit() {
    if (_form.currentState!.validate()) {
      Navigator.of(context).pop(_address.text.trim());
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('printer_manual_ip'.tr),
      scrollable: true,
      content: Form(
        key: _form,
        child: TextFormField(
          controller: _address,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          textInputAction: TextInputAction.done,
          onFieldSubmitted: (_) => _submit(),
          decoration: const InputDecoration(hintText: '192.168.1.50'),
          validator: (value) =>
              InternetAddress.tryParse(value?.trim() ?? '')?.type ==
                  InternetAddressType.IPv4
              ? null
              : 'printer_invalid_ip'.tr,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text('cancel'.tr),
        ),
        _Action('add'.tr, primary: true, onPressed: _submit),
      ],
    );
  }
}

class _BluetoothPermissionNotice extends StatelessWidget {
  const _BluetoothPermissionNotice(this.controller);

  final PrinterController controller;

  @override
  Widget build(BuildContext context) => Obx(() {
    if (controller.isBluetoothPermissionGranted.value) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: _Notice(
        icon: Icons.bluetooth_disabled,
        title: 'permissions_required'.tr,
        message: 'bt_permission_desc'.tr,
        action: _Action(
          (controller.bluetoothPermissionBlocked.value
                  ? 'printer_open_app_settings'
                  : 'grant_permissions')
              .tr,
          onPressed: controller.requestingBluetoothPermission.value
              ? null
              : controller.requestBluetoothPermissions,
        ),
      ),
    );
  });
}

class _ScanAction extends StatelessWidget {
  const _ScanAction(this.controller, {this.primary = true});

  final PrinterController controller;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final scanning =
          controller.scanningDevices.value ||
          controller.scanningWifi.value ||
          controller.scanningBluetooth.value;
      return _Action(
        (scanning ? 'printer_scanning' : 'printer_scan').tr,
        icon: scanning ? null : Icons.sync,
        progress: scanning,
        primary: primary,
        onPressed: scanning ? null : controller.scanDevices,
      );
    });
  }
}

class _DeviceChoice extends StatelessWidget {
  const _DeviceChoice({
    super.key,
    required this.device,
    required this.online,
    required this.selected,
    required this.note,
    required this.onPressed,
  });

  final PrinterModel device;
  final bool? online;
  final bool selected;
  final String? note;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final accent = _accent(context);
    final duration = _motion(context);
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
    );
    return Semantics(
      selected: selected,
      button: true,
      child: AnimatedContainer(
        duration: duration,
        decoration: ShapeDecoration(
          color: selected
              ? Color.alphaBlend(accent.withValues(alpha: .14), colors.card)
              : colors.card,
          shape: shape.copyWith(
            side: BorderSide(color: selected ? accent : colors.border),
          ),
        ),
        child: Material(
          color: Colors.transparent,
          shape: shape,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _DeviceInfo(device),
                        const SizedBox(height: 5),
                        Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            _Connection(online),
                            if (note != null)
                              _Label(note!, size: 12, muted: true),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  AnimatedSwitcher(
                    duration: duration,
                    child: Icon(
                      selected
                          ? Icons.check_circle
                          : Icons.radio_button_unchecked,
                      key: ValueKey(selected),
                      color: selected ? accent : colors.subtext,
                      size: 22,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StationColumns extends StatelessWidget {
  const _StationColumns({
    required this.station,
    required this.device,
    required this.status,
    required this.actions,
  });

  final Widget station;
  final Widget device;
  final Widget status;
  final Widget actions;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: [
          Expanded(flex: 3, child: station),
          const SizedBox(width: 12),
          Expanded(flex: 4, child: device),
          const SizedBox(width: 12),
          Expanded(flex: 2, child: status),
          const SizedBox(width: 12),
          Expanded(flex: 4, child: actions),
        ],
      ),
    );
  }
}

class _DeviceInfo extends StatelessWidget {
  const _DeviceInfo(this.device);

  final PrinterModel device;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Label(_deviceName(device), strong: true),
        const SizedBox(height: 4),
        Row(
          children: [
            Icon(
              _transportIcon(device.type),
              color: AppColors.of(context).subtext,
              size: 14,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: _Label(_deviceDetail(device), size: 12, muted: true),
            ),
          ],
        ),
      ],
    );
  }
}

class _PageHeader extends StatelessWidget {
  const _PageHeader({
    required this.title,
    this.subtitle = '',
    this.titleSize = 28,
    this.detail,
    required this.actions,
  });

  final String title;
  final String subtitle;
  final double titleSize;
  final Widget? detail;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final heading = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Label(title, size: titleSize, strong: true),
            if (subtitle.trim().isNotEmpty) ...[
              const SizedBox(height: 4),
              _Label(subtitle, size: 13, muted: true),
            ],
            if (detail != null) ...[const SizedBox(height: 6), detail!],
          ],
        );
        if (actions.isEmpty) return heading;
        final buttons = Wrap(spacing: 8, runSpacing: 6, children: actions);
        if (constraints.maxWidth < 340 ||
            MediaQuery.textScalerOf(context).scale(14) > 19) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [heading, const SizedBox(height: 8), buttons],
          );
        }
        return Row(
          children: [
            Expanded(child: heading),
            const SizedBox(width: 12),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth * .52),
              child: buttons,
            ),
          ],
        );
      },
    );
  }
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading(this.title, {this.detail = ''});

  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 10,
      runSpacing: 4,
      children: [
        Semantics(header: true, child: _Label(title, size: 18, strong: true)),
        if (detail.trim().isNotEmpty) _Label(detail, size: 12, muted: true),
      ],
    );
  }
}

class _Connection extends StatelessWidget {
  const _Connection(this.online);

  final bool? online;

  @override
  Widget build(BuildContext context) {
    final color = switch (online) {
      true => _accent(context),
      false => _warning(context),
      null => AppColors.of(context).subtext,
    };
    final label = switch (online) {
      true => 'online',
      false => 'offline',
      null => 'printer_unchecked',
    };
    return AnimatedSwitcher(
      duration: _motion(context),
      child: Wrap(
        key: ValueKey(online),
        spacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Icon(Icons.circle, size: 6, color: color),
          _Label(label.tr, size: 12, color: color),
        ],
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({
    required this.icon,
    required this.title,
    required this.message,
    required this.action,
  });

  final IconData icon;
  final String title;
  final String message;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    final warning = _warning(context);
    return _Panel(
      fill: Color.alphaBlend(
        warning.withValues(alpha: .12),
        AppColors.of(context).bg,
      ),
      border: warning.withValues(alpha: .45),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Icon(icon, size: 18, color: warning),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _PageHeader(
                title: title,
                titleSize: 15,
                subtitle: message,
                actions: [action],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.child, this.fill, this.border});

  final Widget child;
  final Color? fill;
  final Color? border;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: fill ?? colors.card,
        border: Border.all(color: border ?? colors.border),
        borderRadius: BorderRadius.circular(12),
      ),
      child: child,
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag(this.label, {this.icon});

  final String label;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.textField,
        border: Border.all(color: colors.border),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Wrap(
          spacing: 5,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (icon != null) Icon(icon, color: colors.subtext, size: 13),
            _Label(label, size: 11, muted: true, strong: true),
          ],
        ),
      ),
    );
  }
}

class _Action extends StatelessWidget {
  const _Action(
    this.label, {
    this.icon,
    this.primary = false,
    this.progress = false,
    required this.onPressed,
  });

  final String label;
  final IconData? icon;
  final bool primary;
  final bool progress;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final accent = _accent(context);
    final style = FilledButton.styleFrom(
      minimumSize: const Size(0, 44),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      side: primary ? null : BorderSide(color: colors.border),
      backgroundColor: primary ? accent : colors.textField,
      foregroundColor: primary
          ? (colors.isDark ? const Color(0xFF102A22) : Colors.white)
          : colors.text,
    );
    final leading = progress
        ? const SizedBox.square(
            dimension: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : icon == null
        ? null
        : Icon(icon, size: 16);
    if (leading == null) {
      return FilledButton(
        onPressed: onPressed,
        style: style,
        child: Text(label),
      );
    }
    return FilledButton.icon(
      onPressed: onPressed,
      style: style,
      icon: leading,
      label: Text(label),
    );
  }
}

class _Label extends StatelessWidget {
  const _Label(
    this.text, {
    this.size = 14,
    this.muted = false,
    this.strong = false,
    this.color,
  });

  final String text;
  final double size;
  final bool muted;
  final bool strong;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Text(
      text,
      style: TextStyle(
        color: color ?? (muted ? colors.subtext : colors.text),
        fontSize: size,
        fontWeight: strong ? FontWeight.w600 : null,
      ),
    );
  }
}

Color _accent(BuildContext context) => AppColors.of(context).isDark
    ? const Color(0xFF8BDABC)
    : const Color(0xFF176747);
Color _warning(BuildContext context) => AppColors.of(context).isDark
    ? const Color(0xFFF0C17D)
    : const Color(0xFF81510D);
Duration _motion(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context)
    ? Duration.zero
    : const Duration(milliseconds: 180);
