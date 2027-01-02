import 'dart:async';
import 'helper/snackbar_helper.dart' show posMessengerKey;
import 'dart:developer';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'app/widgets/startup_splash.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:path/path.dart' show join;
import 'package:sqflite/sqflite.dart' as mobile_sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'app/data/Device_Roles/device_roles.dart';
import 'app/data/services/api_debug_log.dart';
import 'app/data/services/api_endpoints.dart';
import 'app/data/services/api_services.dart';
import 'app/data/services/database_helper.dart';
import 'app/data/services/local_hub_network.dart';
import 'app/data/services/local_hub_server.dart';
import 'app/data/services/sync_service.dart';
import 'app/data/translations/app_translations.dart';
import 'app/data/utils/AppState.dart';
import 'app/widgets/backup_health_view.dart';
import 'app/widgets/database_recovery_app.dart';
import 'app/routes/app_pages.dart';
import 'app/theme/app_theme.dart';
import 'app/theme/theme_controller.dart';

final Stopwatch? _startupClock = kReleaseMode ? null : (Stopwatch()..start());

void _markStartup(String phase) {
  final clock = _startupClock;
  if (clock != null) debugPrint('POS_STARTUP $phase ${clock.elapsedMilliseconds}');
}

void main() async {
  _markStartup('begin');
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const StartupSplash());
  // GetStorage().erase();
  final crashReporting = _initializeCrashReporting();
  // Read preferences and resolve the legacy mobile path before switching to FFI.
  final (_, legacyMobileDatabasesPath) = await (
    GetStorage.init(),
    Platform.isAndroid || Platform.isIOS
        ? mobile_sqflite.getDatabasesPath()
        : Future<String?>.value(),
  ).wait;
  _markStartup('storage_ready');

  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  final databasesPath =
      legacyMobileDatabasesPath ?? await databaseFactoryFfi.getDatabasesPath();
  const inspectPlaintext =
      kDebugMode && bool.fromEnvironment('POS_INSPECT_PLAINTEXT_DB');
  DatabaseHelper.configureDatabasesDirectory(
    kDebugMode && !inspectPlaintext
        ? join(databasesPath, 'debug-encrypted')
        : databasesPath,
    inspectPlaintextInDebug: inspectPlaintext,
  );

  try {
    if (DatabaseHelper.supportsRecovery && AppState.databaseRecoveryRequested) {
      await DatabaseHelper.instance.rollbackInterruptedRecovery();
      await crashReporting;
      runApp(DatabaseRecoveryApp(
        allowContinue: true,
        onRestored: () async {
          await AppState.clearDatabaseRecoveryRequest();
          await _startNormalApp();
        },
      ));
      return;
    }
    await DatabaseHelper.instance.verifyStartupDatabase();
    _markStartup('database');
  } catch (error, stackTrace) {
    await crashReporting;
    log('Local database startup failed', error: error, stackTrace: stackTrace);
    runApp(DatabaseRecoveryApp(onRestored: _startNormalApp));
    return;
  }
  await _startNormalApp(crashReporting: crashReporting);
}

Future<void> _initializeCrashReporting() async {
  if (Platform.isMacOS) {
    final resources = File(Platform.resolvedExecutable).parent.parent;
    final config = File('${resources.path}/Resources/GoogleService-Info.plist');
    if (!await config.exists()) {
      _markStartup('firebase_skipped');
      return;
    }
  }
  try {
    await Firebase.initializeApp();
    await FirebaseCrashlytics.instance.setCrashlyticsCollectionEnabled(!kDebugMode);

    if (!kDebugMode) {
      FlutterError.onError = FirebaseCrashlytics.instance.recordFlutterFatalError;
      PlatformDispatcher.instance.onError = (error, stack) {
        FirebaseCrashlytics.instance.recordError(error, stack, fatal: true);
        return true;
      };
    }
  } catch (e) {
    debugPrint("Firebase/Crashlytics setup: $e");
  }

  _markStartup('firebase');
}

Future<bool> _checkStartupSession(String baseUrl) async {
  if (!AppState.isLoggedIn) return false;
  _markStartup('session_begin');
  var sessionExpired = false;
  final tempDio = Dio(
    BaseOptions(
      baseUrl: baseUrl,
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 10),
    ),
  );
  try {
    ApiDebugLog.attachTo(tempDio);
    final response = await tempDio.post(
      ApiEndpoints.checkActiveApp,
      data: {'usr_id': int.tryParse(AppState.userId) ?? AppState.userId},
      options: Options(headers: {'mobileapptoken': AppState.token}),
    ).timeout(const Duration(seconds: 12));
    final body = response.data;
    final status = body is Map ? body['status'] : null;
    sessionExpired = status != null && status.toString() != '200';
  } on DioException catch (e) {
    final status = e.response?.statusCode;
    sessionExpired = status == 401 || status == 403;
    log("Main: Session check failed: ${e.type}");
  } on TimeoutException {
    log('Main: Session check reached the startup deadline');
  } finally {
    tempDio.close(force: true);
  }
  _markStartup('session_check');
  return sessionExpired;
}

Future<void> _startLocalHub() async {
  _markStartup('hub_begin');
  if (DeviceConfig.isLocal && DeviceConfig.isServer) {
    try {
      await LocalHubServer.instance.start();
    } on LocalHubConflict catch (error) {
      await LocalHubServer.configureClient(error.peer);
    } catch (error) {
      debugPrint('Main: Failed to start LocalHubServer: $error');
    }
  }
  _markStartup('local_hub');
}

Future<void> _startNormalApp({Future<void>? crashReporting}) async {
  final storage = GetStorage();
  final savedLang = storage.read('app_language') ?? 'en';
  final initialLocale = savedLang == 'ar' ? const Locale('ar', 'AR') : const Locale('en', 'US');
  final apiService = Get.put(ApiService(), permanent: true);

  // Resolve the host role and session before starting any background sync.
  final (sessionExpired, _, requiresSync, _) = await (
    _checkStartupSession(apiService.baseUrl),
    _startLocalHub(),
    AppState.isLoggedIn ? AppState.requiresMasterSync() : Future.value(false),
    crashReporting ?? Future<void>.value(),
  ).wait;
  _markStartup('startup_checks_done');
  if (sessionExpired) await AppState.expireUserSession();
  final initialRoute = !AppState.isLoggedIn
      ? AppPages.INITIAL
      : requiresSync ? Routes.SYNC : Routes.HOME;
  Get.put(SyncService(), permanent: true);
  final themeController = Get.put(ThemeController(), permanent: true);

  if (AppState.isLoggedIn && AppState.upiId.isEmpty) {
    final dbUpi = await DatabaseHelper.instance.getSetting('as_upi_id');
    if (dbUpi != null && dbUpi.isNotEmpty) {
      storage.write('as_upi_id', dbUpi);
      log("Main: Restored UPI ID from Database: $dbUpi");
    }
    final dbUpiEnable = await DatabaseHelper.instance.getSetting(
      'as_upi_enable',
    );
    if (dbUpiEnable != null) {
      storage.write('as_upi_enable', int.tryParse(dbUpiEnable) ?? 0);
    }
  }
  if (sessionExpired) {
    storage.write('session_expired_flag', true);
  }
  WidgetsBinding.instance.addPostFrameCallback((_) {
    _markStartup('initial_route_frame');
    _startupClock?.stop();
  });
  runApp(MyApp(initialRoute: initialRoute, themeController: themeController, initialLocale: initialLocale));
}

class MyApp extends StatelessWidget {
  final String initialRoute;
  final ThemeController themeController;
  final Locale initialLocale;

  const MyApp({
    super.key,
    required this.initialRoute,
    required this.themeController,
    this.initialLocale = const Locale('en', 'US'),
  });

  @override
  Widget build(BuildContext context) {
    return ScreenUtilInit(
      designSize: const Size(360, 812),
      minTextAdapt: true,
      splitScreenMode: true,
      builder: (context, child) {
        return Obx(
          () => GetMaterialApp(
            scaffoldMessengerKey: posMessengerKey,
            title: 'FujiDine',
            debugShowCheckedModeBanner: false,
            initialRoute: initialRoute,
            builder: (_, navigator) => BackupWarning(child: navigator!),
            getPages: AppPages.routes,
            theme: AppTheme.lightTheme,
            darkTheme: AppTheme.darkTheme,
            themeMode: themeController.isDark.value
                ? ThemeMode.dark
                : ThemeMode.light,
            translations: AppTranslations(),
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            supportedLocales: const [Locale('en', 'US'), Locale('ar', 'AR')],
            locale: initialLocale,
            fallbackLocale: const Locale('en', 'US'),
            defaultTransition: Transition.fade,
            transitionDuration: const Duration(milliseconds: 200),
          ),
        );
      },
    );
  }
}
