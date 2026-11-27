import 'package:tatuzin/modules/clientes/data/central_checkout_credit.dart';
import 'package:tatuzin/modules/vendas/data/sqlite_sale_repository.dart';
import 'package:tatuzin/modules/vendas/domain/entities/checkout_input.dart';

import 'support/sale_inventory_test_support.dart' show buildSimpleCartItem;
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tatuzin/app/core/app_context/app_operational_context.dart';
import 'package:tatuzin/app/core/config/app_environment.dart';
import 'package:tatuzin/app/core/database/app_database.dart';
import 'package:tatuzin/app/core/database/table_names.dart';
import 'package:tatuzin/app/core/network/endpoint_config.dart';
import 'package:tatuzin/app/core/network/real/real_api_client.dart';
import 'package:tatuzin/app/core/session/app_session.dart';
import 'package:tatuzin/app/core/session/app_user.dart';
import 'package:tatuzin/app/core/session/auth_token_storage.dart';
import 'package:tatuzin/app/core/session/company_context.dart';
import 'package:tatuzin/app/core/sync/app_snapshot_hydrator.dart';
import 'package:tatuzin/app/core/sync/operational_sync_projection_applier.dart';
import 'package:tatuzin/app/core/sync/operational_sync_remote_datasource.dart';
import 'package:tatuzin/app/core/sync/operational_sync_runner.dart';
import 'package:tatuzin/app/core/sync/real_app_snapshot_remote_datasource.dart';
import 'package:tatuzin/app/core/sync/real_operational_sync_remote_datasource.dart';
import 'package:tatuzin/app/core/sync/sqlite_operational_sync_queue_repository.dart';
import 'package:tatuzin/modules/caixa/data/sqlite_cash_repository.dart';
import 'package:tatuzin/modules/categorias/data/sqlite_category_repository.dart';
import 'package:tatuzin/modules/clientes/data/sqlite_client_repository.dart';
import 'package:tatuzin/modules/fiado/data/sqlite_fiado_repository.dart';
import 'package:tatuzin/modules/fiado/domain/entities/fiado_payment_input.dart';
import 'package:tatuzin/modules/fornecedores/data/sqlite_supplier_repository.dart';
import 'package:tatuzin/modules/produtos/data/sqlite_product_repository.dart';
import 'package:tatuzin/modules/vendas/domain/entities/sale_enums.dart';

class _Credentials extends Fake implements AuthTokenStorage {
  _Credentials(this.actor);
  final Map<String, dynamic> actor;
  @override
  Future<String> readAccessToken() async => actor['token'] as String;
  @override
  Future<AuthClientContext> readClientContext() async => AuthClientContext(
    clientType: 'mobile',
    clientInstanceId: actor['client'] as String,
  );
}

class _Transport extends http.BaseClient {
  final delegate = http.Client();
  bool offline = false, loseResponse = false;
  Future<void> Function()? beforePush;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    expect(request.url.host, '127.0.0.1');
    if (offline) throw const SocketException('offline');
    final push = request.url.path.endsWith('/sync/push');
    if (push) await beforePush?.call();
    final response = await delegate.send(request);
    if (push && loseResponse) {
      loseResponse = false;
      await response.stream.drain<void>();
      throw const SocketException('response lost after commit');
    }
    return response;
  }

  @override
  void close() => delegate.close();
}

class _Device {
  _Device(
    this.app,
    this.runner,
    this.transport,
    this.fiado,
    this.id,
    this.context,
  );
  final AppOperationalContext context;
  final AppDatabase app;
  final OperationalSyncRunner runner;
  final _Transport transport;
  final SqliteFiadoRepository fiado;
  final int id;
  static Future<_Device> start(
    String base,
    Map<String, dynamic> actor, {
    bool requireNote = true,
  }) async {
    final key = 'fiado-race-${actor['client']}';
    final app = AppDatabase.forIsolationKey(key);
    addTearDown(() async {
      await app.close();
      await AppDatabase.deleteDatabaseForIsolationKeyForTesting(key);
    });
    final context = AppOperationalContext(
      environment: const AppEnvironment.localDefault(),
      session: AppSession.localDefault().copyWith(
        scope: SessionScope.authenticatedRemote,
        company: CompanyContext(
          localId: null,
          remoteId: actor['companyId'] as String,
          displayName: 'Teste',
          legalName: 'Teste',
          documentNumber: null,
        ),
        clientInstanceId: actor['client'] as String,
        user: AppUser(
          localId: null,
          remoteId: actor['userId'] as String,
          displayName: 'Teste',
          email: null,
          roleLabel: 'Owner',
          kind: AppUserKind.remoteAuthenticated,
        ),
      ),
    );
    app.configureCashPolicy(context.session.company);
    app.configureCashEmployeeContext(context.session);
    final cash = SqliteCashRepository(app, context);
    await cash.applyEmployeeWorkspace(
      actor['workspace'] as Map<String, dynamic>,
    );
    final transport = _Transport();
    addTearDown(transport.close);
    final api = RealApiClient(
      EndpointConfig(baseUrl: Uri.parse(base).origin, apiVersion: 'api'),
      httpClient: transport,
    );
    addTearDown(transport.close);
    final credentials = _Credentials(actor);
    final categories = SqliteCategoryRepository(app);
    final runner = OperationalSyncRunner(
      queueRepository: SqliteOperationalSyncQueueRepository(app),
      remoteDataSource: RealOperationalSyncRemoteDataSource(
        apiClient: api,
        tokenStorage: credentials,
      ),
      snapshotRemoteDataSource: RealAppSnapshotRemoteDataSource(
        apiClient: api,
        tokenStorage: credentials,
      ),
      snapshotHydrator: SqliteAppSnapshotHydrator(
        categoryRepository: categories,
        supplierRepository: SqliteSupplierRepository(app),
        clientRepository: SqliteClientRepository(app),
        productRepository: SqliteProductRepository(
          app,
          categoryRepository: categories,
        ),
        cashRepository: cash,
      ),
      projectionApplier: SqliteOperationalSyncProjectionApplier(
        appDatabase: app,
        companyRemoteId: actor['companyId'] as String,
      ),
      shouldContinue: () => true,
      onCacheSnapshotChanged: () {},
    );
    final start = await runner.run(retryOnly: false);
    expect(
      start.isClean,
      isTrue,
      reason: start.lastPullError ?? start.lastSnapshotError,
    );
    final row = requireNote
        ? (await (await app.database).query(TableNames.fiado)).single
        : null;
    return _Device(
      app,
      runner,
      transport,
      SqliteFiadoRepository(app, context),
      row?['id'] as int? ?? 0,
      context,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  final raw = Platform.environment['TATUZIN_FIADO_TEST_FIXTURE'];
  final ledger =
      raw != null && (jsonDecode(raw) as Map)['ledgerCheckout'] == true;
  test(
    'dois checkouts reais offline reservam haver e o servidor aceita um único débito',
    () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previous);
      final fixture = jsonDecode(raw!) as Map<String, dynamic>;
      final devices = <_Device>[];
      for (final actor
          in (fixture['devices'] as List).cast<Map<String, dynamic>>()) {
        devices.add(
          await _Device.start(
            fixture['base'] as String,
            actor,
            requireNote: false,
          ),
        );
      }
      for (final device in devices) {
        final db = await device.app.database;
        final customer =
            (await db.query(TableNames.clientes)).single['id'] as int;
        final product =
            (await db.query(TableNames.produtos)).single['id'] as int;
        expect(await CentralCheckoutCredit.available(db, customer), 10000);
        device.transport.offline = true;
        await SqliteSaleRepository(device.app, device.context).completeCashSale(
          input: CheckoutInput(
            items: [
              buildSimpleCartItem(
                productId: product,
                productName: 'Produto com haver',
                quantityMil: 1000,
                availableStockMil: 10000,
                unitPriceCents: 7000,
              ),
            ],
            saleType: SaleType.cash,
            paymentMethod: PaymentMethod.pix,
            clientId: customer,
            customerCreditUsedCents: 7000,
          ),
        );
        expect(await CentralCheckoutCredit.available(db, customer), 3000);
        device.transport.offline = false;
      }
      final results = await Future.wait(
        devices.map((d) => d.runner.run(retryOnly: false)),
      );
      expect(
        results.fold<int>(0, (count, result) => count + result.conflictCount),
        greaterThanOrEqualTo(1),
      );
      for (final device in devices) {
        await device.runner.run(retryOnly: false, ignoreRetryBackoff: true);
        final db = await device.app.database;
        final customer =
            (await db.query(TableNames.clientes)).single['id'] as int;
        expect(await CentralCheckoutCredit.available(db, customer), 3000);
      }
    },
    skip: !ledger,
  );
  test(
    'duas filas offline convergem pelo sincronizador operacional',
    () async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previous);
      final f = jsonDecode(raw!) as Map<String, dynamic>;
      final devices = <_Device>[];
      for (final actor in (f['devices'] as List).cast<Map<String, dynamic>>()) {
        devices.add(await _Device.start(f['base'] as String, actor));
      }
      final a = devices.first, b = devices.last, order = f['order'];
      final conflict = order == 'conflict';
      final separate = f['separate'] == true;
      for (final device in devices) {
        final amount = conflict
            ? 7000
            : device == a
            ? 4000
            : 3000;
        device.transport.offline = true;
        final result = await device.fiado.registerPayment(
          FiadoPaymentInput(
            fiadoId: device.id,
            amountCents: amount,
            paymentMethod: PaymentMethod.pix,
          ),
        );
        expect(result.account.confirmedOpenCents, 10000);
        expect(result.account.openCents, 10000 - amount);
        expect(result.account.pendingCents, amount);
      }
      if (order == 'B-first') {
        final disconnected = await b.runner.run(retryOnly: false);
        expect(disconnected.failedCount, 1);
        final waiting = (await b.fiado.fetchDetail(b.id)).account;
        expect(waiting.pendingCents, 3000);
        expect(waiting.confirmedOpenCents, 10000);
        expect(waiting.openCents, 7000);
      }
      for (final device in devices) {
        device.transport.offline = false;
      }
      if (order == 'parallel' || conflict) {
        var waiting = 0;
        final gate = Completer<void>();
        for (final device in devices) {
          device.transport.beforePush = () async {
            if (++waiting == 2) gate.complete();
            await gate.future.timeout(const Duration(seconds: 8));
          };
        }
        final results = await Future.wait(
          devices.map((d) => d.runner.run(retryOnly: false)),
        );
        expect(waiting, 2);
        expect(
          results.fold<int>(0, (v, r) => v + r.conflictCount),
          conflict ? 1 : 0,
        );
        expect(
          results.every(
            (r) => r.failedCount == 0 && !r.pullFailed && !r.snapshotFailed,
          ),
          true,
        );
      } else {
        final sequence = order == 'B-first' ? [b, a] : [a, b];
        sequence.first.transport.loseResponse = order == 'A-first';
        final first = await sequence.first.runner.run(
          retryOnly: false,
          ignoreRetryBackoff: order == 'B-first',
        );
        expect(first.failedCount, order == 'A-first' ? 1 : 0);
        if (order == 'A-first') {
          final replay = await sequence.first.runner.run(
            retryOnly: false,
            ignoreRetryBackoff: true,
          );
          expect(replay.syncedCount, 1);
        }
        expect(
          (await sequence.last.runner.run(retryOnly: false)).isClean,
          true,
        );
      }
      var disputes = 0;
      String? contestedPayment;
      String? confirmedPayment;
      for (final device in devices) {
        for (var i = 0; i < 2; i++) {
          expect((await device.runner.run(retryOnly: false)).isClean, true);
        }
        final detail = await device.fiado.fetchDetail(device.id);
        expect(detail.account.confirmedOpenCents, 3000);
        expect(detail.account.openCents, 3000);
        expect(detail.account.pendingCents, 0);
        expect(detail.account.disputedCents, anyOf(0, 7000));
        if (detail.account.disputedCents > 0) disputes++;
        final db = await device.app.database;
        if (detail.account.disputedCents > 0) {
          final row = (await db.query(
            TableNames.operationalSyncEvents,
            where: "entity = 'fiadoReceipt' AND status = 'conflict'",
          )).single;
          final queue = SqliteOperationalSyncQueueRepository(device.app);
          for (final status in ['IGNORED', 'RESOLVED']) {
            final closed = OperationalSyncConflict(
              id: row['conflict_id'] as String,
              entity: 'fiadoReceipt',
              code: row['error_code'] as String,
              message: 'Conferência',
              status: status,
            );
            expect(
              await queue.clearResolvedConflictCache(conflicts: [closed]),
              0,
            );
          }
          expect(
            (await device.fiado.fetchDetail(device.id)).account.disputedCents,
            7000,
          );
        }
        final history = detail.entries
            .where((e) => e.entryType == 'pagamento')
            .toList();
        expect(
          history.length,
          conflict ? 1 + (detail.account.disputedCents > 0 ? 1 : 0) : 2,
        );
        expect(
          history.where((e) => e.syncStatus == 'conflict').length,
          detail.account.disputedCents > 0 ? 1 : 0,
        );
        expect(
          (await db.query(
            TableNames.clientes,
          )).single['saldo_devedor_centavos'],
          3000,
        );
        final moves = await db.query(
          TableNames.caixaMovimentos,
          where: "tipo_movimento='recebimento_fiado'",
        );
        if (separate) {
          final ownMovement = (await db.query(
            TableNames.operationalSyncEvents,
            where: "entity = 'fiadoReceipt'",
          )).single;
          final payload =
              jsonDecode(ownMovement['payload_json'] as String) as Map;
          expect(
            moves.where(
              (movement) => movement['uuid'] == payload['cashMovementUuid'],
            ),
            hasLength(1),
          );
        } else {
          expect(moves.length, history.length);
        }
        if (separate) {
          confirmedPayment = history
              .singleWhere(
                (entry) =>
                    entry.syncStatus == 'accepted' ||
                    entry.syncStatus == 'duplicate',
              )
              .uuid;
          if (detail.account.disputedCents > 0) {
            contestedPayment = history
                .singleWhere((entry) => entry.syncStatus == 'conflict')
                .uuid;
          }
        }
        expect(await db.query(TableNames.customerCreditTransactions), isEmpty);
      }
      expect(disputes, conflict ? 1 : 0);
      if (separate) {
        final manager = f['manager'] as Map<String, dynamic>;
        final base = Uri.parse(f['base'] as String);
        expect(base.host, '127.0.0.1');
        Future<Map<String, dynamic>> call(
          String path, [
          Map<String, Object>? payload,
        ]) async {
          final uri = Uri.parse('$base/app/cash/$path');
          final headers = {
            'Authorization': 'Bearer ${manager['token']}',
            'X-Client-Instance-Id': manager['client'] as String,
            'Content-Type': 'application/json',
          };
          final response = payload == null
              ? await http.get(uri, headers: headers)
              : await http.post(
                  uri,
                  headers: headers,
                  body: jsonEncode(payload),
                );
          expect(response.statusCode, 200, reason: response.body);
          return jsonDecode(response.body) as Map<String, dynamic>;
        }

        final review = (await call('fiado-conflicts'))['items'] as List;
        expect(review, hasLength(1));
        final caseRow = review.single as Map;
        expect(caseRow['funds'], 'UNVERIFIED');
        expect(caseRow['localReceipt']['eventId'], contestedPayment);
        expect(caseRow['sale']['confirmedOpenCents'], 3000);
        final decision = {
          'requestId': f['reviewRequestId'] as String,
          'decision': 'REFUNDED_EXTERNALLY',
          'reason': 'Devolução Pix comprovada pelo proprietário',
          'evidenceReference': 'recibo-atendimento',
          'refundReference': 'pix-estorno',
          'refundedAmountCents': 7000,
          'refundOutsideCashSession': true,
        };
        final path = "fiado-conflicts/${caseRow['id']}/resolve";
        final first = await call(path, decision);
        final replay = await call(path, decision);
        expect(replay['resolvedAt'], first['resolvedAt']);
        for (final device in devices) {
          await device.runner.run(retryOnly: false);
          final detail = await device.fiado.fetchDetail(device.id);
          expect(detail.account.disputedCents, 0);
          expect(detail.account.confirmedOpenCents, 3000);
          expect(detail.account.openCents, 3000);
          expect(
            detail.entries
                .where((entry) => entry.uuid == contestedPayment)
                .map((entry) => entry.syncStatus),
            everyElement('reviewed'),
          );
        }

        final reversal = {
          'requestId': f['reversalRequestId'] as String,
          'reason': 'Estorno integral comprovado do Pix',
          'refundReference': 'pix-estorno-confirmado',
          'refundConfirmed': true,
        };
        final reversePath = 'fiado-payments/$confirmedPayment/reverse';
        final posted = await call(reversePath, reversal);
        expect(await call(reversePath, reversal), posted);
        for (final device in devices) {
          for (var i = 0; i < 2; i++) {
            expect((await device.runner.run(retryOnly: false)).isClean, true);
          }
          final detail = await device.fiado.fetchDetail(device.id);
          expect(detail.account.confirmedOpenCents, 10000);
          expect(detail.account.openCents, 10000);
          expect(
            detail.entries
                .where((entry) => entry.entryType == 'ajuste')
                .single
                .amountCents,
            -7000,
          );
          expect(
            detail.entries.where((entry) => entry.uuid == confirmedPayment),
            hasLength(1),
          );
        }
      }
    },
    skip: raw == null || ledger,
  );
}
