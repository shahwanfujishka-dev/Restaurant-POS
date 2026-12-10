import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:collection/collection.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:get/get_core/src/get_main.dart';
import 'package:get/get_instance/src/extension_instance.dart';
import 'package:get/get_navigation/src/extension_navigation.dart';
import 'package:get/get_navigation/src/root/parse_route.dart';
import 'package:get/get_rx/src/rx_types/rx_types.dart';
import 'package:get/get_state_manager/src/simple/get_controllers.dart';
import 'package:get_storage/get_storage.dart';
import 'package:intl/intl.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:print_bluetooth_thermal/print_bluetooth_thermal.dart';
import 'package:restaurant_pos/helper/snackbar_helper.dart';
import 'package:windows_printer/windows_printer.dart';
import '../../../data/Device_Roles/device_roles.dart';
import '../../../data/models/order_model.dart';
import '../../../data/services/database_helper.dart';
import '../../../data/services/local_hub_client.dart';
import '../../../data/services/local_hub_order_service.dart';
import '../../../data/utils/AppState.dart';
import '../views/dashoard/models/dashboard_models.dart';
import 'dashboard_controller.dart';

/// A print job that failed (or could not be routed) for an order.
class PrintIssue {
  final String kind; // 'KOT' | 'RECEIPT'
  final String target; // printer name, or item names if unrouted
  final String message;
  final DateTime at;
  final String? type;
  final String? address;
  final List<int>? bytes;
  final bool savedReceipt;

  PrintIssue({
    required this.kind,
    required this.target,
    required this.message,
    required this.at,
    this.type,
    this.address,
    this.bytes,
    this.savedReceipt = false,
  });

  bool get canRetry =>
      (bytes?.isNotEmpty ?? false) &&
      (savedReceipt || (address != null && type != null));
}

/// One line to be drawn into an Arabic-capable raster strip.
class _L {
  final String left, right;
  final bool bold, center, rule;
  final double size;
  final double leftFrac;
  final List<_Cell>? cells;

  const _L(
      this.left, {
        this.right = '',
        this.bold = false,
        this.center = false,
        this.rule = false,
        this.size = 24,
        this.leftFrac = 0.65,
        this.cells,
      });

  const _L.hr() : this('', rule: true);

  String get cacheKey =>
      '$left|$right|$bold|$center|$rule|$size|$leftFrac|'
          '${cells?.map((c) => '${c.text}:${c.width}:${c.align.index}').join(';')}';
}

class PrinterModel {
  String name;
  final String address;
  final String type;
  final dynamic device;
  final bool isLikelyPrinter;

  PrinterModel({
    required this.name,
    required this.address,
    required this.type,
    this.device,
    this.isLikelyPrinter = false,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
          other is PrinterModel &&
              runtimeType == other.runtimeType &&
              address == other.address;

  @override
  int get hashCode => address.hashCode;
}

class TokenPrinterAssignment {
  final int tokenPrinterId;
  final RxString printerAddress = "".obs;
  final RxString printerName = "".obs;
  final RxString printerType = "".obs;
  final RxString lastSeen = "".obs;
  final RxBool isOnline = true.obs;

  TokenPrinterAssignment({
    required this.tokenPrinterId,
    String address = "",
    String name = "",
    String type = "",
  }) {
    printerAddress.value = address;
    printerName.value = name;
    printerType.value = type;
  }
}

class PrinterController extends GetxController with WidgetsBindingObserver {
  // ──────────────────────────────────────────────────────────────────────
  // State
  // ──────────────────────────────────────────────────────────────────────
  var bluetoothPrinters = <PrinterModel>[].obs;
  var wifiPrinters = <PrinterModel>[].obs;
  final _manualWifiPrinters = <String, PrinterModel>{};
  var windowsPrinters = <PrinterModel>[].obs;

  List<PrinterModel> get allPrinters {
    final printers = <PrinterModel>[
      ...bluetoothPrinters,
      ...wifiPrinters,
      ...windowsPrinters,
    ];
    final uniquePrinters = <String, PrinterModel>{};
    for (final printer in printers) {
      uniquePrinters[printer.address] = printer;
    }
    return uniquePrinters.values.toList();
  }

  var scanningBluetooth = false.obs;
  var scanningWifi = false.obs;
  var showOnlyPrinters = false.obs;
  var currentWifiName = "".obs;
  var selectedBluetoothPrinter = Rxn<PrinterModel>();
  var selectedPrinter = Rxn<PrinterModel>();
  var selectedWifiPrinter = Rxn<PrinterModel>();
  var isCheckingConnection = false.obs;
  var isBluetoothPermissionGranted = true.obs;
  final bluetoothPermissionBlocked = false.obs;
  final requestingBluetoothPermission = false.obs;
  bool _refreshBluetoothOnResume = false;
  static const _bluetoothSettings = MethodChannel('restaurant_pos/bluetooth');
  var tokenPrinterAssignments = <TokenPrinterAssignment>[].obs;
  final receiptPrinter = Rxn<TokenPrinterAssignment>();
  final scanningDevices = false.obs;
  final printingTest = false.obs;
  final printerConnections = <(String, String), bool>{}.obs;

  /// orderId -> print problems (drives the red "Not printed" badge).
  final printIssues = <String, List<PrintIssue>>{}.obs;
  final isRetryingPrint = false.obs;
  final _receiptJobsInFlight = <String>{};
  late final _savedReceiptJobs = _loadUnconfirmedReceiptJobs();

  final NetworkInfo _networkInfo = NetworkInfo();

  List<PrinterModel> get filteredBluetoothDevices {
    if (!showOnlyPrinters.value) return bluetoothPrinters;
    return bluetoothPrinters.where((d) => d.isLikelyPrinter).toList();
  }

  String? _btConnectedAddress;
  String _btError = "";
  String? get bluetoothConnectionError => _btError.isEmpty ? null : _btError;

  /// old address -> healed address (when a printer's id changed).
  final Map<String, String> _btAlias = {};

  String _resolveBluetoothAddress(String address) =>
      _btAlias[address.toUpperCase()] ?? address;

  String _bluetoothAddressKey(String address) =>
      _resolveBluetoothAddress(address).toUpperCase();

  /// Upper-case addresses discovered by a scan this app session.
  /// macOS/iOS can only connect to printers discovered in the current session.
  final Set<String> _btSeen = {};
  Future<List<BluetoothInfo>>? _bluetoothDiscovery;

  static const _macPrinter = MethodChannel('restaurant_pos/macos_printer');
  static const _androidPrinter = MethodChannel('restaurant_pos/android_printer');

  Future<List<BluetoothInfo>> _discoverBluetoothPrinters() =>
      _bluetoothDiscovery ??= _scanBluetooth()
          .whenComplete(() => _bluetoothDiscovery = null);

  Future<List<BluetoothInfo>> _scanBluetooth() async {
    if (!Platform.isMacOS) return PrintBluetoothThermal.pairedBluetooths;
    final devices = await _macPrinter.invokeListMethod<Map>('pairedbluetooths') ?? [];
    return [
      for (final device in devices)
        BluetoothInfo(name: device['name'] as String, macAdress: device['id'] as String),
    ];
  }

  Future<bool> _bluetoothConnected() async {
    if (Platform.isAndroid) {
      return await _androidPrinter.invokeMethod<bool>('connectionstatus') ?? false;
    }
    if (Platform.isMacOS) {
      return await _macPrinter.invokeMethod<bool>('connectionstatus') ?? false;
    }
    return PrintBluetoothThermal.connectionStatus;
  }

  Future<void> _disconnectBluetooth() async {
    if (Platform.isAndroid) {
      await _androidPrinter.invokeMethod<bool>('disconnect');
    } else if (Platform.isMacOS) {
      await _macPrinter.invokeMethod<bool>('disconnect');
    } else {
      await PrintBluetoothThermal.disconnect;
    }
  }

  Future<bool> _connectBluetooth(String address) async {
    if (Platform.isAndroid) {
      return await _androidPrinter.invokeMethod<bool>('connect', address) ?? false;
    }
    if (!Platform.isMacOS) {
      return PrintBluetoothThermal.connect(macPrinterAddress: address);
    }
    try {
      return await _macPrinter.invokeMethod<bool>('connect', address) ?? false;
    } on PlatformException catch (error) {
      debugPrint('Bluetooth connect [${error.code}]: ${error.message}'
          '${error.details == null ? '' : ' (${error.details})'}');
      if (error.code == 'permission_denied' || error.code == 'bluetooth_off') rethrow;
      _btError = error.message ?? 'The Mac could not connect to the printer.';
      return false;
    }
  }

  /// KOT de-duplication (must live on the class, not inside printKOT).
  final Map<String, DateTime> _lastKotPrint = {};

  /// Serialises every Bluetooth job so two never interleave on the single
  /// connection.
  Future<void> _btChain = Future.value();

  // Paper width. 80mm = 48 cols (default), 58mm = 32 cols.
  // Set DB setting 'receipt_paper_width' to '58' for 58mm printers.
  PaperSize _paperSize = PaperSize.mm80;
  int _cols = 48;
  String get _hr => '-' * _cols;
  String get _dbl => '=' * _cols;

  // Printable width in dots. 80mm = 576 (use 512 if your model is narrower).
  int get _dots => _paperSize == PaperSize.mm58 ? 384 : 576;

  // Leave clearance between the printed footer and the cutter.
  static const int _cutFeedLines = 5;

  // ──────────────────────────────────────────────────────────────────────
  // Arabic support
  // ──────────────────────────────────────────────────────────────────────
  final _arabicRe = RegExp(
    r'[\u0600-\u06FF\u0750-\u077F\uFB50-\uFDFF\uFE70-\uFEFF]',
  );
  bool _hasArabic(String s) => _arabicRe.hasMatch(s);
  /// Use Flutter text shaping for characters outside printable ASCII.
  bool _needsRaster(String s) => s.runes.any((r) => r < 0x20 || r > 0x7E);

  /// Rendered strips, so the same product name is drawn only once.
  final Map<String, List<int>> _stripCache = {};

  /// CapabilityProfile.load() parses a JSON asset: do it once.
  CapabilityProfile? _profile;
  Future<CapabilityProfile> _getProfile() async =>
      _profile ??= await CapabilityProfile.load();

  // ──────────────────────────────────────────────────────────────────────
  // Lifecycle
  // ──────────────────────────────────────────────────────────────────────
  @override
  void onInit() {
    super.onInit();
    WidgetsBinding.instance.addObserver(this);

    _getProfile(); // warm up
    _initWifi();
    unawaited(_loadPaperSetting());
    unawaited(_initializeSavedPrinters());
    unawaited(_savedReceiptJobs);
    unawaited(scanBluetoothPrinters());
    unawaited(scanWifiPrinters());
  }

  Future<void> _initializeSavedPrinters() async {
    try {
      await Future.wait([
        _loadSavedMappings(),
        _loadReceiptPrinter(),
        scanWindowsPrinters(),
      ]);
      if (!Platform.isMacOS && !Platform.isWindows && !Platform.isLinux) {
        return;
      }

      final assignments = [
        ...tokenPrinterAssignments,
        ?receiptPrinter.value,
      ];
      final checked = <(String, String)>{};
      for (final assignment in assignments) {
        if (isClosed) return;
        final address = assignment.printerAddress.value;
        final savedType = assignment.printerType.value;
        final type = savedType.isEmpty ? 'bluetooth' : savedType;
        if (address.isEmpty || !checked.add((type, address))) continue;
        await checkPrinterConnection(
          PrinterModel(
            name: assignment.printerName.value,
            address: address,
            type: type,
          ),
          forOrder: true,
        );
      }
    } catch (error) {
      debugPrint('Could not initialize saved printers: $error');
    }
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    super.onClose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _refreshBluetoothOnResume) {
      _refreshBluetoothOnResume = false;
      unawaited(scanBluetoothPrinters());
    }
  }

  Future<void> _loadPaperSetting() async {
    try {
      final v = await DatabaseHelper.instance.getSetting('receipt_paper_width');
      if (v == '58') {
        _paperSize = PaperSize.mm58;
        _cols = 32;
      } else {
        _paperSize = PaperSize.mm80;
        _cols = 48;
      }
    } catch (_) {}
    if (!isClosed) _prepareBranchLogo();
  }

  Future<void> _initWifi() async {
    try {
      String? wifiName = await _networkInfo.getWifiName();
      currentWifiName.value = wifiName ?? "WiFi";
    } catch (e) {
      debugPrint("Error getting WiFi name: $e");
    }
  }

  // ──────────────────────────────────────────────────────────────────────
  // Print issues (badge / retry)
  // ──────────────────────────────────────────────────────────────────────
  bool hasPrintIssue(String orderId) =>
      printIssues[orderId]?.isNotEmpty ?? false;

  void _addIssue(String orderId, PrintIssue issue) {
    final list = [...(printIssues[orderId] ?? <PrintIssue>[])];
    if (issue.kind == 'RECEIPT') list.removeWhere((i) => i.kind == 'RECEIPT');
    list.add(issue);
    printIssues[orderId] = list;
  }

  void _dropKind(String orderId, String kind) {
    final list = (printIssues[orderId] ?? <PrintIssue>[])
        .where((i) => i.kind != kind)
        .toList();
    if (list.isEmpty) {
      printIssues.remove(orderId);
    } else {
      printIssues[orderId] = list;
    }
  }

  void clearPrintIssues(String orderId) => printIssues.remove(orderId);

  Future<void> dismissPrintIssues(String orderId) async {
    await _savedReceiptJobs;
    if (isRetryingPrint.value || !_receiptJobsInFlight.add(orderId)) return;
    try {
      if (printIssues[orderId]?.any((issue) => issue.savedReceipt) ?? false) {
        await _clearSavedReceiptJob(orderId);
      }
      clearPrintIssues(orderId);
    } finally {
      _receiptJobsInFlight.remove(orderId);
    }
  }

  Future<void> _loadUnconfirmedReceiptJobs() async {
    try {
      final jobs = await DatabaseHelper.instance.loadUnconfirmedReceiptJobs();
      for (final entry in jobs.entries) {
        try {
          final data = jsonDecode(entry.value) as Map<String, dynamic>;
          _addIssue(entry.key, PrintIssue(
            kind: 'RECEIPT',
            target: data['target'] as String,
            message: data['message'] as String,
            at: DateTime.parse(data['at'] as String),
            type: data['type'] as String,
            address: data['address'] as String,
            bytes: base64Decode(data['bytes'] as String),
            savedReceipt: true,
          ));
        } catch (error) {
          log('Could not read saved receipt job', error: error);
        }
      }
    } catch (error, stackTrace) {
      log('Could not load receipt jobs', error: error, stackTrace: stackTrace);
    }
  }

  Future<void> _saveReceiptJob(String orderId, PrintIssue issue) async {
    try {
      await DatabaseHelper.instance.saveUnconfirmedReceiptJob(orderId, jsonEncode({
        'target': issue.target,
        'message': issue.message,
        'at': issue.at.toIso8601String(),
        'type': issue.type,
        'address': issue.address,
        'bytes': base64Encode(issue.bytes!),
      }));
    } catch (error, stackTrace) {
      log('Could not save receipt job', error: error, stackTrace: stackTrace);
    }
  }

  Future<void> _clearSavedReceiptJob(String orderId) async {
    try {
      await DatabaseHelper.instance.clearUnconfirmedReceiptJob(orderId);
    } catch (error, stackTrace) {
      log('Could not clear receipt job', error: error, stackTrace: stackTrace);
    }
  }

  /// Resends only the failed jobs. Empty list = everything printed.
  Future<List<({String target, String error})>> retryPrintIssues(
      String orderId,
      ) async {
    if (isRetryingPrint.value || !_receiptJobsInFlight.add(orderId)) {
      return [(target: 'Printer', error: 'A print is already in progress.')];
    }
    isRetryingPrint.value = true;
    final failures = <({String target, String error})>[];
    try {
      final remaining = <PrintIssue>[];
      await _savedReceiptJobs;
      for (final i in List.of(printIssues[orderId] ?? <PrintIssue>[])) {
        if (!i.canRetry) {
          remaining.add(i);
          continue;
        }
        final r = i.savedReceipt
            ? await _sendTrackedReceipt(orderId, i)
            : await _sendBytesDetailed(
                type: i.type!,
                address: i.address!,
                bytes: i.bytes!,
                tag: 'RETRY ${i.kind}',
              );
        if (!r.ok) {
          failures.add((target: i.target, error: r.error));
          // keep the latest reason on the issue itself
          remaining.add(
            PrintIssue(
              kind: i.kind,
              target: i.target,
              message: "${i.target}: ${r.error}",
              at: DateTime.now(),
              type: i.type,
              address: i.address,
              bytes: i.bytes,
              savedReceipt: i.savedReceipt,
            ),
          );
        }
      }
      if (remaining.isEmpty) {
        printIssues.remove(orderId);
      } else {
        printIssues[orderId] = remaining;
      }
    } finally {
      _receiptJobsInFlight.remove(orderId);
      isRetryingPrint.value = false;
    }
    return failures;
  }

  void _trackJob({
    required String orderId,
    required String kind,
    required bool ok,
    required String type,
    required String address,
    required String name,
    required List<int> bytes,
    String? error,
    bool savedReceipt = false,
  }) {
    if (ok) return;
    final target = name.isNotEmpty ? name : address;
    _addIssue(
      orderId,
      PrintIssue(
        kind: kind,
        target: target,
        message: error ?? "Could not reach $target",
        at: DateTime.now(),
        type: type,
        address: address,
        bytes: bytes,
        savedReceipt: savedReceipt,
      ),
    );
  }

  // ──────────────────────────────────────────────────────────────────────
  // Permissions
  // ──────────────────────────────────────────────────────────────────────
  Future<bool> checkPermissions() async {
    if (!Platform.isAndroid) return true;
    final sdk = (await DeviceInfoPlugin().androidInfo).version.sdkInt;
    final statuses = sdk >= 31
        ? [
            await Permission.bluetoothConnect.status,
            await Permission.bluetoothScan.status,
          ]
        : [PermissionStatus.granted];
    final granted = statuses.every((status) => status.isGranted);
    bluetoothPermissionBlocked.value = statuses.any(
      (status) => status.isPermanentlyDenied || status.isRestricted,
    );
    isBluetoothPermissionGranted.value = granted;
    if (!granted) bluetoothPrinters.clear();
    return granted;
  }

  Future<void> requestBluetoothPermissions() async {
    if (!Platform.isAndroid || requestingBluetoothPermission.value) return;
    requestingBluetoothPermission.value = true;
    try {
      if (await checkPermissions()) {
        await scanBluetoothPrinters();
      } else if (bluetoothPermissionBlocked.value) {
        _refreshBluetoothOnResume = true;
        if (!await openAppSettings()) _refreshBluetoothOnResume = false;
      } else {
        await [Permission.bluetoothConnect, Permission.bluetoothScan].request();
        await scanBluetoothPrinters();
      }
    } on PlatformException catch (error) {
      debugPrint('Could not request Bluetooth permission: $error');
    } finally {
      requestingBluetoothPermission.value = false;
    }
  }

  Future<void> openBluetoothSettings() async {
    try {
      _refreshBluetoothOnResume = true;
      await _bluetoothSettings.invokeMethod<void>('openBluetoothSettings');
    } on PlatformException catch (error) {
      _refreshBluetoothOnResume = false;
      debugPrint('Could not open Bluetooth settings: $error');
    }
  }

  // ──────────────────────────────────────────────────────────────────────
  // Bluetooth connection
  // ──────────────────────────────────────────────────────────────────────

  /// Saved name for an address (token printer or receipt printer).
  String? _nameForAddress(String address) {
    final a = tokenPrinterAssignments.firstWhereOrNull(
          (x) => x.printerAddress.value == address,
    );
    if (a != null && a.printerName.value.isNotEmpty) return a.printerName.value;
    final r = receiptPrinter.value;
    if (r != null &&
        r.printerAddress.value == address &&
        r.printerName.value.isNotEmpty) {
      return r.printerName.value;
    }
    return null;
  }

  /// Rescans. Returns the address the plugin knows now (same address, or the
  /// same-name device if the id changed). null = not found nearby.
  Future<String?> _findBtAddress(String address, String? name) async {
    final devices = await _discoverBluetoothPrinters();
    _btSeen.addAll(devices.map((d) => d.macAdress.toUpperCase()));

    if (devices.any(
          (d) => d.macAdress.toUpperCase() == address.toUpperCase(),
    )) {
      return address;
    }
    final normalizedName = name?.trim().toLowerCase();
    if (normalizedName != null && normalizedName.isNotEmpty) {
      final byName = devices
          .where((d) => d.name.trim().toLowerCase() == normalizedName)
          .toList();
      if (byName.length == 1) return byName.first.macAdress;
    }
    return null;
  }

  /// Printer id changed: update saved assignments and remember the alias.
  Future<void> _healAddress(String oldAddr, String newAddr) async {
    _btAlias[oldAddr.toUpperCase()] = newAddr;
    for (final a in tokenPrinterAssignments) {
      if (_isBluetoothAssignment(a) &&
          a.printerAddress.value.toUpperCase() == oldAddr.toUpperCase()) {
        a.printerAddress.value = newAddr;
        await DatabaseHelper.instance.saveTokenPrinterAssignment(
          a.tokenPrinterId,
          newAddr,
          a.printerName.value,
          a.printerType.value,
        );
      }
    }
    final r = receiptPrinter.value;
    if (r != null &&
        _isBluetoothAssignment(r) &&
        r.printerAddress.value.toUpperCase() == oldAddr.toUpperCase()) {
      r.printerAddress.value = newAddr;
      await DatabaseHelper.instance.saveSetting(
        'receipt_printer_address',
        newAddr,
      );
    }
  }

  static final _bluetoothMac = RegExp(r'^(?:[0-9a-f]{2}:){5}[0-9a-f]{2}$', caseSensitive: false);

  bool _isBluetoothAssignment(TokenPrinterAssignment assignment) {
    final type = assignment.printerType.value;
    return type.isEmpty || type == 'bluetooth';
  }

  Future<void> _saveResolvedBluetoothAddress(String saved, String resolved) async {
    if (saved.toUpperCase() == resolved.toUpperCase()) return;
    try {
      await _healAddress(saved, resolved);
    } catch (error) {
      log('Could not save updated Bluetooth printer address', error: error);
    }
  }

  Future<bool> ensureBluetoothConnected(
      String address, {
        int retries = 3,
        bool reconnect = false,
      }) async {
    _btError = "";
    final savedAddress = address;
    address = _resolveBluetoothAddress(address);
    final name = _nameForAddress(savedAddress) ?? _nameForAddress(address);
    try {
      if (!await checkPermissions()) {
        _btError = "Allow Nearby devices access in Printers to connect.";
        return false;
      }
      final discovery = _bluetoothDiscovery;
      if (Platform.isMacOS && discovery != null) await discovery;
      // A synced Apple UUID is not an Android address. Resolve it before
      // deciding whether the current RFCOMM connection needs to be closed.
      if (Platform.isAndroid && !_bluetoothMac.hasMatch(address)) {
        final localAddress = await _findBtAddress(address, name);
        if (localAddress == null || !_bluetoothMac.hasMatch(localAddress)) {
          _btError = 'Choose the paired Android printer for this assignment. '
              'The saved Bluetooth identifier belongs to another platform.';
          return false;
        }
        address = localAddress;
      }
      final connected = await _bluetoothConnected();
      if (connected &&
          _btConnectedAddress == _bluetoothAddressKey(address) &&
          !reconnect) {
        await _saveResolvedBluetoothAddress(savedAddress, address);
        return true;
      }
      if (connected) {
        await _disconnectBluetooth();
        if (!Platform.isMacOS) {
          await Future.delayed(const Duration(milliseconds: 200));
        }
      }
      _btConnectedAddress = null;

      // Only Android uses MAC bonding. macOS/iOS use a CoreBluetooth UUID.
      if (Platform.isAndroid) {
        final paired = await PrintBluetoothThermal.pairedBluetooths;
        final isPaired = paired.any(
              (d) => d.macAdress.toUpperCase() == address.toUpperCase(),
        );
        if (!isPaired) {
          _btError = "Pair this printer in Android Bluetooth settings first.";
          return false;
        }
      }

      // macOS can retrieve a saved CoreBluetooth identifier directly.
      // Discover only if the lookup fails, or when iOS needs a scan first.
      final needsScan = !Platform.isAndroid &&
          !_btSeen.contains(_bluetoothAddressKey(address));
      final trySavedAddress = Platform.isMacOS;
      final attempts = trySavedAddress ? 2 : retries;
      for (var i = 0; i < attempts; i++) {
        var candidate = address;
        if (!Platform.isAndroid && (i > 0 || (needsScan && !trySavedAddress))) {
          final found = await _findBtAddress(address, name ?? _nameForAddress(address));
          if (found != null) {
            candidate = found;
          } else if (!trySavedAddress) {
            _btError =
                "Printer not found nearby. Switch it on, keep it close, "
                "and make sure no other device is connected to it.";
            await Future.delayed(const Duration(milliseconds: 500));
            continue;
          } else {
            // A known Mac peripheral can be reachable even when this scan
            // receives no advertisement from it.
            debugPrint('Bluetooth scan did not find the printer. Retrying its saved Mac ID.');
          }
        }

        final ok = await _connectBluetooth(candidate);
        if (ok) {
          await _saveResolvedBluetoothAddress(savedAddress, candidate);
          final connectedKey = _bluetoothAddressKey(candidate);
          _btConnectedAddress = connectedKey;
          _btError = '';
          _btSeen.add(connectedKey);
          _btLastUsed = DateTime.now();
          return true;
        }
        if (_btError.isEmpty || !Platform.isMacOS) {
          _btError = 'Connect failed for ${name ?? address}';
        }
        if (await _bluetoothConnected()) {
          await _disconnectBluetooth();
        }
        if (i + 1 < attempts && !trySavedAddress) {
          await Future.delayed(const Duration(milliseconds: 600));
        }
      }
      _btSeen.remove(_bluetoothAddressKey(address));
      return false;
    } on MissingPluginException catch (error) {
      _btConnectedAddress = null;
      _btError = Platform.isAndroid
          ? 'The Android printing component is unavailable in this app build. '
              'Install the latest build and reopen the app.'
          : 'Bluetooth printing is unavailable in this app build.';
      debugPrint('Bluetooth printer transport unavailable: $error');
      return false;
    } catch (e) {
      _btError = e is PlatformException ? e.message ?? e.code : '$e';
      debugPrint("BT ensure connect error: $e");
      _btConnectedAddress = null;
      return false;
    }
  }

  /// Runs [action] only after every previously queued Bluetooth job finished.
  Future<T> _withBtLock<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    final prev = _btChain;
    _btChain = completer.future.then((_) {}, onError: (_) {});
    prev.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, s) {
        completer.completeError(e, s);
      }
    });
    return completer.future;
  }

  // ──────────────────────────────────────────────────────────────────────
  // Printer selection / lookup
  // ──────────────────────────────────────────────────────────────────────
  PrinterModel? getPrinterByAddress(String address) {
    return allPrinters.firstWhereOrNull(
          (printer) => printer.address == address,
    );
  }

  void selectPrinter(PrinterModel? printer) {
    selectedPrinter.value = printer;

    if (printer == null) {
      selectedBluetoothPrinter.value = null;
      selectedWifiPrinter.value = null;
      return;
    }

    if (printer.type == "bluetooth") {
      selectedBluetoothPrinter.value = printer;
      selectedWifiPrinter.value = null;
    } else if (printer.type == "wifi") {
      selectedWifiPrinter.value = printer;
      selectedBluetoothPrinter.value = null;
    }
  }

  Future<void> _loadSavedMappings() async {
    final savedMappings = await DatabaseHelper.instance
        .getAllTokenPrinterAssignments();

    tokenPrinterAssignments.assignAll(
      savedMappings.map(
            (m) => TokenPrinterAssignment(
          tokenPrinterId: (m['token_printer_id'] as num).toInt(),
          address: (m['printer_address'] ?? '').toString(),
          name: (m['printer_name'] ?? '').toString(),
          type: (m['printer_type'] ?? '').toString(),
        ),
      ),
    );

    if (Get.isRegistered<DashboardController>()) {
      final dashboardController = Get.find<DashboardController>();
      await dashboardController.fetchAllCategoriesForPrinters();

      final legacyMappings = await DatabaseHelper.instance
          .getAllCategoryPrinters();
      for (var mapping in legacyMappings) {
        final category = dashboardController.allCategoriesForPrinters
            .firstWhereOrNull((c) => c.id == mapping['category_id']);
        if (category != null) {
          category.printerAddress.value = (mapping['printer_address'] ?? '')
              .toString();
        }
      }
    }
  }

  // ──────────────────────────────────────────────────────────────────────
  // Invoice / order helpers
  // ──────────────────────────────────────────────────────────────────────
  Future<String> _resolveInvoiceLabel(
    OrderModel order, {
    bool allocateIfMissing = true,
  }) async {
    // Prefer the real branch invoice number (host-assigned, e.g. "M-MPM0007")
    // — this is exactly what the Orders page displays, so print must match it.
    if (order.branchInv != null &&
        order.branchInv!.isNotEmpty &&
        order.branchInv != "null") {
      return order.branchInv!;
    }

    final branch = AppState.branchDisName.isNotEmpty
        ? AppState.branchDisName
        : AppState.branchName;
    final existingSeq = await DatabaseHelper.instance.getOfflineSeqForOrder(
      order.id,
    );
    if (existingSeq != null) {
      return "$branch ${existingSeq.toString().padLeft(3, '0')}";
    }
    if (order.invNo.isNotEmpty &&
        order.invNo != "LOCAL" &&
        order.invNo != "OFFLINE") {
      return order.invNo.toString();
    }
    if (!allocateIfMissing) return order.id;
    final seq = await DatabaseHelper.instance.assignOfflineSeqForOrder(
      order.id,
    );
    return "$branch ${seq.toString().padLeft(3, '0')}";
  }


  String _tokenLabel(OrderModel order, String fallback) {
    final t = order.tokenNo?.trim() ?? '';
    return (t.isNotEmpty && t != 'null' && t != '0')
        ? t.toUpperCase()
        : fallback;
  }

  String? _receiptToken(OrderModel order) {
    final t = order.tokenNo?.trim() ?? '';
    return (t.isEmpty || t == 'null' || t == '0') ? null : t.toUpperCase();
  }

  // Single place that decides the order type for every print job.
  int? _orderTypeId(OrderModel order) {
    return order.sales_odr_order_type;
  }

  String _orderTypeLabel(OrderModel order) {
    switch (_orderTypeId(order)) {
      case 0:
        return 'Dine In';
      case 1:
        return 'Delivery';
      case 2:
        return 'Pick Up';
      default:
        return '';
    }
  }

  bool _isDineIn(OrderModel order) => _orderTypeId(order) == 0;

  String _fmtPct(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

  // ──────────────────────────────────────────────────────────────────────
  // Token printer routing
  // ──────────────────────────────────────────────────────────────────────
  int? _resolveTokenIdForProduct(FoodItemModel p) {
    if ((p.tokenPrinterId ?? 0) > 0) return p.tokenPrinterId;
    if (Get.isRegistered<DashboardController>()) {
      final cat = Get.find<DashboardController>().allCategoriesForPrinters
          .firstWhereOrNull((c) => c.id.toString() == p.categoryId.toString());
      if (cat != null && cat.tokenPrinterId != 0) return cat.tokenPrinterId;
    }
    return tokenPrinterAssignments
        .firstWhereOrNull((a) => a.printerAddress.value.isNotEmpty)
        ?.tokenPrinterId;
  }

  int? _resolveTokenPrinterId(OrderItem item) {
    log(
      "🖨️ RESOLVE DEBUG START: product=${item.product.name} "
          "prdId=${item.product.id} categoryId=${item.product.categoryId} "
          "item.tokenPrinterId=${item.tokenPrinterId} "
          "item.product.tokenPrinterId=${item.product.tokenPrinterId}",
    );

    if (item.tokenPrinterId != null && item.tokenPrinterId! > 0) {
      log("🖨️ RESOLVE DEBUG → step1 matched: ${item.tokenPrinterId}");
      return item.tokenPrinterId;
    }

    if (item.product.tokenPrinterId != null &&
        item.product.tokenPrinterId! > 0) {
      log("🖨️ RESOLVE DEBUG → step2 matched: ${item.product.tokenPrinterId}");
      return item.product.tokenPrinterId;
    }

    if (!Get.isRegistered<DashboardController>()) {
      log("🖨️ RESOLVE DEBUG → DashboardController not registered");
      return null;
    }
    final dash = Get.find<DashboardController>();

    final cat = dash.allCategoriesForPrinters.firstWhereOrNull(
          (c) => c.id.toString() == item.product.categoryId.toString(),
    );
    log(
      "🖨️ RESOLVE DEBUG → step3 category: found=${cat != null} "
          "catId=${cat?.id} catTokenPrinterId=${cat?.tokenPrinterId} "
          "count=${dash.allCategoriesForPrinters.length}",
    );
    if (cat != null && cat.tokenPrinterId != 0) return cat.tokenPrinterId;

    // Last resort: first assigned printer. This can send an item to the
    // wrong kitchen, so make sure every category has a token printer.
    final firstAssigned = tokenPrinterAssignments.firstWhereOrNull(
          (a) => a.printerAddress.value.isNotEmpty,
    );
    log(
      "🖨️ RESOLVE DEBUG → step4 fallback: found=${firstAssigned != null} "
          "tokenPrinterId=${firstAssigned?.tokenPrinterId}",
    );
    return firstAssigned?.tokenPrinterId;
  }

  /// Returns problems (with the reason for Bluetooth). Empty = all reachable.
  Future<List<String>> getUnreachablePrinters(
      List<FoodItemModel> products,
      ) async {
    final tokenIds = <int>{};
    for (final p in products) {
      final id = _resolveTokenIdForProduct(p);
      if (id != null && id != 0) tokenIds.add(id);
    }

    final problems = <String>[];
    final checked = <String, bool>{}; // address -> result, avoid double connect

    for (final id in tokenIds) {
      final a = tokenPrinterAssignments.firstWhereOrNull(
            (a) => a.tokenPrinterId == id,
      );
      if (a == null || a.printerAddress.value.isEmpty) {
        problems.add("Token Printer $id (not assigned)");
        continue;
      }
      final addr = a.printerAddress.value;
      final ok = checked[addr] ??= await checkPrinterConnection(
        PrinterModel(
          name: a.printerName.value,
          address: addr,
          type: a.printerType.value,
        ),
      );
      if (!ok) {
        final label = a.printerName.value.isNotEmpty
            ? a.printerName.value
            : addr;
        final isBt =
            a.printerType.value != 'wifi' && a.printerType.value != 'windows';
        problems.add(
          isBt && _btError.isNotEmpty ? "$label — $_btError" : label,
        );
      }
    }
    return problems;
  }

  Future<bool> checkReceiptPrinterForOrder() =>
      _checkRequiredPrinterConnections(const [], includeReceipt: true);

  Future<bool> _checkRequiredPrinterConnections(
    Iterable<TokenPrinterAssignment> assignments, {
    bool includeReceipt = false,
  }) async {
    final receipt = includeReceipt ? effectiveReceiptAssignment : null;
    if (includeReceipt && receipt == null) {
      showSafeSnackbar('Printer required', 'Assign a receipt printer first.');
      return false;
    }

    final targets = [...assignments, if (receipt != null) receipt];
    final active = targets.indexWhere((assignment) {
      final type = assignment.printerType.value;
      return type != 'wifi' &&
          type != 'windows' &&
          _bluetoothAddressKey(assignment.printerAddress.value) ==
              _btConnectedAddress;
    });
    // Check the current Bluetooth printer before switching to another one.
    if (active > 0) targets.insert(0, targets.removeAt(active));

    final checked = <(String, String)>{};
    for (final assignment in targets) {
      final address = assignment.printerAddress.value;
      final type = assignment.printerType.value.isEmpty
          ? 'bluetooth'
          : assignment.printerType.value;
      final addressKey = type == 'bluetooth'
          ? _bluetoothAddressKey(address)
          : address;
      if (!checked.add((type, addressKey))) continue;
      final name = assignment.printerName.value;
      final timing = Stopwatch()..start();
      final ready = await checkPrinterConnection(
        PrinterModel(name: name, address: address, type: type),
        forOrder: true,
      );
      debugPrint(
        '[Printer timing] ${type} preflight=${timing.elapsedMilliseconds}ms '
        'ready=$ready',
      );
      if (!ready) {
        final label = name.isEmpty ? 'Printer' : name;
        showSafeSnackbar(
          'Printer unavailable',
          '$label could not be reached. Check its connection and try again.',
          duration: const Duration(seconds: 6),
        );
        return false;
      }
    }
    return true;
  }

  Future<bool> checkPrinterConnection(
    PrinterModel printer, {
    bool forOrder = false,
  }) async {
    isCheckingConnection.value = true;
    bool isConnected = false;
    try {
      if (printer.type == 'wifi') {
        try {
          final socket = await Socket.connect(
            printer.address,
            9100,
            timeout: const Duration(seconds: 3),
          );
          socket.destroy();
          isConnected = true;
        } catch (_) {
          isConnected = false;
        }
      } else if (printer.type == 'windows') {
        // Windows printers are installed in the OS; if it was listed, it exists.
        isConnected = windowsPrinters.any((p) => p.address == printer.address);
      } else {
        final needsDiscovery = !Platform.isAndroid &&
            !_btSeen.contains(_bluetoothAddressKey(printer.address));
        var expired = false;
        final check = _withBtLock(() async {
          if (expired) return false;
          return ensureBluetoothConnected(
            printer.address,
            // Keep a healthy connection to the same printer. Reopening it
            // during checkout can make a reachable printer fail preflight.
            retries: forOrder ? (Platform.isAndroid ? 2 : 1) : 3,
          );
        });
        isConnected = await check.timeout(
          Platform.isMacOS
              ? const Duration(seconds: 24)
              : (needsDiscovery || !forOrder ? _btDiscoveryTimeout : _btPrintTimeout),
          onTimeout: () {
            expired = true;
            _btError = 'The Bluetooth connection check timed out.';
            debugPrint('Printer connection check timed out for ${printer.name}.');
            return false;
          },
        );
        if (!isConnected && !expired && _btError.isNotEmpty) {
          debugPrint('Bluetooth printer preflight failed: $_btError');
        }
      }
    } catch (e) {
      debugPrint("Connection check error: $e");
      isConnected = false;
    } finally {
      isCheckingConnection.value = false;
    }
    printerConnections[(printer.type, printer.address)] = isConnected;
    if (printer.type == 'bluetooth' || printer.type.isEmpty) {
      printerConnections[('bluetooth', _resolveBluetoothAddress(printer.address))] = isConnected;
    }
    return isConnected;
  }

  Future<({bool saved, bool connected, String message})> updateTokenPrinter(
      int tokenPrinterId,
      PrinterModel printer,
      ) async {
    selectPrinter(printer);

    if (printer.type == 'bluetooth' && Platform.isAndroid) {
      try {
        final paired = await PrintBluetoothThermal.pairedBluetooths;
        final isPaired = paired.any(
              (d) => d.macAdress.toUpperCase() == printer.address.toUpperCase(),
        );
        if (!isPaired) {
          return (
          saved: false,
          connected: false,
          message:
          "Pair ${printer.name} in Android Bluetooth settings first.",
          );
        }
      } catch (e) {
        debugPrint("Paired check error: $e");
        return (
        saved: false,
        connected: false,
        message: "Could not read paired Bluetooth devices.",
        );
      }
    }

    final bool isConnected = await checkPrinterConnection(printer);
    if (!isConnected) {
      final reason = (printer.type == 'bluetooth' && _btError.isNotEmpty)
          ? _btError
          : "Turn the printer on, keep it in range, and try again.";
      return (
      saved: false,
      connected: false,
      message: "Could not connect to ${printer.name}. $reason",
      );
    }

    await DatabaseHelper.instance.saveTokenPrinterAssignment(
      tokenPrinterId,
      printer.address,
      printer.name,
      printer.type,
    );

    final assignment = TokenPrinterAssignment(
      tokenPrinterId: tokenPrinterId,
      address: printer.address,
      name: printer.name,
      type: printer.type,
    );
    final index = tokenPrinterAssignments.indexWhere(
      (existing) => existing.tokenPrinterId == tokenPrinterId,
    );
    if (index == -1) {
      tokenPrinterAssignments.add(assignment);
    } else {
      tokenPrinterAssignments[index] = assignment;
    }

    // Keep category -> printer mapping in sync
    if (Get.isRegistered<DashboardController>()) {
      final dashboardController = Get.find<DashboardController>();
      for (var cat in dashboardController.allCategoriesForPrinters) {
        if (cat.tokenPrinterId == tokenPrinterId) {
          cat.printerAddress.value = printer.address;
        }
      }
    }

    return (
    saved: true,
    connected: true,
    message:
    "Token Printer $tokenPrinterId linked to ${printer.name} (${printer.type})",
    );
  }

  Future<void> removeTokenPrinterAssignment(int tokenPrinterId) async {
    await DatabaseHelper.instance.deleteTokenPrinterAssignment(tokenPrinterId);
    tokenPrinterAssignments.removeWhere(
      (assignment) => assignment.tokenPrinterId == tokenPrinterId,
    );

    if (Get.isRegistered<DashboardController>()) {
      final dashboardController = Get.find<DashboardController>();
      for (var cat in dashboardController.allCategoriesForPrinters) {
        if (cat.tokenPrinterId == tokenPrinterId) {
          cat.printerAddress.value = "";
        }
      }
    }
  }

  // ──────────────────────────────────────────────────────────────────────
  // Scanning
  // ──────────────────────────────────────────────────────────────────────
  Future<void> refreshPrinters() async {
    bluetoothPrinters.clear();
    wifiPrinters.assignAll(_manualWifiPrinters.values);
    windowsPrinters.clear();

    await _initWifi();

    await scanBluetoothPrinters();
    await scanWifiPrinters();
    await scanWindowsPrinters();
  }

  Future<void> scanDevices() async {
    if (scanningDevices.value || scanningBluetooth.value || scanningWifi.value) {
      return;
    }
    scanningDevices.value = true;
    try {
      await _initWifi();
      await Future.wait([
        scanBluetoothPrinters(),
        scanWifiPrinters(),
        scanWindowsPrinters(),
      ]);
    } finally {
      scanningDevices.value = false;
    }
  }

  Future<void> scanBluetoothPrinters() async {
    if (scanningBluetooth.value) return;

    scanningBluetooth.value = true;
    try {
      if (!await checkPermissions()) return;

      if (Platform.isAndroid && !await PrintBluetoothThermal.bluetoothEnabled) {
        bluetoothPrinters.clear();
        return;
      }

      if (Platform.isIOS &&
          await FlutterBluePlus.adapterState.first != BluetoothAdapterState.on) {
        showSafeSnackbar("Bluetooth Off", "Please enable Bluetooth");
        return;
      }

      // Only bonded devices can be printed to via RFCOMM
      final paired = await _discoverBluetoothPrinters();
      bluetoothPrinters.assignAll(
        paired.map(
          (d) => PrinterModel(
            name: d.name.trim().isEmpty ? d.macAdress : d.name,
            address: d.macAdress,
            type: "bluetooth",
            isLikelyPrinter: _checkIfPrinter(d.name),
          ),
        ),
      );
      _btSeen
        ..clear()
        ..addAll(paired.map((d) => d.macAdress.toUpperCase()));
    } catch (e) {
      debugPrint("❌ Bluetooth Scan Error: $e");
    } finally {
      scanningBluetooth.value = false;
    }
  }

  bool _checkIfPrinter(String name) {
    if (name.isEmpty) return false;
    final n = name.toLowerCase();
    return n.contains("printer") ||
        n.contains("pos") ||
        n.contains("thermal") ||
        n.contains("tm-") ||
        n.contains("mpt") ||
        n.contains("rd-") ||
        n.contains("innerprinter") ||
        n.contains("bluetooth") ||
        n.contains("58") ||
        n.contains("80");
  }

  Future<void> scanWindowsPrinters() async {
    if (!Platform.isWindows) return;

    try {
      debugPrint("🖨️ Scanning Windows printers...");
      final printers = await WindowsPrinter.getAvailablePrinters();
      final List<PrinterModel> foundPrinters = [];

      for (final printerName in printers) {
        final name = printerName.trim();
        if (name.isEmpty) continue;

        if (!foundPrinters.any((p) => p.address == name)) {
          foundPrinters.add(
            PrinterModel(
              name: name,
              address: name,
              type: "windows",
              isLikelyPrinter: _checkIfPrinter(name),
            ),
          );
        }
      }

      windowsPrinters.assignAll(foundPrinters);
      debugPrint("🖨️ Windows printers found: ${windowsPrinters.length}");
    } catch (e) {
      debugPrint("❌ Windows printer scan error: $e");
    }
  }

  Future<void> scanWifiPrinters() async {
    if (scanningWifi.value) return;
    debugPrint("🔍 Starting WiFi scan...");
    scanningWifi.value = true;
    final List<PrinterModel> foundPrinters = [];
    try {
      String? ip = await _getLocalIPv4();
      debugPrint("📡 Device IP: $ip");

      if (ip == null || ip.isEmpty || ip == "0.0.0.0") {
        debugPrint(
          "⚠️ No WiFi IP found. Device might not be connected to WiFi or Location is OFF.",
        );
        return;
      }

      final String subnet = ip.substring(0, ip.lastIndexOf('.'));
      final List<int> printerPorts = [9100, 515, 631, 80, 8008, 8009];
      const int batchSize = 20;
      for (int i = 1; i < 255; i += batchSize) {
        final List<Future> batch = [];
        for (int j = i; j < i + batchSize && j < 255; j++) {
          final targetIp = "$subnet.$j";
          for (int port in printerPorts) {
            batch.add(_checkIp(targetIp, port, foundPrinters));
          }
        }
        await Future.wait(batch);
      }
      wifiPrinters.assignAll([
        ...foundPrinters.where(
          (printer) => !_manualWifiPrinters.containsKey(printer.address),
        ),
        ..._manualWifiPrinters.values,
      ]);
      debugPrint("📍 WiFi scan complete. Found: ${foundPrinters.length}");
    } catch (e) {
      debugPrint("❌ WiFi Scan Error: $e");
    } finally {
      scanningWifi.value = false;
    }
  }

  Future<String?> _getLocalIPv4() async {
    try {
      final ip = await _networkInfo.getWifiIP();
      if (ip != null && ip.isNotEmpty && ip != "0.0.0.0") return ip;
    } catch (_) {}

    try {
      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final i in ifaces) {
        for (final a in i.addresses) {
          final ip = a.address;
          final isPrivate =
              ip.startsWith('192.168.') ||
                  ip.startsWith('10.') ||
                  RegExp(r'^172\.(1[6-9]|2\d|3[01])\.').hasMatch(ip);
          if (isPrivate) return ip;
        }
      }
    } catch (e) {
      debugPrint("NetworkInterface error: $e");
    }
    return null;
  }

  Future<void> _checkIp(
      String ip,
      int port,
      List<PrinterModel> foundPrinters,
      ) async {
    try {
      final socket = await Socket.connect(
        ip,
        port,
        timeout: const Duration(milliseconds: 1500),
      );
      socket.destroy();

      final isPrinterPort =
          port == 9100 || port == 515 || port == 8008 || port == 8009;
      final printer = PrinterModel(
        name: isPrinterPort ? "Printer ($ip)" : "Device ($ip)",
        address: ip,
        type: "wifi",
        isLikelyPrinter: isPrinterPort,
      );

      // If a non-printer port answered first, upgrade it when a printer
      // port answers later (otherwise real printers vanish under
      // "show only printers").
      final idx = foundPrinters.indexWhere((p) => p.address == ip);
      if (idx == -1) {
        foundPrinters.add(printer);
        debugPrint("✅ Found potential printer at $ip:$port");
      } else if (isPrinterPort && !foundPrinters[idx].isLikelyPrinter) {
        foundPrinters[idx] = printer;
      }
    } catch (_) {}
  }

  void addManualWifiPrinter(String ip) {
    final newPrinter = PrinterModel(
      name: "Manual Printer ($ip)",
      address: ip,
      type: "wifi",
      isLikelyPrinter: true,
    );
    _manualWifiPrinters[ip] = newPrinter;
    final index = wifiPrinters.indexWhere((printer) => printer.address == ip);
    if (index == -1) {
      wifiPrinters.add(newPrinter);
    } else {
      wifiPrinters[index] = newPrinter;
    }
    selectedWifiPrinter.value = newPrinter;
  }

  void stopScan() {
    if (Platform.isAndroid || Platform.isIOS) {
      FlutterBluePlus.stopScan();
    }
    scanningBluetooth.value = false;
    scanningWifi.value = false;
  }

  // ──────────────────────────────────────────────────────────────────────
  // Hub sync
  // ──────────────────────────────────────────────────────────────────────
  Future<void> syncPrinterAssignmentsFromHub() async {
    if (!(DeviceConfig.isLocal && DeviceConfig.role == DeviceRole.client)) {
      return;
    }
    final hostIp = DeviceConfig.hostIp;
    if (hostIp == null || hostIp.trim().isEmpty || !DeviceConfig.hasAuthToken) {
      return;
    }

    try {
      final result = await LocalHubClient.instance.fetchPrinterAssignments(
        hostIp: hostIp,
        port: DeviceConfig.hostPort,
      );
      if (result['success'] == true) {
        final List<dynamic> data = result['data'] ?? [];
        await DatabaseHelper.instance.mergeTokenPrinterAssignments(
          data.cast<Map<String, dynamic>>(),
        );
        await _loadSavedMappings(); // refresh in-memory Rx list from the DB
        debugPrint(
          "✅ Printer assignments synced from hub (${data.length} entries)",
        );
      }
    } catch (e) {
      debugPrint("Printer assignment sync from hub failed: $e");
    }
  }

  // ──────────────────────────────────────────────────────────────────────
  // Receipt printer setting
  // ──────────────────────────────────────────────────────────────────────
  Future<void> _loadReceiptPrinter() async {
    final db = DatabaseHelper.instance;
    final addr = await db.getSetting('receipt_printer_address') ?? '';
    if (addr.isEmpty) return;
    receiptPrinter.value = TokenPrinterAssignment(
      tokenPrinterId: -1,
      address: addr,
      name: await db.getSetting('receipt_printer_name') ?? '',
      type: await db.getSetting('receipt_printer_type') ?? 'bluetooth',
    );
  }

  Future<({bool saved, String message})> setReceiptPrinter(
      PrinterModel p,
      ) async {
    final ok = await checkPrinterConnection(p);
    if (!ok) {
      return (saved: false, message: "Could not connect to ${p.name}.");
    }
    final db = DatabaseHelper.instance;
    await db.saveSetting('receipt_printer_address', p.address);
    await db.saveSetting('receipt_printer_name', p.name);
    await db.saveSetting('receipt_printer_type', p.type);
    receiptPrinter.value = TokenPrinterAssignment(
      tokenPrinterId: -1,
      address: p.address,
      name: p.name,
      type: p.type,
    );
    return (saved: true, message: "Receipt printer set to ${p.name}");
  }

  Future<void> clearReceiptPrinter() async {
    final db = DatabaseHelper.instance;
    await db.saveSetting('receipt_printer_address', '');
    await db.saveSetting('receipt_printer_name', '');
    await db.saveSetting('receipt_printer_type', '');
    receiptPrinter.value = null;
  }

  /// Explicit receipt printer, else the first token printer that actually
  /// has an address.
  TokenPrinterAssignment? get effectiveReceiptAssignment {
    final explicit = receiptPrinter.value;
    if (explicit != null && explicit.printerAddress.value.isNotEmpty) {
      return explicit;
    }
    return tokenPrinterAssignments.firstWhereOrNull(
          (a) => a.printerAddress.value.isNotEmpty,
    );
  }

  DateTime? _btLastUsed;
  static const _btChunk = 512;
  static const _btPrintTimeout = Duration(seconds: 6);
  // The Apple plugin can spend five seconds each on address lookup/connect
  // and discovery, followed by another connect after discovery.
  static const _btDiscoveryTimeout = Duration(seconds: 17);
  static const _btDiscoveryPrintTimeout = Duration(seconds: 20);
  static const _btApplePrintTimeout = Duration(seconds: 10);

  Future<bool> _btWrite(List<int> bytes, bool Function() expired) async {
    try {
      if (Platform.isMacOS) {
        if (expired()) return false;
        return await _macPrinter.invokeMethod<bool>(
          'writebytes', Uint8List.fromList(bytes),
        ) ?? false;
      }
      for (var i = 0; i < bytes.length; i += _btChunk) {
        if (expired()) return false;
        final end = (i + _btChunk < bytes.length) ? i + _btChunk : bytes.length;
        final chunk = bytes.sublist(i, end);
        final written = Platform.isAndroid
            ? await _androidPrinter.invokeMethod<bool>(
                'writebytes',
                Uint8List.fromList(chunk),
              ) ?? false
            : await PrintBluetoothThermal.writeBytes(chunk);
        if (!written) return false;
        await Future.delayed(const Duration(milliseconds: 20));
      }
      await Future.delayed(const Duration(milliseconds: 300));
      return !expired();
    } catch (e) {
      debugPrint("BT write error: $e");
      return false;
    }
  }

  Future<({bool ok, String error})> _btSend(
    String address,
    List<int> bytes,
  ) {
    final resolvedAddress = _bluetoothAddressKey(address);
    final needsDiscovery =
        !Platform.isAndroid && !_btSeen.contains(resolvedAddress.toUpperCase());
    var expired = false;
    var startedWriting = false;
    final timing = Stopwatch()..start();
    const timedOut = (
      ok: false,
      error: 'Bluetooth print timed out. Check printer power and paper before retrying.',
    );

    // Keep native operations serialized after a UI timeout. Expired jobs
    // must never start writing when they reach the front of the queue.
    return _withBtLock<({bool ok, String error})>(() async {
      if (expired) return timedOut;
      final queuedMs = timing.elapsedMilliseconds;
      final lastUsed = _btLastUsed;
      final connected = await ensureBluetoothConnected(address, retries: 1);
      final connectionMs = timing.elapsedMilliseconds - queuedMs;
      if (expired) return timedOut;
      if (!connected) {
        _btSeen.remove(resolvedAddress.toUpperCase());
        return (
          ok: false,
          error: _btError.isNotEmpty
              ? _btError
              : 'Printer unavailable. Check that it is switched on and nearby.',
        );
      }

      if (!Platform.isAndroid && !Platform.isMacOS && _btLastUsed != lastUsed) {
        await Future.delayed(const Duration(seconds: 1));
      }

      if (expired) return timedOut;
      startedWriting = true;
      final writeStarted = timing.elapsedMilliseconds;
      final written = await _btWrite(bytes, () => expired);
      final stillConnected =
          written && await _bluetoothConnected();
      debugPrint(
        '[Printer timing] Bluetooth queue=${queuedMs}ms '
        'connection=${connectionMs}ms '
        'write=${timing.elapsedMilliseconds - writeStarted}ms '
        'total=${timing.elapsedMilliseconds}ms bytes=${bytes.length}',
      );
      if (stillConnected && !expired) {
        _btLastUsed = DateTime.now();
        return (ok: true, error: '');
      }

      _btConnectedAddress = null;
      _btSeen.remove(resolvedAddress.toUpperCase());
      await _disconnectBluetooth();
      return (
        ok: false,
        error: 'Print status unknown. Check the printer before retrying.',
      );
    }).timeout(
      Platform.isMacOS
          ? const Duration(seconds: 44)
          : needsDiscovery
          ? _btDiscoveryPrintTimeout
          : Platform.isIOS
          ? _btApplePrintTimeout
          : _btPrintTimeout,
      onTimeout: () {
        expired = true;
        return startedWriting
            ? (
                ok: false,
                error: 'Print status unknown. Check the printer before retrying.',
              )
            : timedOut;
      },
    );
  }

  // ──────────────────────────────────────────────────────────────────────
  // Transport (one path for wifi / windows / bluetooth)
  // ──────────────────────────────────────────────────────────────────────
  Future<({bool ok, String error})> printTestPage(PrinterModel printer) async {
    if (printingTest.value) {
      return (ok: false, error: 'A test print is already running.');
    }
    printingTest.value = true;
    try {
      final generator = Generator(_paperSize, await _getProfile());
      final result = await _sendBytesDetailed(
        type: printer.type,
        address: printer.address,
        bytes: [
          ...generator.text('PRINTER TEST'),
          ...generator.text(DateTime.now().toLocal().toString().split('.').first),
          ..._cutTight(),
        ],
        tag: 'TEST',
      );
      return result;
    } finally {
      printingTest.value = false;
    }
  }

  Future<({bool ok, String error})> _sendBytesDetailed({
    required String type,
    required String address,
    required List<int> bytes,
    String tag = 'PRINT',
  }) async {
    try {
      debugPrint("🖨️ [$tag] ${bytes.length} bytes → $type:$address");

      if (type == 'wifi') {
        final res = await _sendWifi(address, bytes);
        printerConnections[(type, address)] = res.ok;
        if (res.ok) {
          debugPrint("✅ [PRINT SUCCESS] [$tag] WiFi print successful");
        } else {
          debugPrint("❌ [PRINT FAILURE] [$tag] WiFi print failed: ${res.error}");
        }
        return res;
      }

      if (type == 'windows') {
        final sent = await WindowsPrinter.printRawData(
          printerName: address,
          data: Uint8List.fromList(bytes),
          useRawDatatype: true,
        );
        printerConnections[(type, address)] = sent;
        if (!sent) {
          return (ok: false, error: 'Windows did not accept the entire print job.');
        }
        debugPrint("✅ [PRINT SUCCESS] [$tag] Windows print successful");
        return (ok: true, error: '');
      }

      // Bluetooth (default)
      final result = await _btSend(address, bytes);
      printerConnections[(type, address)] = result.ok;
      printerConnections[('bluetooth', _resolveBluetoothAddress(address))] = result.ok;
      if (!result.ok) debugPrint('[$tag] Bluetooth print failed: ${result.error}');
      return result;
    } catch (e, s) {
      printerConnections[(type, address)] = false;
      debugPrint("❌ [PRINT EXCEPTION] [$tag] send error: $e\n$s");
      return (ok: false, error: "$e");
    }
  }

  Future<({bool ok, String error})> _sendWifi(
      String ip,
      List<int> bytes,
      ) async {
    Socket? socket;
    try {
      socket = await Socket.connect(
        ip,
        9100,
        timeout: const Duration(seconds: 5),
      );
      socket.add(bytes);
      await socket.flush();
      await Future.delayed(const Duration(milliseconds: 400));
      return (ok: true, error: '');
    } catch (e) {
      debugPrint("WiFi send error ($ip): $e");
      return (ok: false, error: "Could not reach $ip on port 9100.");
    } finally {
      socket?.destroy();
    }
  }

  // ──────────────────────────────────────────────────────────────────────
  // Raster strips
  // ──────────────────────────────────────────────────────────────────────

  /// Shapes text with Flutter and packs the pixels into ESC/POS image bytes.
  Future<List<int>> _renderRaster(
    List<_L> lines, {
    bool bufferedGraphics = false,
  }) async {
    final w = _dots.toDouble();
    final items = <(TextPainter, Offset)>[];
    final rules = <double>[];
    double y = 0;

    TextPainter mk(String t, _L l, double width, TextAlign a) => TextPainter(
      text: TextSpan(
        text: t,
        style: TextStyle(
          color: Colors.black,
          fontSize: l.size,
          fontWeight: l.bold ? FontWeight.w800 : FontWeight.w500,
          fontFamily: 'Cairo',
          height: 1.1,
        ),
      ),
      textHeightBehavior: const TextHeightBehavior(
        applyHeightToFirstAscent: false,
        applyHeightToLastDescent: false,
      ),
      textDirection: _hasArabic(t)
          ? ui.TextDirection.rtl
          : ui.TextDirection.ltr,
      textAlign: a,
    )..layout(minWidth: width, maxWidth: width);

    for (final l in lines) {
      if (l.cells != null) {
        double x = 0, rowH = 0;
        for (final c in l.cells!) {
          final cw = w * c.width / 12;
          final p = mk(c.text, l, cw, c.align);
          items.add((p, Offset(x, y)));
          if (p.height > rowH) rowH = p.height;
          x += cw;
        }
        y += rowH;
        continue;
      }
      if (l.rule) {
        rules.add(y + 4);
        y += 10;
        continue;
      }
      if (l.right.isEmpty) {
        final p = mk(
          l.left,
          l,
          w,
          l.center ? TextAlign.center : TextAlign.start,
        );
        items.add((p, Offset(0, y)));
        y += p.height;
      } else {
        final lw = w * l.leftFrac, rw = w - lw;
        final a = mk(l.left, l, lw, TextAlign.start);
        final b = mk(l.right, l, rw, TextAlign.right);
        items.add((a, Offset(0, y)));
        items.add((b, Offset(lw, y)));
        y += a.height > b.height ? a.height : b.height;
      }
    }

    final h = (y + 4).ceil();
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    c.drawRect(Rect.fromLTWH(0, 0, w, h.toDouble()), Paint()..color = Colors.white);
    for (final (p, o) in items) {
      p.paint(c, o);
      p.dispose();
    }
    for (final r in rules) {
      c.drawLine(
        Offset(0, r),
        Offset(w, r),
        Paint()
          ..color = Colors.black
          ..strokeWidth = 2,
      );
    }
    return _rasterBytes(
      rec.endRecording(),
      w.toInt(),
      h,
      bufferedGraphics: bufferedGraphics,
    );
  }

  Future<List<int>> _rasterBytes(
    ui.Picture picture,
    int iw,
    int ih, {
    bool bufferedGraphics = false,
  }) async {
    final ui.Image image;
    try {
      image = await picture.toImage(iw, ih);
    } finally {
      picture.dispose();
    }
    final ByteData? rgba;
    try {
      rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    } finally {
      image.dispose();
    }
    if (rgba == null) return const [];
    final px = rgba.buffer.asUint8List(rgba.offsetInBytes, rgba.lengthInBytes);
    final wb = (iw + 7) >> 3;

    bool isDark(int offset) {
      final luminance =
          299 * px[offset] + 587 * px[offset + 1] + 114 * px[offset + 2];
      return luminance < 160000;
    }

    // last row that has any dark pixel (trims trailing blank rows)
    int last = ih - 1;
    outer:
    for (; last > 0; last--) {
      for (int x = 0; x < iw; x++) {
        if (isDark((last * iw + x) * 4)) break outer;
      }
    }
    final rows = last + 2 > ih ? ih : last + 2;

    // pack 1 bit per pixel (1 = black)
    final bits = Uint8List(wb * rows);
    for (int r = 0; r < rows; r++) {
      final base = r * iw * 4;
      final o = r * wb;
      for (int x = 0; x < iw; x++) {
        if (isDark(base + x * 4)) bits[o + (x >> 3)] |= 0x80 >> (x & 7);
      }
    }

    if (bufferedGraphics) {
      // Each print command feeds by the raster height, independent of text
      // line spacing. Limit packet height for printers with smaller buffers.
      const maxRows = 128;
      final bytes = <int>[];
      for (var top = 0; top < rows; top += maxRows) {
        final height = math.min(maxRows, rows - top);
        final length = wb * height + 10;
        bytes.addAll([
          0x1D, 0x28, 0x4C, length & 0xFF, length >> 8,
          0x30, 0x70, 0x30, 1, 1, 0x31,
          iw & 0xFF, iw >> 8, height & 0xFF, height >> 8,
          ...Uint8List.sublistView(bits, top * wb, (top + height) * wb),
          0x1D, 0x28, 0x4C, 2, 0, 0x30, 0x32,
        ]);
      }
      return bytes;
    }

    // Some printers cannot buffer a full-width image in one command.
    // Each band prints and feeds its own height, so the bands stay contiguous.
    const maxRasterCommandBytes = 1024;
    const rasterHeaderBytes = 8;
    final rowsPerBand = (maxRasterCommandBytes - rasterHeaderBytes) ~/ wb;
    final bytes = <int>[];
    for (var top = 0; top < rows; top += rowsPerBand) {
      final height = math.min(rowsPerBand, rows - top);
      bytes.addAll([
        0x1D, 0x76, 0x30, 0x00, // GS v 0, normal density
        wb & 0xFF, wb >> 8,
        height & 0xFF, height >> 8,
        ...Uint8List.sublistView(bits, top * wb, (top + height) * wb),
      ]);
    }
    return bytes;
  }

  /// Print full-width images from the left edge, even after centered text.
  Future<List<int>> _printStrip(Generator g, _L line) async => [
    ...g.setStyles(const PosStyles(align: PosAlign.left)),
    ...await _strip(line),
  ];

  /// Cached single-line strip.
  Future<List<int>> _strip(_L l, {bool bufferedGraphics = false}) async {
    final key = '${l.cacheKey}|$_dots|$bufferedGraphics';
    final hit = _stripCache[key];
    if (hit != null) return hit;
    final r = await _renderRaster([l], bufferedGraphics: bufferedGraphics);
    if (r.isEmpty) return r;
    if (_stripCache.length > 300) _stripCache.clear();
    return _stripCache[key] = r;
  }

  /// Feed a few lines then cut. Avoids g.cut()'s built-in long feed while
  /// still pushing the last line past the cutter.
  List<int> _cutTight([int lines = _cutFeedLines]) => [
    0x1B, 0x64, lines, // ESC d n  : feed n lines
    0x1D, 0x56, 0x00, //  GS V 0   : full cut
  ];

  // ──────────────────────────────────────────────────────────────────────
  // Byte-builder helpers
  // ──────────────────────────────────────────────────────────────────────

  /// Two-column row with a bitmap fallback for non-ASCII text.
  /// [leftW] is the left column width out of 12.
  Future<List<int>> _line(
      Generator g,
      String left,
      String right, {
        int leftW = 8,
        bool bold = false,
        double size = 24,
      }) async {
    if (_needsRaster(left) || _needsRaster(right)) {
      return _printStrip(
        g,
        _L(left, right: right, bold: bold, size: size, leftFrac: leftW / 12),
      );
    }
    if (right.isEmpty) {
      return g.text(left, styles: PosStyles(bold: bold));
    }
    return g.row([
      PosColumn(text: left, width: leftW, styles: PosStyles(bold: bold)),
      PosColumn(
        text: right,
        width: 12 - leftW,
        styles: PosStyles(align: PosAlign.right, bold: bold),
      ),
    ]);
  }

  /// Key / value row (value right aligned).
  Future<List<int>> _kv(
      Generator g,
      String k,
      String v, {
        int kw = 5,
        bool bold = false,
      }) => _line(g, k, v, leftW: kw, bold: bold);

  /// Centered text line (header lines).
  Future<List<int>> _textLine(
      Generator g,
      String text, {
        bool big = false,
        bool bold = false,
      }) async {
    if (_needsRaster(text)) {
      return _printStrip(
        g,
        _L(text, center: true, bold: bold, size: big ? 34 : 24),
      );
    }
    return g.text(
      text,
      styles: PosStyles(
        align: PosAlign.center,
        height: big ? PosTextSize.size2 : PosTextSize.size1,
        bold: bold,
      ),
    );
  }

  Future<List<int>> _printTextBlock(
    Generator g,
    String text, {
    bool center = false,
    bool bold = false,
    bool big = false,
  }) async {
    final bytes = <int>[];
    final maxColumns = _paperSize == PaperSize.mm58 ? 28 : 40;
    final styles = PosStyles(
      align: center ? PosAlign.center : PosAlign.left,
      bold: bold,
      height: big ? PosTextSize.size2 : PosTextSize.size1,
    );

    for (final paragraph in text.split(RegExp(r'\r\n|[\r\n\u2028\u2029]'))) {
      var line = paragraph
          .replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f\u00a0]+'), ' ')
          .trim();
      if (line.isEmpty) continue;
      if (_needsRaster(line)) {
        bytes.addAll(await _printStrip(
          g,
          _L(line, center: center, bold: bold, size: big ? 30 : 22),
        ));
        continue;
      }
      while (line.length > maxColumns) {
        final space = line.lastIndexOf(' ', maxColumns);
        final end = space > 0 ? space : maxColumns;
        bytes.addAll(g.text(line.substring(0, end), styles: styles));
        line = line.substring(end).trimLeft();
      }
      if (line.isNotEmpty) bytes.addAll(g.text(line, styles: styles));
    }
    return bytes;
  }

  static final _itemWhitespace = RegExp(r'[\s\u0085\u2028\u2029]+');
  static final _itemBreakHints = RegExp(r'[\u00ad\u200b\ufeff]');

  String _printableItemName(String value) => value
      .replaceAll(_itemBreakHints, '')
      .replaceAll(_itemWhitespace, ' ')
      .trim();

  /// Item name and values share a row in both text and bitmap output.
  Future<List<int>> _nameRow(
    Generator g,
    String name,
    int nameW,
    List<PosColumn> rest, {
    bool bold = false,
  }) async {
    if (_needsRaster(name) || rest.any((c) => _needsRaster(c.text))) {
      TextAlign al(PosColumn c) => c.styles.align == PosAlign.right
          ? TextAlign.right
          : c.styles.align == PosAlign.center
          ? TextAlign.center
          : TextAlign.left;
      return _printStrip(
        g,
        _L('', bold: bold, cells: [
          _Cell(name, nameW, TextAlign.left),
          ...rest.map((c) => _Cell(c.text, c.width, al(c))),
        ]),
      );
    }
    return g.row([
      PosColumn(text: name, width: nameW, styles: PosStyles(bold: bold)),
      ...rest,
    ]);
  }

  (String, int)? _branchLogoKey;
  List<int> _cachedBranchLogo = const [];
  Future<List<int>>? _branchLogoLoad;
  DateTime? _branchLogoRetryAt;

  void _prepareBranchLogo() {
    final key = (AppState.branchPhotoUrl?.trim() ?? '', _dots);
    if (_branchLogoKey != key) {
      _branchLogoKey = key;
      _cachedBranchLogo = const [];
      _branchLogoLoad = null;
      _branchLogoRetryAt = null;
    }

    final retryAt = _branchLogoRetryAt;
    if (_cachedBranchLogo.isNotEmpty ||
        _branchLogoLoad != null ||
        (retryAt != null && DateTime.now().isBefore(retryAt))) {
      return;
    }

    final uri = Uri.tryParse(key.$1);
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.isEmpty) {
      return;
    }

    final load = _renderBranchLogo(uri, key.$2);
    _branchLogoLoad = load;
    unawaited(load.then((bytes) {
      if (isClosed || _branchLogoLoad != load) return;
      _branchLogoLoad = null;
      _cachedBranchLogo = bytes;
      if (bytes.isEmpty) {
        _branchLogoRetryAt = DateTime.now().add(const Duration(seconds: 30));
      }
    }));
  }

  Future<List<int>> _renderBranchLogo(Uri uri, int dots) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? logo;
    try {
      final file = await DefaultCacheManager()
          .getSingleFile(uri.toString())
          .timeout(const Duration(seconds: 3));
      buffer = await ui.ImmutableBuffer.fromUint8List(await file.readAsBytes());
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final scale = math.min(
        1.0,
        math.min(dots / 2 / descriptor.width, 160 / descriptor.height),
      );
      final width = math.max(1, (descriptor.width * scale).round());
      final height = math.max(1, (descriptor.height * scale).round());
      codec = await descriptor.instantiateCodec(
        targetWidth: width,
        targetHeight: height,
      );
      logo = (await codec.getNextFrame()).image;

      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawColor(Colors.white, BlendMode.src);
      canvas.drawImage(logo, Offset.zero, Paint());
      return await _rasterBytes(recorder.endRecording(), width, height);
    } catch (error) {
      log('Receipt logo unavailable (${error.runtimeType})');
      return const [];
    } finally {
      logo?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  Future<List<int>> _headerBytes(Generator g) async {
    _prepareBranchLogo();
    final logo = _cachedBranchLogo;
    final bytes = <int>[
      if (logo.isNotEmpty) ...[
        ...g.setStyles(const PosStyles(align: PosAlign.center)),
        ...logo,
        ...g.emptyLines(1),
      ],
    ];
    final branchName = AppState.branchName.trim();
    final address = AppState.branchAddress
        .split(RegExp(r'\r\n|[\r\n\u2028\u2029]'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .join('\n');
    final phone = AppState.branchPhNo.trim();
    final mobile = AppState.branchMob.trim();
    final taxNumber = AppState.branchVat.trim();
    final taxLabel = AppState.cmpTaxType == 1 ? 'VAT No:' : 'GST No:';

    if (branchName.isNotEmpty) {
      bytes.addAll(
        await _printTextBlock(g, branchName, center: true, bold: true, big: true),
      );
    }
    final contacts = [
      if (phone.isNotEmpty) 'Ph:\u00a0$phone',
      if (mobile.isNotEmpty) 'MOB:\u00a0$mobile',
    ].join('   ');
    final details = [
      if (address.isNotEmpty) address,
      if (contacts.isNotEmpty) contacts,
      if (taxNumber.isNotEmpty) '$taxLabel $taxNumber',
    ].join('\n');
    if (details.isNotEmpty) {
      bytes.addAll(await _printTextBlock(g, details, center: true));
    }
    return bytes;
  }

  bool get _upiAvailable =>
      AppState.isUpiEnabled &&
          AppState.upiId.isNotEmpty &&
          AppState.cmpTaxType != 1;

  List<int> _upiQrBytes(
      Generator g, {
        required double amount,
        required String note,
      }) {
    final String link =
        "upi://pay"
        "?pa=${AppState.upiId}"
        "&pn=${Uri.encodeComponent(AppState.branchName)}"
        "&am=${amount.toStringAsFixed(2)}"
        "&cu=INR"
        "&tn=${Uri.encodeComponent(note)}";
    List<int> b = [];
    b += g.qrcode(link, size: QRSize.size5, cor: QRCorrection.L);
    b += g.emptyLines(1);
    return b;
  }

  // ──────────────────────────────────────────────────────────────────────
  // RECEIPT / BILL
  // ──────────────────────────────────────────────────────────────────────
  Future<({bool ok, String error})> _sendTrackedReceipt(
    String orderId,
    PrintIssue job,
  ) async {
    final assignment = effectiveReceiptAssignment;
    final address = assignment?.printerAddress.value ?? '';
    final assignedType = assignment?.printerType.value ?? '';
    final type = assignedType.isEmpty ? 'bluetooth' : assignedType;
    await _saveReceiptJob(orderId, PrintIssue(
      kind: 'RECEIPT',
      target: job.target,
      message: 'Print status unknown. Check the printer before retrying.',
      at: DateTime.now(),
      type: type,
      address: address,
      bytes: job.bytes,
    ));
    final result = address.isEmpty
        ? (ok: false, error: 'Assign a receipt printer in Printers, then retry.')
        : await _sendBytesDetailed(
            type: type,
            address: address,
            bytes: job.bytes!,
            tag: 'RECEIPT',
          );
    if (result.ok) {
      await _clearSavedReceiptJob(orderId);
    } else {
      await _saveReceiptJob(orderId, PrintIssue(
        kind: job.kind,
        target: job.target,
        message: result.error,
        at: job.at,
        type: job.type,
        address: job.address,
        bytes: job.bytes,
      ));
    }
    return result;
  }

  /// Returns true if the job was sent to the printer.
  /// [received] and [change] are kept for call-site compatibility.
  Future<bool> printReceipt(
      OrderModel order,
      double received,
      double change, {
        bool isBill = false,
        String? customerName,
        String? paymentMethod,
        double? discount,
        double? roundOff,
        double? netTotalOverride,
        bool? isSale,
        List<double> splitShares = const [],
        bool? trackSettlementReceipt,
      }) async {
    if (!_receiptJobsInFlight.add(order.id)) return false;
    try {
      final trackReceipt = trackSettlementReceipt ??
          (!isBill && order.status.value == OrderStatus.paid);
      if (trackReceipt) await _savedReceiptJobs;
      final assignment = effectiveReceiptAssignment;
      final address = assignment?.printerAddress.value ?? '';
      final printerName = assignment?.printerName.value ?? 'Receipt Printer';
      if (address.isEmpty && !trackReceipt) {
        _trackJob(
          orderId: order.id,
          kind: 'RECEIPT',
          ok: false,
          type: 'none',
          address: '',
          name: 'Receipt Printer',
          bytes: const [],
        );
        showSafeSnackbar("Receipt not printed", "No receipt printer assigned.");
        return false;
      }
      final printerType = assignment?.printerType.value ?? '';
      final type = printerType.isEmpty ? 'bluetooth' : printerType;
      final profile = await _getProfile();

      final bool reserveNumber = isBill &&
          DeviceConfig.isLocal &&
          DeviceConfig.role == DeviceRole.server &&
          order.status.value != OrderStatus.paid;

      String invoiceLabel;
      try {
        invoiceLabel = reserveNumber
            ? await LocalHubOrderService.instance.reserveInvoiceNumber(order.id)
            : await _resolveInvoiceLabel(order);
      } catch (e) {
        log("reserveInvoiceNumber failed: $e");
        invoiceLabel = await _resolveInvoiceLabel(order);
      }

      final bytes = await _buildReceiptBytes(
        order,
        profile,
        invoiceLabel: invoiceLabel,
        isBill: isBill,
        isSale: isSale ?? (order.status.value == OrderStatus.paid),
        customerName: customerName ?? order.customerName ?? order.tableName,
        paymentMethod: paymentMethod,
        discount: discount ?? order.discount,
        roundOff: roundOff ?? order.roundOff,
        netTotalOverride: netTotalOverride,
        splitShares: splitShares,
      );

      final r = trackReceipt
          ? await _sendTrackedReceipt(order.id, PrintIssue(
              kind: 'RECEIPT',
              target: printerName,
              message: 'Print status unknown. Check the printer before retrying.',
              at: DateTime.now(),
              type: type,
              address: address,
              bytes: bytes,
            ))
          : await _sendBytesDetailed(
              type: type,
              address: address,
              bytes: bytes,
              tag: isBill ? 'BILL' : 'RECEIPT',
            );
      if (r.ok) _dropKind(order.id, 'RECEIPT');
      _trackJob(
        orderId: order.id,
        kind: 'RECEIPT',
        ok: r.ok,
        type: type,
        address: address,
        name: printerName,
        bytes: bytes,
        error: r.error,
        savedReceipt: trackReceipt,
      );
      if (!r.ok) showSafeSnackbar("Receipt not printed", r.error);
      return r.ok;
    } catch (e, s) {
      log("printReceipt crashed: $e\n$s");
      _trackJob(
        orderId: order.id,
        kind: 'RECEIPT',
        ok: false,
        type: 'none',
        address: '',
        name: 'Receipt Printer',
        bytes: const [],
      );
      showSafeSnackbar("Receipt not printed", "$e");
      return false;
    } finally {
      _receiptJobsInFlight.remove(order.id);
    }
  }

  Future<List<int>> _buildReceiptBytes(
      OrderModel order,
      CapabilityProfile profile, {
        required String invoiceLabel,
        bool isBill = false,
        bool isSale = false,
        String? customerName,
        String? paymentMethod,
        double discount = 0,
        double roundOff = 0,
        double? netTotalOverride,
        required List<double> splitShares,
      }) async {
    final int vatType = Get.isRegistered<DashboardController>()
        ? Get.find<DashboardController>().vatType.value
        : 0;
    final bool isVatDisabled = vatType == 1;
    final bool isCompliment = paymentMethod?.toLowerCase() == 'compliment';

    final g = Generator(_paperSize, profile);
    List<int> b = g.reset();
    b += g.setGlobalFont(PosFontType.fontA);
    b += await _headerBytes(g);
    final receiptRule = await _printStrip(g, const _L.hr());
    b += receiptRule;

    final String cust = customerName ?? order.customerName ?? "Cash Customer";
    if (cust.trim().isNotEmpty) b += await _kv(g, "Customer:", cust);
    final customerTaxId = order.customerTaxId?.trim() ?? '';
    if (customerTaxId.isNotEmpty && customerTaxId.toLowerCase() != 'null') {
      final label =
          AppState.cmpTaxType == 1 ? 'Customer VAT' : 'Customer GSTIN';
      b += await _kv(g, label, customerTaxId, kw: 6);
    }

    b += await _kv(g, isSale ? "Inv No:" : "Order No:", invoiceLabel);

    final tok = _receiptToken(order);
    if (tok != null) b += await _kv(g, "Token No:", tok);

    if (order.captainName != null && order.captainName!.isNotEmpty) {
      b += await _kv(g, "Captain:", order.captainName!);
    }

    b += await _kv(g, "Order type:", _orderTypeLabel(order), kw: 6);

    if (!isBill && !isCompliment) {
      b += await _kv(g, "Pay type:", paymentMethod ?? "Cash");
    }
    b += await _kv(
      g,
      "Date:",
      DateFormat('dd/MM/yyyy').format(order.orderTime),
    );
    b += await _kv(
      g,
      "Time:",
      DateFormat('HH:mm:ss').format(order.orderTime),
    );
    if (_isDineIn(order)) b += await _kv(g, "Table:", order.tableName);

    b += receiptRule;

    final itemWidth = _paperSize == PaperSize.mm58 ? 6 : 7;
    final amountWidth = 9 - itemWidth;
    b += g.row([
      PosColumn(text: "Item", width: itemWidth),
      PosColumn(text: "Qty", width: 1),
      PosColumn(
        text: "Price",
        width: 2,
        styles: const PosStyles(align: PosAlign.right),
      ),
      PosColumn(
        text: "Amount",
        width: amountWidth,
        styles: const PosStyles(align: PosAlign.right),
      ),
    ]);
    b += receiptRule;

    double calculatedSubTotal = 0;
    double calculatedTax = 0;
    final Set<double> taxRates = {};

    final receiptItems = _mergeItemsByProduct(
      order.items.where((i) => !i.isRemoved && i.quantity > 0),
      preserveAddonPrices: true,
      preserveNotes: false,
    );

    var firstItem = true;
    for (final item in receiptItems.values) {
      if (!firstItem) {
        // ESC J feeds a few dots without inserting a full blank text line.
        b.addAll(const [0x1B, 0x4A, 4]);
      }
      firstItem = false;

      final double taxPer = item.product.taxPer;
      final double baseQty = item.unit.unitBaseQty.toDouble();
      final double qty = item.quantity.toDouble();
      final double price = order.isUnsynced
          ? item.priceAtOrder.toDouble()
          : item.product.price * (baseQty > 1.0 ? baseQty : 1.0);

      final double lineSubTotal = price * qty;
      final double vatAmount = vatType == 1
          ? 0.0
          : (lineSubTotal * taxPer) / 100;

      taxRates.add(taxPer);
      calculatedSubTotal += lineSubTotal;
      calculatedTax += vatAmount;

      b += await _nameRow(g, _printableItemName(item.product.name), itemWidth, [
        PosColumn(text: item.quantity.toString(), width: 1),
        PosColumn(
          text: price.toStringAsFixed(2),
          width: 2,
          styles: const PosStyles(align: PosAlign.right),
        ),
        PosColumn(
          text: lineSubTotal.toStringAsFixed(2),
          width: amountWidth,
          styles: const PosStyles(align: PosAlign.right),
        ),
      ]);

      for (var addon in item.selectedAddons) {
        if (addon.quantity.value <= 0) continue;
        final double addonTotal = addon.price * addon.quantity.value;
        calculatedSubTotal += addonTotal;
        if (addon.price > 0) {
          b += await _nameRow(g, "+ ${_printableItemName(addon.name)}", itemWidth, [
            PosColumn(text: addon.quantity.value.toString(), width: 1),
            PosColumn(
              text: addon.price.toStringAsFixed(2),
              width: 2,
              styles: const PosStyles(align: PosAlign.right),
            ),
            PosColumn(
              text: addonTotal.toStringAsFixed(2),
              width: amountWidth,
              styles: const PosStyles(align: PosAlign.right),
            ),
          ]);
        }
      }
    }

    final double finalSubTotal = (order.subTotal > 0)
        ? order.subTotal
        : calculatedSubTotal;
    final double finalVat = vatType == 1
        ? 0.0
        : ((order.totalTax > 0) ? order.totalTax : calculatedTax);

    b += receiptRule;
    b += await _kv(g, "Sub Total", finalSubTotal.toStringAsFixed(2), kw: 6);

    if (AppState.cmpTaxType == 1) {
      b += await _kv(g, "VAT", finalVat.toStringAsFixed(2), kw: 6);
    } else if (!isVatDisabled) {
      final double finalCgst = order.totalCgst > 0
          ? order.totalCgst
          : (finalVat / 2);
      final double finalSgst = order.totalSgst > 0
          ? order.totalSgst
          : (finalVat / 2);
      // Show a % only when every line has the same rate.
      final String pct = taxRates.length == 1
          ? "(${_fmtPct(taxRates.first / 2)}%)"
          : "";
      b += await _kv(g, "CGST$pct", finalCgst.toStringAsFixed(2), kw: 6);
      b += await _kv(g, "SGST$pct", finalSgst.toStringAsFixed(2), kw: 6);
    }

    if (discount > 0) {
      b += await _kv(g, "Discount", "-${discount.toStringAsFixed(2)}", kw: 6);
    }
    if (roundOff != 0) {
      b += await _kv(g, "Round Off", roundOff.toStringAsFixed(2), kw: 6);
    }

    final bool isOnlineOrPaid =
        !order.isUnsynced || order.status.value == OrderStatus.paid;

    double netTotal;
    if (netTotalOverride != null) {
      netTotal = netTotalOverride;
    } else if (isCompliment) {
      netTotal = 0.0;
    } else if (vatType == 0) {
      // Tax-exclusive
      netTotal = (finalSubTotal + finalVat - discount + roundOff)
          .clamp(0, double.infinity)
          .toDouble();
    } else if (isOnlineOrPaid) {
      // Tax-inclusive, discount already baked into totalAmount
      netTotal = (order.totalAmount + roundOff)
          .clamp(0, double.infinity)
          .toDouble();
    } else {
      netTotal = (order.totalAmount - discount + roundOff)
          .clamp(0, double.infinity)
          .toDouble();
    }

    b += await _kv(g, "NET TOTAL", netTotal.toStringAsFixed(2), kw: 6);
    b += receiptRule;

    if (splitShares.isNotEmpty) {
      b += await _kv(g, "Split between", "${splitShares.length} guests", kw: 6);
      final sharesByAmount = <String, int>{};
      for (final share in splitShares) {
        final amount = share.toStringAsFixed(2);
        sharesByAmount.update(amount, (count) => count + 1, ifAbsent: () => 1);
      }
      if (sharesByAmount.length == 1) {
        b += await _kv(g, "Per person", sharesByAmount.keys.single, kw: 6);
      } else {
        for (final entry in sharesByAmount.entries) {
          final label = entry.value == 1 ? "1 guest" : "${entry.value} guests";
          b += await _kv(g, label, entry.key, kw: 6);
        }
      }
      b += receiptRule;
    } else if (!isCompliment && _upiAvailable) {
      b += _upiQrBytes(g, amount: netTotal, note: invoiceLabel);
    }

    const footerStyle = PosStyles(align: PosAlign.center);
    b += g.text('Thank You!', styles: footerStyle);
    if (_paperSize == PaperSize.mm58) {
      b += g.text('We truly appreciate', styles: footerStyle);
      b += g.text('your visit.', styles: footerStyle);
    } else {
      b += g.text('We truly appreciate your visit.', styles: footerStyle);
    }
    b += _cutTight();
    return b;
  }

  // ──────────────────────────────────────────────────────────────────────


  // ──────────────────────────────────────────────────────────────────────
  // KOT
  // ──────────────────────────────────────────────────────────────────────
  OrderItem _copyItem(
    OrderItem i, {
    int? quantity,
    bool? isRemoved,
    List<AddonModel>? selectedAddons,
    String? notes,
  }) {
    return OrderItem(
      subId: i.subId,
      product: i.product,
      unit: i.unit,
      selectedAddons: selectedAddons ?? i.selectedAddons,
      addonParentPrdId: i.addonParentPrdId,
      addonParentUnitId: i.addonParentUnitId,
      unitId: i.unitId,
      tokenPrinterId: i.tokenPrinterId,
      isRemoved: isRemoved ?? i.isRemoved,
      addonSubIdMap: i.addonSubIdMap,
      quantity: quantity ?? i.quantity,
      priceAtOrder: i.priceAtOrder,
      isKotModified: i.isKotModified,
      cgstRate: i.cgstRate,
      sgstRate: i.sgstRate,
      notes: notes ?? i.notes,
    );
  }

  List<AddonModel> _copyAddons(List<AddonModel> addons) {
    return addons.map((a) {
      final copy = AddonModel(
        id: a.id,
        subId: a.subId,
        prdId: a.prdId,
        prdaddon_flags: a.prdaddon_flags,
        name: a.name,
        price: a.price,
        unitDisplay: a.unitDisplay,
        unitId: a.unitId,
        taxCatId: a.taxCatId,
        taxPer: a.taxPer,
        unitBaseQty: a.unitBaseQty,
        initialQty: a.quantity.value,
        isDefault: a.isDefault,
        freeQty: a.freeQty,
        flags: a.flags,
      );
      copy.quantity.value = a.quantity.value;
      return copy;
    }).toList();
  }

  List<AddonModel> _consolidateAddons(
    List<AddonModel> addons, {
    required bool preservePrices,
  }) {
    final map = <(int, int?, double?), AddonModel>{};
    for (final a in addons) {
      if (a.quantity.value <= 0) continue;
      final key = preservePrices
          ? (a.prdId, a.unitId, a.price)
          : (a.prdId, null, null);
      if (map.containsKey(key)) {
        map[key]!.quantity.value += a.quantity.value;
      } else {
        final copy = AddonModel(
          id: a.id,
          subId: a.subId,
          prdId: a.prdId,
          prdaddon_flags: a.prdaddon_flags,
          name: a.name,
          price: a.price,
          unitDisplay: a.unitDisplay,
          unitId: a.unitId,
          taxCatId: a.taxCatId,
          taxPer: a.taxPer,
          unitBaseQty: a.unitBaseQty,
          initialQty: a.quantity.value,
          isDefault: a.isDefault,
          freeQty: a.freeQty,
          flags: a.flags,
        );
        copy.quantity.value = a.quantity.value;
        map[key] = copy;
      }
    }
    return map.values.toList();
  }

  Map<(String, int, String), OrderItem> _mergeItemsByProduct(
    Iterable<OrderItem> items, {
    bool preserveAddonPrices = false,
    bool preserveNotes = true,
  }) {
    final map = <(String, int, String), OrderItem>{};
    for (final i in items) {
      final k = (i.product.id, i.unitId ?? i.unit.unitId, preserveNotes ? i.notes : '');
      final existing = map[k];
      if (existing == null) {
        map[k] = _copyItem(
          i,
          selectedAddons: _consolidateAddons(
            i.selectedAddons,
            preservePrices: preserveAddonPrices,
          ),
        );
      } else {
        final combinedAddons = _consolidateAddons(
          [...existing.selectedAddons, ...i.selectedAddons],
          preservePrices: preserveAddonPrices,
        );
        map[k] = _copyItem(
          existing,
          quantity: existing.quantity + i.quantity,
          selectedAddons: combinedAddons,
        );
      }
    }
    return map;
  }

  Future<bool> printKOT(
    OrderModel order, {
    List<OrderItem>? oldItems,
    bool suppressDuplicates = true,
    bool checkConnections = false,
    bool includeReceipt = false,
    void Function(String message)? onMissingAssignment,
  }) async {
    debugPrint("--- START KOT PRINTING ---");

    final List<OrderItem> itemsToPrint = [];
    final bool isUpdate = oldItems != null && oldItems.isNotEmpty;

    if (!isUpdate) {
      itemsToPrint.addAll(_originalKitchenItems(order));
    } else {
      final oldMap = _mergeItemsByProduct(
        oldItems.where((i) => !i.isRemoved && i.quantity > 0),
      );
      final newMap = _mergeItemsByProduct(
        order.items.where((i) => !i.isRemoved && i.quantity > 0),
      );

      debugPrint("OLD PRODUCT KEYS: ${oldMap.keys.toList()}");
      debugPrint("NEW PRODUCT KEYS: ${newMap.keys.toList()}");

      for (final key in {...oldMap.keys, ...newMap.keys}) {
        final oldItem = oldMap[key];
        final newItem = newMap[key];

        if (oldItem == null && newItem != null) {
          // Brand new product added to the order
          itemsToPrint.add(newItem);
          debugPrint("🆕 NEW: ${newItem.product.name} x${newItem.quantity}");
        } else if (newItem == null && oldItem != null) {
          // Product removed entirely from the order
          itemsToPrint.add(_copyItem(oldItem, isRemoved: true));
          debugPrint("❌ REMOVED: ${oldItem.product.name} x${oldItem.quantity}");
        } else if (oldItem != null && newItem != null) {
          final int diff = newItem.quantity - oldItem.quantity;

          // Calculate addon deltas
          final oldAddonMap = <String, AddonModel>{
            for (final a in oldItem.selectedAddons) '${a.prdId}': a,
          };
          final newAddonMap = <String, AddonModel>{
            for (final a in newItem.selectedAddons) '${a.prdId}': a,
          };

          final List<AddonModel> addedAddons = [];
          final List<AddonModel> removedAddons = [];

          for (final aKey in {...oldAddonMap.keys, ...newAddonMap.keys}) {
            final oldA = oldAddonMap[aKey];
            final newA = newAddonMap[aKey];
            final int oldQ = oldA?.quantity.value ?? 0;
            final int newQ = newA?.quantity.value ?? 0;
            final int aDiff = newQ - oldQ;

            if (aDiff > 0 && newA != null) {
              final copy = AddonModel(
                id: newA.id,
                subId: newA.subId,
                prdId: newA.prdId,
                prdaddon_flags: newA.prdaddon_flags,
                name: newA.name,
                price: newA.price,
                unitDisplay: newA.unitDisplay,
                unitId: newA.unitId,
                taxCatId: newA.taxCatId,
                taxPer: newA.taxPer,
                unitBaseQty: newA.unitBaseQty,
                initialQty: aDiff,
                freeQty: newA.freeQty,
                flags: newA.flags,
              );
              copy.quantity.value = aDiff;
              addedAddons.add(copy);
            } else if (aDiff < 0 && oldA != null) {
              final copy = AddonModel(
                id: oldA.id,
                subId: oldA.subId,
                prdId: oldA.prdId,
                prdaddon_flags: oldA.prdaddon_flags,
                name: oldA.name,
                price: oldA.price,
                unitDisplay: oldA.unitDisplay,
                unitId: oldA.unitId,
                taxCatId: oldA.taxCatId,
                taxPer: oldA.taxPer,
                unitBaseQty: oldA.unitBaseQty,
                initialQty: -aDiff,
                freeQty: oldA.freeQty,
                flags: oldA.flags,
              );
              copy.quantity.value = -aDiff;
              removedAddons.add(copy);
            }
          }

          if (diff > 0) {
            // Main item increased: print delta quantity with added addons
            itemsToPrint.add(
              _copyItem(
                newItem,
                quantity: diff,
                selectedAddons: addedAddons,
              ),
            );
            debugPrint("⬆️ +$diff ${newItem.product.name} (with ${addedAddons.length} added addons)");
          } else if (diff < 0) {
            // Main item decreased
            itemsToPrint.add(
              _copyItem(
                oldItem,
                quantity: -diff,
                selectedAddons: removedAddons,
                isRemoved: true,
              ),
            );
            debugPrint("⬇️ ${-diff} removed ${oldItem.product.name}");
          } else {
            // Same main item quantity, but addons changed
            if (addedAddons.isNotEmpty) {
              itemsToPrint.add(
                _copyItem(
                  newItem,
                  quantity: 0, // Only addon added
                  selectedAddons: addedAddons,
                ),
              );
              debugPrint("➕ Addons added to ${newItem.product.name}: ${addedAddons.map((a) => a.name).join(', ')}");
            }
            if (removedAddons.isNotEmpty) {
              itemsToPrint.add(
                _copyItem(
                  oldItem,
                  quantity: 0, // Only addon removed
                  selectedAddons: removedAddons,
                  isRemoved: true,
                ),
              );
              debugPrint("➖ Addons removed from ${oldItem.product.name}: ${removedAddons.map((a) => a.name).join(', ')}");
            }
          }
        }
      }
    }

    if (checkConnections) {
      return _distributeToPrinters(
        order,
        itemsToPrint,
        status: isUpdate ? 'Modified' : 'Original',
        checkConnections: true,
        includeReceipt: includeReceipt,
        allowPartialRouting: true,
        onMissingAssignment: onMissingAssignment,
      );
    }

    if (itemsToPrint.isEmpty) {
      debugPrint("No new items or changes to print.");
      return true;
    }

    // Duplicate-call guard (map is a class field so it actually persists)
    final now = DateTime.now();
    _lastKotPrint.removeWhere(
          (_, t) => now.difference(t) > const Duration(minutes: 1),
    );
    final sig = jsonEncode([
      order.id,
      order.invNo,
      for (final item in itemsToPrint)
        [
          item.product.id,
          item.unitId ?? item.unit.unitId,
          item.quantity,
          item.isRemoved,
          item.notes,
          for (final addon in item.selectedAddons)
            [addon.prdId, addon.unitId, addon.quantity.value],
        ],
    ]);
    final last = _lastKotPrint[sig];
    if (suppressDuplicates && last != null &&
        now.difference(last) < const Duration(seconds: 3)) {
      debugPrint("⚠️ Duplicate KOT call suppressed for order ${order.id}");
      return true;
    }
    debugPrint("📋 Total items to print: ${itemsToPrint.length}");
    final printed = await _distributeToPrinters(
      order,
      itemsToPrint,
      status: isUpdate ? "Modified" : "Original",
      allowPartialRouting: true,
      onMissingAssignment: onMissingAssignment,
    );
    if (printed && suppressDuplicates) _lastKotPrint[sig] = now;
    return printed;
  }

  Future<bool> printCancelledOrder(
    OrderModel order, {
    bool checkConnections = false,
  }) async {
    debugPrint("--- PRINTING CANCELLED ORDER ---");
    final cancelledItems = order.items
        .map((i) => _copyItem(i, isRemoved: true))
        .toList();
    return _distributeToPrinters(
      order,
      cancelledItems,
      status: 'CANCELLED',
      checkConnections: checkConnections,
    );
  }

  ({Map<String, List<OrderItem>> groups,
    Map<String, TokenPrinterAssignment> assignmentByAddress,
    List<({OrderItem item, String label})> unrouted}) _routeKitchenItems(
    List<OrderItem> items,
  ) {
    final groups = <String, List<OrderItem>>{};
    final assignmentByAddress = <String, TokenPrinterAssignment>{};
    final unrouted = <({OrderItem item, String label})>[];

    for (final item in items) {
      final tokenId = _resolveTokenPrinterId(item);
      if (tokenId == null || tokenId == 0) {
        unrouted.add((item: item, label: item.product.name));
        continue;
      }

      final assignment = tokenPrinterAssignments.firstWhereOrNull(
        (assignment) => assignment.tokenPrinterId == tokenId,
      );
      final address = assignment?.printerAddress.value ?? '';
      if (assignment == null || address.isEmpty) {
        unrouted.add((item: item, label: '${item.product.name} (token $tokenId)'));
        continue;
      }
      final destination = _isBluetoothAssignment(assignment)
          ? _resolveBluetoothAddress(address)
          : address;
      groups.putIfAbsent(destination, () => []).add(item);
      assignmentByAddress[destination] = assignment;
    }
    return (
      groups: groups,
      assignmentByAddress: assignmentByAddress,
      unrouted: unrouted,
    );
  }

  /// Builds the normal ESC/POS output without reserving invoices or sending jobs.
  Future<List<({String? station, int width, List<int> bytes})>> buildOrderPrintPreview(
    OrderModel order, {
    required bool kitchen,
  }) async {
    final invoice = await _resolveInvoiceLabel(order, allocateIfMissing: false);
    final profile = await _getProfile();
    final width = _dots;
    if (!kitchen) {
      final isSale = order.status.value == OrderStatus.paid;
      return [
        (
          station: null,
          width: width,
          bytes: await _buildReceiptBytes(
            order,
            profile,
            invoiceLabel: invoice,
            isBill: !isSale,
            isSale: isSale,
            customerName: order.customerName ?? order.tableName,
            discount: order.discount,
            roundOff: order.roundOff,
            splitShares: const [],
          ),
        ),
      ];
    }

    final routes = _routeKitchenItems(_originalKitchenItems(order));
    return [
      for (final entry in routes.groups.entries)
        (
          station: routes.assignmentByAddress[entry.key]!.printerName.value,
          width: width,
          bytes: await _buildKotBytes(
            order,
            entry.value,
            profile,
            status: 'Original',
            invoiceLabel: invoice,
          ),
        ),
      if (routes.unrouted.isNotEmpty)
        (
          station: '',
          width: width,
          bytes: await _buildKotBytes(
            order,
            routes.unrouted.map((entry) => entry.item).toList(),
            profile,
            status: 'Original',
            invoiceLabel: invoice,
          ),
        ),
    ];
  }

  List<OrderItem> _originalKitchenItems(OrderModel order) => _mergeItemsByProduct(
    order.items.where((item) => !item.isRemoved && item.quantity > 0),
  ).values.toList();

  Future<bool> _distributeToPrinters(
      OrderModel order,
      List<OrderItem> items, {
        required String status,
        bool checkConnections = false,
        bool includeReceipt = false,
        bool allowPartialRouting = false,
        void Function(String message)? onMissingAssignment,
      }) async {
    debugPrint("📍 DISTRIBUTING - Status: $status, Items: ${items.length}");

    final routes = _routeKitchenItems(items);
    final groups = routes.groups;
    final assignmentByAddress = routes.assignmentByAddress;
    final unrouted = routes.unrouted.map((entry) => entry.label).toSet();

    final missingAssignment = unrouted.isEmpty
        ? null
        : 'No kitchen printer assigned for ${unrouted.join(', ')}. '
          'Assign a printer to the corresponding token in Printer Settings.';
    if (missingAssignment != null) {
      onMissingAssignment?.call(missingAssignment);
    }

    final canPrintPartial = allowPartialRouting && groups.isNotEmpty;
    if (checkConnections) {
      if (missingAssignment != null && !canPrintPartial) {
        showSafeSnackbar(
          'Kitchen printer required',
          missingAssignment,
          duration: const Duration(seconds: 6),
        );
        return false;
      }
      return _checkRequiredPrinterConnections(
        assignmentByAddress.values,
        includeReceipt: includeReceipt,
      );
    }

    final failedPrinters = <String>[];

    if (groups.isNotEmpty) {
      final invoiceLabel = await _resolveInvoiceLabel(order);
      final profile = await _getProfile();

      // Different printers print in parallel; Bluetooth jobs are serialised
      // by the lock inside _sendBytes.
      await Future.wait(
        groups.entries.map((entry) async {
          final address = entry.key;
          final a = assignmentByAddress[address]!;
          final type = a.printerType.value.isEmpty
              ? 'bluetooth'
              : a.printerType.value;

          _logKOTData(order, entry.value, status, type, address);

          final bytes = await _buildKotBytes(
            order,
            entry.value,
            profile,
            status: status,
            invoiceLabel: invoiceLabel,
          );

          final result = await _sendBytesDetailed(
            type: type,
            address: address,
            bytes: bytes,
            tag: 'KOT',
          );
          if (!result.ok) {
            final name = a.printerName.value;
            final target = name.isNotEmpty ? name : 'Kitchen printer';
            failedPrinters.add('$target: ${result.error}');
            _trackJob(
              orderId: order.id,
              kind: 'KOT',
              ok: false,
              type: type,
              address: address,
              name: a.printerName.value,
              bytes: bytes,
              error: result.error,
            );
          }
        }),
      );
    }

    // A kitchen reprint only resolves kitchen print issues.
    if (unrouted.isEmpty && failedPrinters.isEmpty && status == "Original") {
      _dropKind(order.id, 'KOT');
    }

    if (unrouted.isNotEmpty || failedPrinters.isNotEmpty) {
      if (missingAssignment != null) {
        _addIssue(
          order.id,
          PrintIssue(
            kind: 'KOT',
            target: unrouted.join(', '),
            message: missingAssignment,
            at: DateTime.now(),
          ),
        );
      }
      final msg = [
        if (missingAssignment != null) missingAssignment,
        ...failedPrinters,
      ].join('\n');
      final anyPrinted = groups.length > failedPrinters.length;
      showSafeSnackbar(
        anyPrinted ? 'Kitchen tickets partially printed' : 'Kitchen ticket not printed',
        msg,
        duration: const Duration(seconds: 6),
      );
      return canPrintPartial && failedPrinters.isEmpty;
    }

    return true;
  }

  Future<List<int>> _buildKotBytes(
      OrderModel order,
      List<OrderItem> items,
      CapabilityProfile profile, {
        required String status,
        required String invoiceLabel,
      }) async {
    final g = Generator(_paperSize, profile);
    List<int> b = [];

    final removedItems = items.where((i) => i.isRemoved).toList();
    final newItems = items.where((i) => !i.isRemoved).toList();

    b += g.setGlobalFont(PosFontType.fontA);

    // HEADER
    b += await _textLine(
      g,
      "Token No : ${_tokenLabel(order, invoiceLabel)}",
      big: true,
    );
    b += g.text(
      "KITCHEN ORDER",
      styles: const PosStyles(align: PosAlign.center),
    );
    b += g.text(_hr);

    // ORDER INFO
    b += await _kv(g, "Order No:", invoiceLabel, kw: 6);
    b += await _kv(g, "Order type:", _orderTypeLabel(order), kw: 6);
    b += await _kv(
      g,
      "Order Time:",
      DateFormat('hh:mm a').format(order.orderTime),
      kw: 6,
    );
    if (order.captainName != null && order.captainName!.isNotEmpty) {
      b += await _kv(g, "Captain:", order.captainName!, kw: 6);
    }
    if (_isDineIn(order)) {
      b += await _kv(
        g,
        "Table:",
        "${order.tableName} (${order.chairNumber} Seats)",
        kw: 6,
      );
    }

    final itemWidth = _paperSize == PaperSize.mm58 ? 8 : 9;
    Future<List<int>> itemRow(String name, String quantity, {bool bold = false}) {
      return _nameRow(
        g,
        name,
        itemWidth,
        [
          PosColumn(
            text: quantity,
            width: 12 - itemWidth,
            styles: PosStyles(align: PosAlign.right, bold: bold),
          ),
        ],
        bold: bold,
      );
    }

    Future<void> section(List<OrderItem> list, {required bool removed}) async {
      if (list.isEmpty) return;

      final String title = removed
          ? (status == "CANCELLED"
          ? "ORDER CANCELLED"
          : "QUANTITY DECREASED / REMOVED")
          : (status == "Modified" ? "QUANTITY INCREASED / NEW" : "ORDER ITEMS");
      final String qtyTitle = removed
          ? (status == "CANCELLED" ? "Qty" : "Qty Removed")
          : (status == "Modified" ? "Qty Added" : "Qty");

      b += g.text(_dbl, styles: const PosStyles(bold: true));
      b += g.text(
        title,
        styles: PosStyles(
          align: PosAlign.center,
          bold: removed,
          height: PosTextSize.size2,
        ),
      );
      b += g.text(_dbl, styles: const PosStyles(bold: true));
      b += await itemRow("Item", qtyTitle, bold: removed);
      b += g.text(_hr);

      for (final item in list) {
        if (item.quantity > 0) {
          b += await itemRow(
            _printableItemName(item.product.name),
            "${item.quantity} ${item.unit.unitDisplay}",
            bold: removed,
          );
        } else {
          // If only addons were added/removed without changing parent item qty
          b += await _line(
            g,
            "${_printableItemName(item.product.name)} (Add-on update)",
            "",
            bold: removed,
          );
        }
        final notes = item.notes.trim();
        if (notes.isNotEmpty) {
          b += await _printTextBlock(g, "NOTE: $notes", bold: true);
        }
        for (final addon in item.selectedAddons) {
          if (addon.quantity.value <= 0) continue;
          b += await itemRow(
            "  ${removed ? '-' : '+'} ${_printableItemName(addon.name)}",
            "${addon.quantity.value} ${addon.unitDisplay}",
          );
        }
      }
    }

    await section(removedItems, removed: true);
    await section(newItems, removed: false);

    // TOTAL ON TABLE / ACTIVE SUMMARY FOR MODIFIED ORDERS
    if (status == "Modified") {
      final activeMerged = _mergeItemsByProduct(
        order.items.where((i) => !i.isRemoved && i.quantity > 0),
        preserveNotes: false,
      );
      if (activeMerged.isNotEmpty) {
        b += g.text(_hr);
        b += g.text(
          "--- CURRENT ORDER TOTAL ---",
          styles: const PosStyles(
            align: PosAlign.center,
            bold: true,
          ),
        );
        b += g.setStyles(const PosStyles(align: PosAlign.left));
        for (final item in activeMerged.values) {
          b += await itemRow(
            _printableItemName(item.product.name),
            "${item.quantity} ${item.unit.unitDisplay}",
          );
          for (final addon in item.selectedAddons) {
            if (addon.quantity.value <= 0) continue;
            b += await itemRow(
              "  * ${_printableItemName(addon.name)}",
              "${addon.quantity.value} ${addon.unitDisplay}",
            );
          }
        }
      }
    }

    // FOOTER
    b += g.text(_dbl, styles: const PosStyles(bold: true));
    b += g.text(
      "*** Kitchen Copy ***",
      styles: const PosStyles(align: PosAlign.center),
    );
    b += _cutTight();
    return b;
  }

  void _logKOTData(
      OrderModel order,
      List<OrderItem> items,
      String status,
      String printerType,
      String address,
      ) {
    final buffer = StringBuffer();
    buffer.writeln("🖨️ ===== KOT PRINT START =====");
    buffer.writeln("Printer Type : $printerType");
    buffer.writeln("Printer Addr : $address");
    buffer.writeln("Status       : $status");
    buffer.writeln("Inv No       : ${order.invNo}");
    buffer.writeln("Token No     : ${order.tokenNo}");
    buffer.writeln("Order Type   : ${_orderTypeLabel(order)}");
    if (_isDineIn(order)) {
      buffer.writeln(
        "Table        : ${order.tableName} (${order.chairNumber} Seats)",
      );
    }
    buffer.writeln(
      "Date         : ${DateFormat('dd/MM/yyyy HH:mm:ss').format(order.createdAt)}",
    );
    buffer.writeln("------------------------------------------");

    for (var item in items) {
      final itemName = item.isRemoved
          ? "[REMOVED] ${item.product.name}"
          : item.product.name;
      buffer.writeln("$itemName  -> ${item.quantity} ${item.unit.unitDisplay}");
      if (item.notes.isNotEmpty) buffer.writeln("   NOTE: ${item.notes}");
      for (var addon in item.selectedAddons) {
        if (addon.quantity.value <= 0) continue;
        buffer.writeln(
          "   + ${addon.name} -> ${addon.quantity.value} ${addon.unitDisplay}",
        );
      }
    }

    buffer.writeln("------------------------------------------");
    buffer.writeln("🖨️ ===== KOT PRINT END =====");
    debugPrint(buffer.toString());
  }
}

class _Cell {
  final String text;
  final int width; // out of 12
  final TextAlign align;
  const _Cell(this.text, this.width, this.align);
}