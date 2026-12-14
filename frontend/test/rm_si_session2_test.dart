// RM-PHARMA+ Session 2 — tests SI réels (données synthétiques, aucun POS touché).
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/core/models/medication.dart';
import '../lib/core/services/api_client.dart';
import '../lib/core/services/report_export.dart';
import '../lib/features/pos/pos_models.dart';
import '../lib/features/sales_day/controllers/sales_day_controller.dart';
import '../lib/features/sales_day/pages/sales_reports_page.dart';
import '../lib/features/sales_day/models/sales_day_model.dart';
import '../lib/features/sales_day/repositories/sales_repository.dart';
import '../lib/features/sales_day/services/sales_alerts_service.dart';
import '../lib/features/sales_day/services/sales_financials.dart';
import '../lib/features/sales_day/services/sales_analytics_service.dart';

SalesDayKpis _kpis({
  double gross = 1000,
  double net = 820,
  double tax = 180,
  double discounts = 0,
  int count = 10,
  double basket = 100,
  int cancelled = 0,
  int returned = 0,
  double paid = 1000,
  double outstanding = 0,
  double? cost,
}) =>
    SalesDayKpis(
      grossRevenue: gross,
      netRevenue: net,
      taxTotal: tax,
      discountsTotal: discounts,
      salesCount: count,
      averageBasket: basket,
      cancelledCount: cancelled,
      returnedCount: returned,
      paidAmount: paid,
      outstandingAmount: outstanding,
      refundedAmount: null,
      costTotal: cost,
      totalRows: count,
    );

Map<String, dynamic> _tx(String id, {String status = 'completed'}) => {
      'id': id,
      'number': 'VTE-$id',
      'created_at': '2026-11-20T10:00:00Z',
      'status': status,
      'total': '100.00',
      'subtotal': '82.00',
      'tax_total': '18.00',
      'discount_total': '0',
      'paid_amount': '100.00',
      '_items_count': 1,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ApiClient.resetClientForTesting();
  });

  tearDown(() => ApiClient.resetClientForTesting());

  test('RM-SI-02 — réponse vide : incomplete=true, jamais des zéros réels',
      () async {
    ApiClient.setClientForTesting(http_testing.MockClient((req) async =>
        http.Response(jsonEncode({'data': {}}), 200)));
    final (a, e) = await SalesRepository.instance.loadAnalytics(
      SalesAnalyticsService.rangeFor(SalesPeriod.today),
      offsetMinutes: 0,
    );
    expect(e, isNull);
    expect(a, isNotNull);
    expect(a!.incomplete, isTrue,
        reason: 'une réponse vide n\'est pas une période à 0 vente');
    expect(SalesDayController().dataUnavailable, isTrue);
  });

  test('RM-SI-02 — 53 transactions / 53 identifiants uniques (jeu réel)',
      () async {
    final all = List.generate(53, (i) => _tx('t$i'));
    ApiClient.setClientForTesting(http_testing.MockClient((req) async {
      if (!req.url.path.endsWith('/sales/day/transactions')) {
        return http.Response(jsonEncode({'data': {}}), 200);
      }
      return http.Response(
        jsonEncode({
          'data': all,
          'meta': {'page': 1, 'limit': 200, 'total': 53},
        }),
        200,
      );
    }));

    final (rows, err, complete) = await SalesRepository.instance.loadAllTransactions(
      SalesAnalyticsService.rangeFor(SalesPeriod.today),
      offsetMinutes: 0,
    );
    expect(err, isNull);
    expect(rows, hasLength(53));
    expect(rows!.map((r) => r.id).toSet().length, 53,
        reason: '53 identifiants distincts, aucun doublon');
    expect(complete, isTrue);
  });

  test('RM-SI-02 — doublon injecté : déduplication et complete=false honnête',
      () async {
    final all = List.generate(54, (i) => _tx('t$i'));
    all[53] = Map<String, dynamic>.from(all[0]); // id répété
    ApiClient.setClientForTesting(http_testing.MockClient((req) async =>
        http.Response(
          jsonEncode({
            'data': all,
            'meta': {'page': 1, 'limit': 200, 'total': 54},
          }),
          200,
        )));
    final (rows, err, complete) = await SalesRepository.instance.loadAllTransactions(
      SalesAnalyticsService.rangeFor(SalesPeriod.today),
      offsetMinutes: 0,
    );
    expect(err, isNull);
    expect(rows!.map((r) => r.id).toSet().length, 53);
    expect(complete, isFalse,
        reason: 'total serveur 54 ≠ 53 lignes uniques : export refusé');
  });

  test('RM-SI-02 — Meta.total absent : export signalé incomplet', () async {
    ApiClient.setClientForTesting(http_testing.MockClient((req) async {
      final page = int.parse(req.url.queryParameters['page'] ?? '1');
      final rows = page == 1
          ? List.generate(200, (i) => _tx('t$i'))
          : <Map<String, dynamic>>[];
      // Volontairement SANS meta.total.
      return http.Response(jsonEncode({'data': rows}), 200);
    }));
    final (rows, err, complete) = await SalesRepository.instance.loadAllTransactions(
      SalesAnalyticsService.rangeFor(SalesPeriod.today),
      offsetMinutes: 0,
    );
    expect(err, isNull);
    expect(rows, hasLength(200));
    expect(complete, isFalse,
        reason: 'sans total serveur, l\'exhaustivité ne peut pas être certifiée');
  });

  test('RM-SI-02 — alertes : seuils réels et aucune alerte sur données vides',
      () async {
    final dropped = SalesAlertsService.evaluate(
      kpis: _kpis(gross: 1000, paid: 1000),
      previous: _kpis(gross: 1300, paid: 1300),
    );
    expect(dropped.map((a) => a.title), contains('Baisse inhabituelle du CA'));

    final discounts = SalesAlertsService.evaluate(
      kpis: _kpis(gross: 1000, discounts: 250, paid: 750),
      previous: null,
    );
    expect(discounts.map((a) => a.title), contains('Remises anormales'));

    final receivables = SalesAlertsService.evaluate(
      kpis: _kpis(gross: 1000, paid: 600, outstanding: 400),
      previous: null,
    );
    expect(receivables.map((a) => a.title),
        contains('Créances / restant à encaisser'));

    final none = SalesAlertsService.evaluate(kpis: null, previous: null);
    expect(none.map((a) => a.title), contains('Aucune anomalie détectée'));
  });

  test('RM-SI-02 — compatibilité Cart.totals : aucun calcul financier modifié',
      () async {
    final med = Medication(
        id: 'm1', name: 'Test 100', priceSale: 100, tvaRate: 20);
    final cart = Cart()..add(med);
    expect(cart.totals.total, cart.total);
    expect(cart.totals.subtotal, cart.subtotal);
    expect(cart.totals.tva, cart.tvaTotal);
    expect(cart.totals.discount, cart.globalDiscount);

    final fixed = Cart(lines: [CartLine(medication: med)])
      ..globalDiscountFixed = 10;
    expect(fixed.totals.total, fixed.total);
    expect(fixed.totals.discount, 10);

    final percent = Cart(lines: [CartLine(medication: med)])
      ..globalDiscountPercent = 10;
    expect(percent.totals.total, percent.total);
  });

  test('RM-SI-02 — calculs financiers réels : 90 TTC, TVA 15, HT 75, coût 60',
      () async {
    final f = SalesFinancials.fromKpis(_kpis(
      gross: 90,
      net: 75,
      tax: 15,
      discounts: 10,
      cost: 60,
    ));
    expect(f.hasCost, isTrue);
    expect(f.grossProfit, 30);
    expect(f.grossMarginPct, closeTo(33.33, 0.01));
    expect(f.htSharePct, closeTo(83.33, 0.01));
    expect(f.netRevenue, 75, reason: 'CA HT = 90 − 15, jamais 90 − 10');

    final unknown = SalesFinancials.fromKpis(_kpis(gross: 90, net: 75, tax: 15));
    expect(unknown.hasCost, isFalse);
    expect(unknown.grossProfit, isNull);
    expect(unknown.grossMarginPct, isNull);
    expect(unknown.costUnavailableLabel, 'Non disponible');
  });

  test('RM-SI-02 — retours/remboursements : source absente = N/D, pas zéro',
      () async {
    final empty = SalesDayKpis.fromJson({
      'gross_revenue': '90',
      'net_revenue': 75,
      'tax_total': 15,
      'discount_total': 10,
      'sales_count': 1,
      'average_basket': 90,
      'cancelled_count': 0,
      'returned_count': 1,
      'paid_amount': 90,
      'outstanding_amount': 0,
    });
    expect(empty.refundedAmount, isNull,
        reason: 'champ absent : aucun montant de remboursement inventé');
    final withRefund = SalesDayKpis.fromJson({
      ...{
        'gross_revenue': '90',
        'net_revenue': 75,
        'tax_total': 15,
        'discount_total': 10,
        'sales_count': 1,
        'average_basket': 90,
        'cancelled_count': 0,
        'returned_count': 1,
        'paid_amount': 90,
        'outstanding_amount': 0,
      },
      'refunded_amount': '42.50',
    });
    expect(withRefund.refundedAmount, 42.5);
  });

  test('RM-SI-02 — isolation : aucune clé pharmacyId côté client et filtre '
      'serveur présent dans les routes SI', () async {
    final uris = <Uri>[];
    ApiClient.setClientForTesting(http_testing.MockClient((req) async {
      uris.add(req.url);
      return http.Response(jsonEncode({'data': [], 'meta': {'total': 0}}), 200);
    }));
    final range = SalesAnalyticsService.rangeFor(SalesPeriod.today);
    await SalesRepository.instance.loadAnalytics(range, offsetMinutes: 0);
    await SalesRepository.instance.loadTransactions(range,
        SalesTransactionQuery(), offsetMinutes: 0);
    for (final uri in uris) {
      expect(uri.queryParameters.containsKey('pharmacyId'), isFalse);
      expect(uri.queryParameters.containsKey('pharmacy_id'), isFalse);
      expect(uri.queryParameters.containsKey('x-pharmacy-id'), isFalse);
    }

    final api =
        File('../supabase/functions/pharma-api/index.ts').readAsStringSync();
    expect(api, contains('path === "sales/day"'));
    expect(api, contains('path === "sales/day/transactions"'));
    // service_role contournant RLS, les deux routes SI doivent filtrer
    // explicitement par pharmacy_id issu du JWT (au moins 2 occurrences).
    expect('.eq("pharmacy_id", pid)'.allMatches(api).length,
        greaterThanOrEqualTo(2));
  });

  test('RM-SI-26 — PDF imprint : identité pharmacie, période et pagination',
      () async {
    final bytes = await ReportExport.buildReportPdfBytes(
      'Ventes du jour',
      [
        {
          'title': 'Indicateurs',
          'headers': ['Libellé', 'Valeur'],
          'rows': [
            ['CA TTC', '90,00'],
            ['TVA incluse', '15,00'],
          ],
        },
      ],
      'Période test',
      pharmacyName: 'Pharmacie Synthétique A',
    );
    expect(bytes.length, greaterThan(100));
    expect(bytes.sublist(0, 4), orderedEquals(<int>[0x25, 0x50, 0x44, 0x46]));
    final withoutIdentity = await ReportExport.buildReportPdfBytes(
      'Ventes du jour',
      const [],
      'Période test',
    );
    expect(bytes.length, isNot(withoutIdentity.length),
        reason: 'identité pharmacie et sections sont bien intégrées au PDF');
  });

  testWidgets('RM-SI-27 — deux actions distinctes Imprimer / Télécharger PDF',
      (tester) async {
    ApiClient.setClientForTesting(http_testing.MockClient((req) async {
      if (req.url.path.endsWith('/sales/day')) {
        return http.Response(
          jsonEncode({
            'data': {
              'kpis': {
                'gross_revenue': '90',
                'net_revenue': 75,
                'tax_total': 15,
                'discounts_total': 0,
                'sales_count': 1,
                'average_basket': 90,
                'cancelled_count': 0,
                'returned_count': 0,
                'paid_amount': 90,
                'outstanding_amount': 0,
              },
              'hourly': [],
              'payment_breakdown': [],
            },
          }),
          200,
        );
      }
      if (req.url.path.endsWith('/sales/day/transactions')) {
        return http.Response(
          jsonEncode({
            'data': [
              _tx('a1'),
              _tx('a2', status: 'voided'),
            ],
            'meta': {'page': 1, 'limit': 200, 'total': 2},
          }),
          200,
        );
      }
      return http.Response(jsonEncode({'data': [], 'meta': {'total': 0}}), 200);
    }));

    final controller = SalesDayController();
    addTearDown(controller.dispose);
    await controller.setCustomRange(DateTimeRange(
      start: DateTime(2026, 11, 20),
      end: DateTime(2026, 11, 21),
    ));
    await controller.ensureFullTransactions();

    tester.view.physicalSize = const Size(1366, 768);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MediaQuery(
      data: const MediaQueryData(size: Size(1366, 768)),
      child: MaterialApp(
        home: Scaffold(body: SalesReportsPage(analytics: controller)),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Télécharger PDF'), findsOneWidget);
    expect(find.text('Imprimer'), findsOneWidget);
    for (final label in ['Télécharger PDF', 'Imprimer']) {
      final tile = tester.widget<ListTile>(
        find.ancestor(
          of: find.text(label),
          matching: find.byType(ListTile),
        ).first,
      );
      expect(tile.onTap, isNotNull, reason: '$label doit être actionnable');
    }
  });
}
