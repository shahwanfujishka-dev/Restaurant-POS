import 'dart:convert';
import 'dart:io';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get_core/src/get_main.dart';
import 'package:get/get_instance/src/extension_instance.dart';
import 'package:get/get_navigation/src/extension_navigation.dart';
import 'package:get/get_rx/src/rx_types/rx_types.dart';
import 'package:get/get_state_manager/src/simple/get_controllers.dart';
import 'package:get_storage/get_storage.dart';

import '../../../../helper/snackbar_helper.dart';
import '../../../data/services/api_endpoints.dart';
import '../../../data/services/api_services.dart';
import '../../../data/utils/AppState.dart';
import '../../../routes/app_pages.dart';
import 'sync_controller.dart';

class AuthController extends GetxController {
  final isPasswordVisible = false.obs;
  final storage = GetStorage();
  final ApiService _apiService = Get.find<ApiService>();

  final serverUrl = ''.obs;
  final companyCode = ''.obs;
  final branchId = ''.obs;
  final branchName = ''.obs;
  final branchDisplayName = ''.obs;
  final branchAddress = ''.obs;
  final branchMob = ''.obs;
  final branchVat = ''.obs;
  final branchPhNo = ''.obs;
  final isVerified = false.obs;
  final isEditingBranchCode = false.obs;
  final isLoading = false.obs;

  final TextEditingController usernameController = TextEditingController();
  final TextEditingController passwordController = TextEditingController();
  final TextEditingController qrCodeController = TextEditingController();

  @override
  void onInit() {
    super.onInit();
    _loadStoredConfig();
    _checkSessionExpired();
  }

  void setOrientation({required bool isMobile}) {
    if (isMobile) {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
      ]);
    } else {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
  }

  void _checkSessionExpired() {
    if (storage.read('session_expired_flag') == true) {
      storage.remove('session_expired_flag');
      Future.delayed(const Duration(milliseconds: 500), () {
        Get.dialog(
          AlertDialog(
            title: const Text("Session Expired"),
            content: const Text(
              "Your session has expired or the app has been deactivated. Please login again.",
            ),
            actions: [
              TextButton(onPressed: () => Get.back(), child: const Text("OK")),
            ],
          ),
          barrierDismissible: false,
        );
      });
    }
  }

  void _loadStoredConfig() {
    serverUrl.value = storage.read('base_url') ?? '';
    companyCode.value = storage.read('company_code') ?? '';
    branchId.value = storage.read('branch_id')?.toString() ?? '';
    branchName.value = storage.read('branch_name') ?? '';
    branchDisplayName.value = storage.read('branch_display_name') ?? '';
    branchAddress.value = storage.read('branch_address') ?? '';
    branchPhNo.value = storage.read('branch_phone') ?? '';
    branchMob.value = storage.read('branch_mob') ?? '';
    branchVat.value = storage.read('branch_tin') ?? '';
    _checkVerificationStatus();
  }

  void _checkVerificationStatus() {
    if (AppState.branchToken.isNotEmpty && serverUrl.value.isNotEmpty) {
      isVerified.value = true;
    } else {
      isVerified.value = false;
    }
  }

  String getBranchInfo() {
    if (companyCode.value.isEmpty) return "No branch selected";
    return "${companyCode.value} - ${branchName.value}";
  }

  void togglePasswordVisibility() {
    isPasswordVisible.value = !isPasswordVisible.value;
  }

  Future<void> scanBranch() async {
    if (isLoading.value) return;
    final config = await Get.toNamed<dynamic>(Routes.QrScann);
    if (config is Map<String, dynamic> && !isClosed) {
      await updateBranchConfig(config);
    }
  }

  Future<void> processQrValue(String rawValue) async {
    final trimmed = rawValue.trim();
    if (trimmed.isEmpty) return;

    // Safety check: If it looks like a file path, ignore it
    if (trimmed.startsWith('/') || trimmed.startsWith('C:\\')) {
      debugPrint("⚠️ Ignoring suspected file path input: $trimmed");
      return;
    }

    try {
      String decodedString = trimmed;

      if (!trimmed.startsWith('{')) {
        try {
          final decodedBytes = base64Decode(trimmed);
          decodedString = utf8.decode(decodedBytes);
        } catch (_) {
          // If base64 decode fails, we keep decodedString as trimmed and let jsonDecode handle it
        }
      }

      if (!decodedString.startsWith('{')) {
        throw const FormatException("Invalid JSON format");
      }

      final parsed = jsonDecode(decodedString);

      if (parsed is Map<String, dynamic>) {
        await updateBranchConfig(parsed);
      } else {
        showSafeSnackbar("Error", "Invalid configuration format");
      }
    } catch (e) {
      debugPrint("❌ Manual Entry Error: $e");
      // Only show snackbar if it's not a background/empty trigger
      if (trimmed.length > 5) {
        showSafeSnackbar("Error", "Invalid configuration code");
      }
    }
  }

  Future<void> updateBranchConfig(Map<String, dynamic> config) async {
    final String url = (config['server_url'] ?? config['servel_url'] ?? '')
        .toString()
        .trim();
    final String code = (config['company_code'] ?? '').toString().trim();
    final String bId = config['branch_id']?.toString().trim() ?? '';
    final branchNumber = int.tryParse(bId);
    final server = Uri.tryParse(url);

    if (server == null ||
        (server.scheme != 'http' && server.scheme != 'https') ||
        server.host.isEmpty ||
        code.isEmpty ||
        branchNumber == null) {
      showSafeSnackbar("Error", "Invalid Branch Configuration");
      return;
    }

    // Prevent double-trigger (scanner/onChanged/paste firing twice)
    if (isLoading.value) return;

    debugPrint(
      'CONFIG APPLY: url=$url code=$code bId=$bId\n${StackTrace.current}',
    );

    isLoading.value = true;

    bool verified = false;

    try {
      final DeviceInfoPlugin deviceInfo = DeviceInfoPlugin();
      Map<String, dynamic> deviceData = {};
      String deviceToken = "";

      if (Platform.isAndroid) {
        final AndroidDeviceInfo androidInfo = await deviceInfo.androidInfo;
        deviceData = {
          "model": androidInfo.model,
          "brand": androidInfo.brand,
          "device": androidInfo.device,
          "version": androidInfo.version.release,
        };
        deviceToken = androidInfo.id;
      } else if (Platform.isIOS) {
        final IosDeviceInfo iosInfo = await deviceInfo.iosInfo;
        deviceData = {
          "name": iosInfo.name,
          "model": iosInfo.model,
          "systemName": iosInfo.systemName,
          "systemVersion": iosInfo.systemVersion,
        };
        deviceToken = iosInfo.identifierForVendor ?? "ios_device";
      } else if (Platform.isMacOS) {
        final MacOsDeviceInfo macInfo = await deviceInfo.macOsInfo;
        deviceData = {
          "model": macInfo.model,
          "computerName": macInfo.computerName,
          "osRelease": macInfo.osRelease,
        };
        deviceToken = macInfo.systemGUID ?? "macos_device";
      } else if (Platform.isWindows) {
        final WindowsDeviceInfo windowsInfo = await deviceInfo.windowsInfo;
        deviceData = {
          "computerName": windowsInfo.computerName,
          "numberOfCores": windowsInfo.numberOfCores,
          "systemMemoryInMegabytes": windowsInfo.systemMemoryInMegabytes,
        };
        deviceToken = windowsInfo.deviceId;
      }

      final response = await _apiService.verifyBranch(
        url,
        data: {
          "branch_id": branchNumber,
          "company_code": code,
          "device_details": jsonEncode([deviceData]),
          "device_token": deviceToken,
        },
      );

      if (response.statusCode == 200 && response.data != null) {
        final dynamic responseData = response.data;
        Map<String, dynamic>? branchData;

        if (responseData is List && responseData.isNotEmpty) {
          branchData = responseData[0];
        } else if (responseData is Map<String, dynamic>) {
          if (responseData.containsKey('data')) {
            final dynamic dataField = responseData['data'];
            if (dataField is List && dataField.isNotEmpty) {
              branchData = dataField[0];
            } else if (dataField is Map<String, dynamic>) {
              branchData = dataField;
            }
          } else {
            branchData = responseData;
          }
        }

        final String token = branchData?['token'] ?? '';

        if (branchData != null && token.isNotEmpty) {
          final String bName = branchData['branch_name'] ?? '';
          final String bDisName = branchData['branch_display_name'] ?? '';
          final String bAddress = branchData['branch_address'] ?? '';
          final String? bPhoto = branchData['photo']?.toString().trim();
          final String bMob = branchData['branch_mob'] ?? '';
          final String bPh = branchData['branch_phone'] ?? '';
          final String bTin = branchData['branch_tin'] ?? '';
          final int taxType = branchData['cmp_tax_type'] ?? 1;
          debugPrint("✅ Branch Display Name: $bDisName");

          final changedBranch = AppState.serverUrl != url ||
              AppState.companyCode != code || branchId.value != bId;
          if (changedBranch && AppState.branchToken.isNotEmpty) {
            if (!await AppState.prepareBranchChange()) {
              showSafeSnackbar("Unsynced sales", "Sync sales on the previous branch first.");
              return;
            }
          }
          // Persist everything (awaited so nothing is lost on a debug stop)
          await storage.write('base_url', url);
          await storage.write('company_code', code);
          await storage.write('branch_id', bId);
          await storage.write('branch_name', bName);
          await storage.write('branch_display_name', bDisName);
          await storage.write('branch_address', bAddress);
          await storage.write('branch_photo', bPhoto);
          await storage.write('branch_mob', bMob);
          await storage.write('branch_phone', bPh);
          await storage.write('branch_tin', bTin);
          await storage.write('branch_token', token);
          await storage.write('cmp_tax_type', taxType);

          serverUrl.value = url;
          companyCode.value = code;
          branchId.value = bId;
          branchName.value = bName;
          branchDisplayName.value = bDisName;
          branchAddress.value = bAddress;
          branchMob.value = bMob;
          branchPhNo.value = bPh;
          branchVat.value = bTin;

          verified = true;
          isVerified.value = true;
          isEditingBranchCode.value = false;
          showSafeSnackbar("✓ Verified", "Branch verified: $code");
          qrCodeController.clear();
          Get.offAllNamed(Routes.SYNC, arguments: SyncPurpose.branch);
        }
      }

      if (!verified) {
        showSafeSnackbar("Error", "Branch verification failed");
      }
    } catch (e) {
      debugPrint("❌ Verification Error: $e");
      showSafeSnackbar("Error", "Verification failed");
    } finally {
      isLoading.value = false;
    }
  }

  Future<void> login() async {
    if (isLoading.value) return;

    final username = usernameController.text.trim();
    final password = passwordController.text.trim();

    if (username.isEmpty || password.isEmpty) {
      showSafeSnackbar("Error", "Please enter username and password");
      return;
    }

    isLoading.value = true;

    try {
      final DeviceInfoPlugin deviceInfo = DeviceInfoPlugin();
      String systemId = "";

      if (Platform.isAndroid) {
        final AndroidDeviceInfo androidInfo = await deviceInfo.androidInfo;

        final id = androidInfo.id;
        final deviceName = "${androidInfo.manufacturer} ${androidInfo.model}";

        systemId = "$id - $deviceName";
      } else if (Platform.isIOS) {
        final IosDeviceInfo iosInfo = await deviceInfo.iosInfo;

        final id = iosInfo.identifierForVendor ?? "ios_device";
        final deviceName = iosInfo.utsname.machine; // or use name if available

        systemId = "$id - $deviceName";
      } else if (Platform.isMacOS) {
        final MacOsDeviceInfo macInfo = await deviceInfo.macOsInfo;

        final id = macInfo.systemGUID ?? "macos_device";
        final deviceName = macInfo.model;

        systemId = "$id - $deviceName";
      } else if (Platform.isWindows) {
        final WindowsDeviceInfo windowsInfo = await deviceInfo.windowsInfo;
        systemId = "${windowsInfo.deviceId} - ${windowsInfo.computerName}";
      }
      final requestBody = {
        "company_code": companyCode.value,
        "usr_email": username,
        "usr_password": password,
        "system_id": systemId,
      };
      final response = await _apiService.post(
        ApiEndpoints.login,
        data: requestBody,
      );
      debugPrint("📥 STATUS CODE: ${response.statusCode}");
      debugPrint("Branch Name: ${AppState.branchDisName}");

      if (response.statusCode == 200 && response.data != null) {
        final data = response.data;

        if (data['status'] == 200) {
          debugPrint("✅ LOGIN SUCCESS");

          final profile = data['profile'];
          if (profile is! Map<String, dynamic>) {
            throw StateError('Login response is missing the user profile');
          }
          // Upgrades and interrupted branch downloads may lack a snapshot.
          if (Get.arguments != SyncPurpose.branch &&
              AppState.branchScope != null && !await AppState.hasBranchCatalog()) {
            final sync = SyncController(purpose: SyncPurpose.branch);
            try {
              await sync.prepareBranch();
            } catch (error) {
              debugPrint('Using authenticated catalog sync: $error');
            } finally {
              sync.onDelete();
            }
          }
          try {
            await AppState.updateSession(profile: profile);
          } on PendingSalesSignInError catch (pending) {
            final discard = await Get.dialog<bool>(
              AlertDialog(
                title: const Text('Unsynced sales on this device'),
                content: Text(
                  '${pending.message}\n\n'
                  'Discarding deletes these orders and payments from the '
                  'active database without syncing them.',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Get.back(result: false),
                    child: const Text('Keep sales'),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.red,
                    ),
                    onPressed: () => Get.back(result: true),
                    child: const Text('Discard sales and sign in'),
                  ),
                ],
              ),
            );
            if (discard != true || isClosed) return;
            await AppState.updateSession(
              profile: profile,
              confirmedDiscardCount: pending.count,
            );
          }
          passwordController.clear();
          debugPrint("Branch Disp: ${AppState.branchDisName}");
          final ready = await SyncController.prepareUserLogin();
          if (!isClosed) {
            if (ready) {
              Get.offAllNamed(Routes.HOME);
            } else {
              Get.offAllNamed(Routes.SYNC, arguments: SyncPurpose.login);
            }
          }
        } else {
          debugPrint("❌ API ERROR: ${data['error']}");

          showSafeSnackbar("Error", data['error'] ?? "Login failed");
        }
      }
    } catch (e, stackTrace) {
      debugPrint("❌ LOGIN EXCEPTION: $e");
      debugPrint("📌 STACKTRACE: $stackTrace");

      showSafeSnackbar("Error", e is StateError ? e.message : "Login failed");
    } finally {
      isLoading.value = false;
    }
  }
}
