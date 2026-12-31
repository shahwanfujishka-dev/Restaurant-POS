import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart' hide Response, ScreenType;
import 'package:intl/intl.dart';
import '../../../data/services/api_endpoints.dart';
import '../../../data/services/api_services.dart';
import '../../../data/services/database_helper.dart';
import '../../../data/services/sync_service.dart';
import '../../../data/utils/AppState.dart';
import '../../../routes/app_pages.dart';
import '../../cart/controller/cart_controller.dart';
import '../../../../helper/screen_type.dart';

enum SyncPurpose { branch, login, manual }

enum SyncStage { connection, tables, menu, workspace, finalizing }

class SyncController extends GetxController {
  final ApiService _apiService = Get.find<ApiService>();
  final DatabaseHelper _dbHelper = DatabaseHelper.instance;

  final isCaptain = AppState.isCaptain;
  SyncController({SyncPurpose? purpose, this.inline = false})
      : purpose = purpose ?? (Get.arguments is SyncPurpose
            ? Get.arguments as SyncPurpose
            : SyncPurpose.manual);

  final SyncPurpose purpose;
  final bool inline;

  static Future<bool> prepareUserLogin() async {
    if (!await AppState.hasBranchCatalog()) return false;
    final controller = SyncController(purpose: SyncPurpose.login, inline: true)
      .._reuseCatalog = true;
    try {
      await Get.find<SyncService>().runMasterSync(controller._downloadMasterData);
      return true;
    } catch (error) {
      log('Opening sync screen to retry user data', error: error);
      return false;
    } finally {
      controller.onDelete();
    }
  }
  bool _reuseCatalog = false;
  final stage = SyncStage.connection.obs;
  final progress = 0.0.obs;
  final statusMessage = 'initializing_sync'.tr.obs;
  bool _running = false;
  Timer? _retryTimer;
  final _requests = <CancelToken>{};
  Completer<void>? _retryGate;
  Object? _requestFailure;
  final slowRequests = 0.obs;
  final retrySeconds = 0.obs;
  final reconnectingRequests = 0.obs;
  int _retryDelay = 2;
  final syncedCount = 0.obs;
  final totalCount = 0.obs;

  final hasError = false.obs;
  final isComplete = false.obs;

  @override
  void onReady() {
    super.onReady();
    if (isClosed) return;
    _setOrientation();
    _clearCartState();
    unawaited(startSync());
  }

  @override
  void onClose() {
    _stopRequests();
    super.onClose();
  }

  void _clearCartState() {
    try {
      if (Get.isRegistered<CartController>()) {
        final cart = Get.find<CartController>();
        cart.stopEditing();
      }
    } catch (e) {
      log("SyncController: Error clearing cart state: $e");
    }
  }

  void _setOrientation() {
    if (ScreenType.isMobile()) {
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

  Future<void> _fetchAddonsPaginated(DatabaseHelper staging, int userId) {
    var totalFetched = 0;
    return SyncService.downloadMasterPages(
      staging,
      ApiEndpoints.getProductUnitsAndAddons,
      'bulk_product_units',
      (path, {required data}) => _postForSync(
        path,
        data: {if (userId > 0) 'usr_id': userId, ...data},
      ),
      (page, _) async {
        await staging.insertBulkProductUnits(page);
        totalFetched += page.length;
        progress.value =
            (0.90 + (totalFetched / (totalFetched + 1000)) * 0.09).clamp(
              0.90,
              0.99,
            );
      },
      onPage: (partNo) {
        statusMessage.value = 'fetching_addons_page'.trParams({
          'page': (partNo + 1).toString(),
        });
      },
    );
  }

  Future<void> startSync() async {
    if (_running || isClosed) return;
    _running = true;
    _requestFailure = null;
    _retryDelay = 2;
    hasError.value = false;
    isComplete.value = false;
    progress.value = 0.0;
    stage.value = SyncStage.connection;
    syncedCount.value = 0;
    totalCount.value = 0;
    statusMessage.value = 'fetching_data'.tr;

    try {
      if (purpose == SyncPurpose.branch) {
        await prepareBranch();
        if (!isClosed) Get.offAllNamed(Routes.AUTH);
        return;
      }
      _reuseCatalog = purpose == SyncPurpose.login && await AppState.hasBranchCatalog();
      await Get.find<SyncService>().runMasterSync(_downloadMasterData);
      if (isClosed) return;
      progress.value = 1.0;
      isComplete.value = true;
      if (!_reuseCatalog) {
        await Future<void>.delayed(const Duration(milliseconds: 1400));
      }
      if (!isClosed) {
        Get.offAllNamed(Routes.HOME);
      }
    } catch (error, stackTrace) {
      if (isClosed) return;
      final failure = _requestFailure ?? error;
      log("Master sync failed", error: failure, stackTrace: stackTrace);
      final rateLimited = failure is DioException && failure.response?.statusCode == 429;
      if (purpose == SyncPurpose.branch && !rateLimited) {
        // Some servers require an employee ID even for shared endpoints.
        // Avoid immediately retrying a rejected branch request on login.
        Get.offAllNamed(Routes.AUTH, arguments: SyncPurpose.branch);
        return;
      }
      hasError.value = true;
    } finally {
      _running = false;
    }
  }

  void retryNow() {
    if (_retryGate == null) return;
    _retryTimer?.cancel();
      final gate = _retryGate!;
    _retryGate = null;
    retrySeconds.value = 0;
    gate.complete();
  }

  void _stopRequests() {
    retryNow();
    for (final token in _requests) {
      token.cancel();
    }
  }

  Future<void> _waitToReconnect() {
    final existing = _retryGate;
    if (existing != null) return existing.future;

    final gate = _retryGate = Completer<void>();
    final delay = _retryDelay;
    retrySeconds.value = delay;
    _retryDelay = (_retryDelay * 2).clamp(2, 30).toInt();
    _retryTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (timer.tick >= delay) {
        retryNow();
      } else {
        retrySeconds.value = delay - timer.tick;
      }
    });
    return gate.future;
  }

  bool _isConnectionFailure(Object error) =>
      error is TimeoutException ||
      (error is DioException &&
          (error.type == DioExceptionType.connectionError ||
              error.type == DioExceptionType.connectionTimeout ||
              error.type == DioExceptionType.sendTimeout ||
              error.type == DioExceptionType.receiveTimeout ||
              (error.type == DioExceptionType.unknown &&
                  (error.error is SocketException || error.error is HttpException))));

  Future<Response> _postForSync(
    String path, {
    required Map<String, dynamic> data,
    bool optional = false,
  }) async {
    var reconnecting = false;
    try {
      while (!isClosed && _requestFailure == null) {
        final gate = _retryGate;
        if (gate != null) {
          await gate.future;
          continue;
        }

        final token = CancelToken();
        _requests.add(token);
        var isSlow = false;
        final warning = Timer(const Duration(seconds: 5), () {
          isSlow = true;
          slowRequests.value++;
        });

        try {
          return await _apiService.postForMasterSync(
            path,
            data: data,
            cancelToken: token,
          );
        } catch (error) {
          if (optional || token.isCancelled || isClosed) rethrow;
          if (inline || purpose == SyncPurpose.branch || !_isConnectionFailure(error)) {
            _requestFailure = error;
            _stopRequests();
            rethrow;
          }
          token.cancel();
          if (!reconnecting) {
            reconnecting = true;
            reconnectingRequests.value++;
          }
          log("Sync request will retry: $path", error: error);
        } finally {
          _requests.remove(token);
          warning.cancel();
          if (isSlow) slowRequests.value--;
        }
        await _waitToReconnect();
      }
      throw _requestFailure ?? StateError('Sync screen closed');
    } finally {
      if (reconnecting) {
        reconnectingRequests.value--;
        if (reconnectingRequests.value == 0) _retryDelay = 2;
      }
    }
  }

  Set<int> _priceGroups(List<dynamic> areas) => {
    0,
    for (final area in areas)
      int.tryParse('${area['ra_prcgrp_id']}') ?? 0,
  };

  List<Map<String, dynamic>> _favorites(List<dynamic> rows) {
    final favorites = <Map<String, dynamic>>[];
    for (final json in rows) {
      final id = json['fav_id'] ?? json['favp_id'] ?? json['id'];
      if (id == null) continue;
      favorites.add({
        'id': id,
        'name': json['fav_name'] ?? json['favp_name'] ?? json['name'] ?? '',
        'image': json['fav_img_url'] ?? json['favp_img_url'] ?? json['image'] ?? '',
      });
    }
    return favorites;
  }

  Future<void> prepareBranch() async {
    if (purpose != SyncPurpose.branch) throw StateError('Expected branch sync');
    final scope = AppState.branchScope;
    final token = AppState.branchToken;
    void checkBranch() {
      if (scope == null || AppState.branchScope != scope || isClosed ||
          AppState.branchToken != token || AppState.isLoggedIn || AppState.isChangingUser) {
        throw StateError('Branch changed during download');
      }
    }

    checkBranch();
    await _dbHelper.replaceMasterCatalog((staging) async {
      await _downloadShared(staging);
      final date = _today;
      final snapshot = <String, dynamic>{'scope': scope, 'date': date};
      // Tables and favorites also determine which menu pages to download.
      final metadata = await Future.wait([
        _postForSync(ApiEndpoints.getTables, data: {}),
        _postForSync(ApiEndpoints.listFavorites, data: {}),
      ]);
      final areas = SyncService.masterRows(metadata[0]);
      final names = SyncService.masterRows(metadata[1]);
      final groups = _priceGroups(areas);
      final favorites = _favorites(names);
      // Only a server declaration can authorize reuse across employees.
      // Older servers omit this list and keep employee-authenticated requests.
      final shared = metadata[0].data['branch_shared_endpoints'];
      bool allowed(String path) => shared is List && shared.contains(path);
      if (allowed(ApiEndpoints.getTables)) snapshot[ApiEndpoints.getTables] = areas;
      if (allowed(ApiEndpoints.listFavorites)) snapshot[ApiEndpoints.listFavorites] = names;
      await _downloadMenu(staging, groups, favorites);
      await _fetchAddonsPaginated(staging, 0);
      // Keep optional requests sequential. A rejected endpoint can be fetched
      // with the employee token without throwing away the shared catalog.
      for (final path in _workspacePaths.skip(2).where(allowed)) {
        checkBranch();
        try {
          final response = await _postForSync(path, data: {
            if (path == ApiEndpoints.listSoldOrders) 'date': date,
          }, optional: true);
          final rows = response.data['data'];
          if (rows is List || (path == ApiEndpoints.getUpiSettings && rows is Map)) {
            snapshot[path] = rows;
          }
        } catch (error) {
          checkBranch();
          log('Deferring $path until employee login', error: error);
          if (error is DioException && error.response?.statusCode == 429) break;
        }
      }
      await staging.saveSetting(DatabaseHelper.branchWorkspaceKey, jsonEncode(snapshot));
      await staging.saveSetting(DatabaseHelper.branchCatalogKey, scope!);
    }, fullRefresh: true, checkSession: checkBranch);
  }

  Future<void> _downloadMasterData() async {
    late final List<dynamic> soldOrders;
    await Get.find<SyncService>().refreshMasterCatalog((staging) async {
      soldOrders = await _downloadCatalog(staging);
    }, fullRefresh: true, userOnly: _reuseCatalog, isCancelled: () => isClosed);
    if (isClosed) return;
    if (isCaptain) {
      stage.value = SyncStage.workspace;
      statusMessage.value = 'sync_saving_orders'.tr;
    }
    await _dbHelper.cacheSoldOrders(soldOrders, historyStart: DatabaseHelper.currentPaidHistoryStart);
    stage.value = SyncStage.finalizing;
    statusMessage.value = 'sync_finishing'.tr;
    unawaited(_cacheSoldOrderDetails(soldOrders));
  }

  Future<void> _downloadShared(DatabaseHelper staging) async {
    final (_, _, apiResults) = await (
      SyncService.downloadMasterCategories(staging, _postForSync),
      SyncService.downloadMasterCustomers(
        staging,
        _postForSync,
        replaceCustomers: true,
      ),
      Future.wait([
        _postForSync(
          ApiEndpoints.getVatType,
          data: {"part_no": 0, "limit": 500, "sync_time": ""},
        ),
        _postForSync(
          ApiEndpoints.downloadUnits,
          data: {"part_no": 0, "limit": "", "sync_time": ""},
        ),
        _postForSync(
          ApiEndpoints.downloadStockUnitRates,
          data: {"part_no": 0, "limit": "", "sync_time": ""},
        ),
      ]),
    ).wait;
    final vatResponse = apiResults[0];
    if (vatResponse.statusCode == 200) {
      final data = vatResponse.data['data'];
      if (data is Map && data['vat_type'] != null) {
        await staging.saveSetting('vat_type', data['vat_type'].toString());
      }
    }
    await staging.insertUnits(SyncService.masterRows(apiResults[1]));
    await staging.insertStockUnitRates(SyncService.masterRows(apiResults[2]));
  }
  static const _workspacePaths = [
    ApiEndpoints.getTables,
    ApiEndpoints.listFavorites,
    ApiEndpoints.getBranchCashAccounts,
    ApiEndpoints.getBranchBankAccounts,
    ApiEndpoints.listSoldOrders,
    ApiEndpoints.getCaptains,
    ApiEndpoints.getUpiSettings,
  ];

  String get _today => DateFormat('yyyy-MM-dd').format(DateTime.now());

  Future<Map<String, dynamic>> _branchWorkspace() async {
    if (!_reuseCatalog) return {};
    final saved = await _dbHelper.getSetting(DatabaseHelper.branchWorkspaceKey);
    if (saved == null) return {};
    try {
      final snapshot = jsonDecode(saved) as Map<String, dynamic>;
      if (snapshot['scope'] != AppState.branchScope) return {};
      if (snapshot['date'] != _today) snapshot.remove(ApiEndpoints.listSoldOrders);
      return snapshot;
    } on FormatException {
      return {};
    }
  }

  Future<List<dynamic>> _downloadCatalog(DatabaseHelper staging) async {
    final int userId = int.tryParse(AppState.userId) ?? 0;
    final snapshot = await _branchWorkspace();
    final (_, apiResults) = await (
      _reuseCatalog ? Future<void>.value() : _downloadShared(staging),
      Future.wait([
        for (final path in _workspacePaths)
          if (snapshot.containsKey(path))
            Future.value(Response<dynamic>(
              requestOptions: RequestOptions(path: path),
              statusCode: 200,
              data: {'data': snapshot[path]},
            ))
          else
            _postForSync(path, data: {
              'usr_id': userId,
              if (path == ApiEndpoints.listSoldOrders) 'date': _today,
            }),
      ]),
    ).wait;

    progress.value = 0.10;
    statusMessage.value = 'processing_metadata'.tr;

    final tablesResponse = apiResults[0];
    final cashAccResponse = apiResults[2];
    final bankAccResponse = apiResults[3];
    final soldOrdersResponse = apiResults[4];
    final captainsResponse = apiResults[5];
    final upiResponse = apiResults[6];

    if (upiResponse.statusCode == 200) {
      var upiData = upiResponse.data['data'];
      if (upiData is List && upiData.isNotEmpty) upiData = upiData.first;
      if (upiData != null && upiData is Map) {
        int upiEnable = int.tryParse(upiData['as_upi_enable'].toString()) ?? 0;
        final upiId = upiData['as_upi_id']?.toString() ?? '';
        await staging.saveSetting('as_upi_enable', upiEnable.toString());
        await staging.saveSetting('as_upi_id', upiId);
      }
    }

    if (captainsResponse.statusCode == 200) {
      final captainsData = SyncService.masterRows(captainsResponse);
      await staging.insertCaptains(captainsData.cast<Map<String, dynamic>>());
    }


    if (cashAccResponse.statusCode == 200) {
      final List<dynamic> data = cashAccResponse.data['data'] ?? [];
      await staging.insertLedgers(data.cast<Map<String, dynamic>>(), 'cash');
    }
    if (bankAccResponse.statusCode == 200) {
      final List<dynamic> data = bankAccResponse.data['data'] ?? [];
      await staging.insertLedgers(data.cast<Map<String, dynamic>>(), 'bank');
    }


    final areasData = SyncService.masterRows(tablesResponse);
    final favorites = _favorites(SyncService.masterRows(apiResults[1]));

    stage.value = SyncStage.tables;
    statusMessage.value = 'sync_saving_tables'.tr;
    await Future.wait([
      staging.insertAreas(areasData.cast<Map<String, dynamic>>()),
      staging.insertFavorites(favorites),
    ]);

    if (!_reuseCatalog) {
      await _downloadMenu(staging, _priceGroups(areasData), favorites);
      stage.value = SyncStage.finalizing;
      statusMessage.value = 'finalizing_addons'.tr;
      progress.value = 0.90;
      await _fetchAddonsPaginated(staging, userId);
    }
    return soldOrdersResponse.data['data'] as List? ?? [];
  }

  Future<void> _downloadMenu(
    DatabaseHelper staging,
    Set<int> priceGroupIds,
    List<Map<String, dynamic>> favorites,
  ) async {
    progress.value = 0.15;

    stage.value = SyncStage.menu;
    statusMessage.value = 'processing_metadata'.tr;
    final categories = await staging.getCategories();
    final posCategories = categories.where((c) => c['cat_pos'] == "1").toList();
    totalCount.value = priceGroupIds.length *
        (1 + posCategories.length + favorites.length);
    syncedCount.value = 0;

    await _syncProductsParallel(staging, posCategories, priceGroupIds, favorites);
  }

  // Receipt previews can be fetched on demand when reprinting.
  Future<void> _cacheSoldOrderDetails(List<dynamic> soldOrders) async {
    final session = AppState.sessionVersion;
    for (final orders in _chunked(soldOrders, 5)) {
      if (AppState.sessionVersion != session || !AppState.isLoggedIn) return;
      await Future.wait(orders.map((order) async {
        final invNo = order['sales_odr_inv_no'];
        if (invNo != null) await _fetchAndCacheSoldOrderDetails(invNo);
      }));
    }
  }

  Future<void> _fetchAndCacheSoldOrderDetails(dynamic invNo) async {
    try {
      final int userId = int.tryParse(AppState.userId) ?? 0;
      final response = await _apiService.postForMasterSync(
        ApiEndpoints.getSoldOrderDetails,
        data: {
          "usr_id": userId,
          "sales_odr_inv_no": invNo,
          "is_reprint": 1,
          "cmp_tax": AppState.cmpTaxType,
        },
      );

      if (response.statusCode == 200 && AppState.isLoggedIn &&
          userId.toString() == AppState.userId) {
        final data = response.data['data'];
        if (data != null && data['preview'] != null) {
          final preview = data['preview'];
          final String serverId = (preview['sales_odr_id'] ?? '').toString();
          if (serverId.isNotEmpty) {
            await _dbHelper.updateOrderStatusByUuid(
              serverId,
              'paid',
              payload: jsonEncode(preview),
              isSynced: 1,
              invNo: invNo.toString(),
              serverId: serverId,
            );
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _syncProductsParallel(
    DatabaseHelper staging,
    List<Map<String, dynamic>> posCategories,
    Set<int> priceGroupIds,
    List<Map<String, dynamic>> favorites,
  ) async {
    final pgList = priceGroupIds.toList();
    final chunks = _chunked(pgList, 2);
    for (final chunk in chunks) {
      await Future.wait(
        chunk.map((pgId) async {
          await _syncProductsForPriceGroup(staging, pgId, posCategories, favorites);
        }),
      );
    }
  }

  Future<void> _syncProductsForPriceGroup(
    DatabaseHelper staging,
    int pgId,
    List<Map<String, dynamic>> posCategories,
    List<Map<String, dynamic>> favorites,
  ) async {
    statusMessage.value = 'syncing_products_pg'.trParams({'pgId': pgId.toString()});

    await _fetchAndInsertProducts(staging, pgId: pgId);
    _updateProgress();

    final catChunks = _chunked(posCategories, 2);
    for (var chunk in catChunks) {
      await Future.wait(
        chunk.map((cat) async {
          final catId = cat['id'] as String;
          if (catId.isNotEmpty) {
            await _fetchAndInsertProducts(staging, pgId: pgId, catId: catId, forceCatId: catId);
            _updateProgress();
          }
        }),
      );
    }

    for (var fav in favorites) {
      final dynamic fId = fav['id'] ?? fav['fav_id'] ?? fav['favp_id'];
      final int favId = fId is int ? fId : int.tryParse(fId.toString()) ?? 0;
      if (favId > 0) await _fetchAndInsertProducts(staging, pgId: pgId, favId: favId);
      _updateProgress();
    }
  }

  void _updateProgress() {
    syncedCount.value++;
    if (totalCount.value > 0) {
      progress.value = 0.15 + (0.75 * syncedCount.value / totalCount.value);
    }
  }

  Future<void> _fetchAndInsertProducts(DatabaseHelper staging, {
    required int pgId,
    String? catId,
    String? forceCatId,
    int? favId,
  }) async {
    final requestData = <String, dynamic>{
      if (purpose != SyncPurpose.branch) "usr_id": int.tryParse(AppState.userId) ?? 0,
      "price_group_id": pgId,
      "keyword": "",
    };
    if (catId != null) requestData["category_id"] = int.tryParse(catId) ?? 0;
    if (favId != null) requestData["fav_id"] = favId;

    final res = await SyncService.downloadMasterProductList(
      staging,
      requestData,
      _postForSync,
    );

    final rawData = SyncService.masterRows(res);
    if (rawData.isEmpty) return;

    final String baseUrl = res.data['url']?.toString() ?? "";
    final List<Map<String, dynamic>> products = [];
    final List<String> favoriteProductIds = [];

    for (int i = 0; i < rawData.length; i++) {
      final json = rawData[i];
      final String prdId = (json['prd_id'] ?? '').toString();
      String imgUrl = json['prd_img_url']?.toString() ?? '';
      if (imgUrl.isNotEmpty && baseUrl.isNotEmpty && !imgUrl.startsWith('http')) {
        imgUrl = baseUrl + imgUrl;
      }

      products.add({
        'id': prdId,
        'price_group_id': pgId,
        'name': (json['prd_name'] ?? '').toString(),
        'category_id': forceCatId ?? (json['prd_cat_id'] ?? '').toString().trim(),
        'price': (json['sale_rate'] as num? ?? 0.0).toDouble(),
        'prd_tax': (json['prd_tax'] as num? ?? 0.0).toDouble(),
        'image': imgUrl,
        'unit_display': (json['unit_display'] ?? '').toString(),
        'tax_cat_id': (json['prd_tax_cat_id'] as num? ?? 0).toInt(),
        'tax_per': (json['tax_per'] as num? ?? 0.0).toDouble(),
        'is_veg': int.tryParse(json['prd_is_veg']?.toString() ?? "0") ?? 0,
        'sort_order': i,
      });
      if (favId != null) favoriteProductIds.add(prdId);
    }
    await staging.insertProducts(products, insertMissing: favId != null);
    if (favId != null && favoriteProductIds.isNotEmpty) {
      await staging.insertFavoriteProducts(favId, pgId, favoriteProductIds);
    }
  }

  List<List<T>> _chunked<T>(List<T> list, int size) {
    final chunks = <List<T>>[];
    for (int i = 0; i < list.length; i += size) {
      final end = (i + size < list.length) ? i + size : list.length;
      chunks.add(list.sublist(i, end));
    }
    return chunks;
  }
}
