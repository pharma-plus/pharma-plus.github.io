import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';

import 'package:pharma_maroc_gold/core/services/ai_engine.dart';
import 'package:pharma_maroc_gold/core/services/auth_store.dart';
import 'package:pharma_maroc_gold/core/theme/app_theme.dart';
import 'package:pharma_maroc_gold/features/ai/ai_page_v2.dart';
import 'package:pharma_maroc_gold/features/reorder/reorder_page.dart';
import 'package:pharma_maroc_gold/features/stock/inventory_page.dart';
import 'package:pharma_maroc_gold/core/widgets/shared/app_data_table.dart';

import 'support/fake_http.dart';

/// Résolutions exigées par la Session 3 (hors POS).
const _sizes = <(double, double)>[
  (360, 800),
  (390, 844),
  (768, 1024),
  (1024, 768),
  (1280, 800),
  (1440, 950),
];

const _sessionOpen = '11111111-1111-1111-1111-111111111111';
const _sessionClosed = '22222222-2222-2222-2222-222222222222';

HttpOverrides? _previousOverrides;

String _json(Object value) => jsonEncode({'data': value});

(String, int) _apiResponse(Uri url) {
  final path = url.path;
  if (path.endsWith('/inventory/sessions')) {
    return (
      _json([
        {
          'id': _sessionOpen,
          'status': 'open',
          'started_at': '2026-12-20T09:00:00Z',
          'branches': {'name': 'Pharmacie Centrale'},
        },
        {
          'id': _sessionClosed,
          'status': 'closed',
          'started_at': '2026-12-18T15:30:00Z',
          'branches': {'name': 'Agence Maârif'},
        },
      ]),
      200,
    );
  }
  if (path.endsWith('/inventory/sessions/$_sessionOpen')) {
    return (
      _json({
        'id': _sessionOpen,
        'status': 'open',
        'branch_name': 'Pharmacie Centrale',
        'started_at': '2026-12-20T09:00:00Z',
        'items': [
          {
            'id': 'it-1',
            'medication_name': 'Paracétamol 500 mg',
            'lot_number': 'LOT-A1',
            'expiry_date': '2027-06-30',
            'system_qty': 120,
            'counted_qty': 118,
            'gap': -2,
            'medications': {
              'name': 'Paracétamol 500 mg',
              'barcode_ean13': '6111111111111',
            },
          },
          {
            'id': 'it-2',
            'medication_name': 'Amoxicilline 1 g',
            'lot_number': 'LOT-B2',
            'expiry_date': '2026-11-15',
            'system_qty': 40,
            'counted_qty': 40,
            'gap': 0,
            'medications': {
              'name': 'Amoxicilline 1 g',
              'barcode_ean13': '6111111111112',
            },
          },
        ],
      }),
      200,
    );
  }
  if (path.endsWith('/inventory/sessions/$_sessionClosed')) {
    return (
      _json({
        'id': _sessionClosed,
        'status': 'closed',
        'branch_name': 'Agence Maârif',
        'started_at': '2026-12-18T15:30:00Z',
        'items': [],
      }),
      200,
    );
  }
  if (path.endsWith('/branches')) {
    return (
      _json([
        {'id': 'br-1', 'name': 'Pharmacie Centrale'},
      ]),
      200,
    );
  }
  if (path.endsWith('/ai/reorder-plan')) {
    return (
      _json({
        'days_cover_target': 14,
        'total_suggested_qty': 45,
        'total_estimated_cost': 1234.5,
        'items': [
          {
            'medication_id': 'med-1',
            'name': 'Amoxicilline 500 mg',
            'dci': 'Amoxicilline',
            'barcode': '6111111111111',
            'supplier_name': 'Distri Pharma',
            'priority': 'rupture',
            'stock': 0,
            'reorder_level': 10,
            'sold_30d': 60,
            'daily_velocity': 2.0,
            'days_of_cover': 0,
            'on_order': 0,
            'suggested_qty': 30,
            'unit_cost': 22.5,
            'estimated_cost': 675,
          },
          {
            'medication_id': 'med-2',
            'name': 'Doliprane 1000 mg',
            'dci': 'Paracétamol',
            'barcode': '6111111111112',
            'supplier_name': 'MediFourn',
            'priority': 'critique',
            'stock': 4,
            'reorder_level': 8,
            'sold_30d': 30,
            'daily_velocity': 1.0,
            'days_of_cover': 4,
            'on_order': 0,
            'suggested_qty': 10,
            'unit_cost': 12.0,
            'estimated_cost': 120,
          },
          {
            'medication_id': 'med-3',
            'name': 'Spasfon 80 mg',
            'dci': 'Phloroglucinol',
            'barcode': '6111111111113',
            'supplier_name': 'Distri Pharma',
            'priority': 'haute',
            'stock': 20,
            'reorder_level': 6,
            'sold_30d': 12,
            'daily_velocity': 0.4,
            'days_of_cover': 10,
            'on_order': 0,
            'suggested_qty': 5,
            'unit_cost': 87.9,
            'estimated_cost': 439.5,
          },
        ],
        'by_supplier': [
          {
            'supplier_name': 'Distri Pharma',
            'items_count': 2,
            'total_qty': 35,
            'total_cost': 1114.5,
          },
          {
            'supplier_name': 'MediFourn',
            'items_count': 1,
            'total_qty': 10,
            'total_cost': 120,
          },
        ],
      }),
      200,
    );
  }
  if (path.endsWith('/ai/insights')) {
    return (
      _json({
        'generated_at': '2026-12-29T10:00:00Z',
        'reorder_soon': [
          {'name': 'Amoxicilline 500 mg', 'stock': 0, 'quantity': 0},
        ],
        'expiring_within_60d': [
          {'name': 'Ibuprofène 200 mg', 'quantity': 12, 'days_left': 18},
        ],
        'no_sales_30d': [
          {'name': 'Sirop toux', 'stock': 7, 'quantity': 7},
        ],
        'top_sellers_30d': [
          {'name': 'Doliprane 1000 mg', 'quantity': 95, 'revenue': 1795.5},
        ],
        'low_margin_30d': [
          {'name': 'Sérum physiologique', 'margin_pct': 4.2},
        ],
        'expired_units': 3,
      }),
      200,
    );
  }
  if (path.endsWith('/purchases/orders')) {
    return (
      _json([
        {
          'id': 'ord-1',
          'number': 'CMD-00001',
          'status': 'draft',
          'supplier_name': 'Distri Pharma',
          'created_at': '2026-12-28T11:20:00Z',
          'total': 1114.5,
        },
      ]),
      200,
    );
  }
  return (_json(<dynamic>[]), 200);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void _setSize(WidgetTester tester, double width, double height) {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1.0;
}

Widget _app(Widget home, ThemeData theme) {
  return ChangeNotifierProvider<AuthStore>.value(
    value: AuthStore.instance,
    child: MaterialApp(
      theme: theme,
      home: home,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeDateFormatting('fr');
  });

  setUp(() {
    _previousOverrides = HttpOverrides.current;
    HttpOverrides.global = FakeApiHttpOverrides(apiResponse: _apiResponse);
  });

  tearDown(() {
    HttpOverrides.global = _previousOverrides;
    FakeHttpRuntime.reset();
  });

  testWidgets(
      'ReorderPage : 6 résolutions × thèmes clair/sombre sans débordement',
      (tester) async {
    addTearDown(tester.view.reset);
    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      for (final (w, h) in _sizes) {
        _setSize(tester, w, h);
        await tester.pumpWidget(_app(const ReorderPage(), theme));
        await _settle(tester);

        expect(tester.takeException(), isNull,
            reason: 'ReorderPage ${w}x$h');
        expect(find.text('Amoxicilline 500 mg'), findsWidgets,
            reason: 'données rendues ${w}x$h');
        if (w < 600) {
          expect(find.byType(AppDataTable<Map<String, dynamic>>), findsNothing,
              reason: 'cartes mobiles attendues à ${w}x$h');
        } else {
          expect(find.byType(AppDataTable<Map<String, dynamic>>),
              findsOneWidget,
              reason: 'tableau attendu à ${w}x$h');
        }
      }
    }
  });

  testWidgets('ReorderPage : filtres, détail et onglets fonctionnels',
      (tester) async {
    addTearDown(tester.view.reset);
    _setSize(tester, 390, 844);
    await tester.pumpWidget(_app(const ReorderPage(), AppTheme.light()));
    await _settle(tester);

    // Filtre : ouverture, application, puis effacement.
    await tester.tap(find.byTooltip('Filtrer le plan'));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('Filtrer le plan'), findsWidgets);
    await tester.tap(find.text('Appliquer'));
    await _settle(tester);
    expect(tester.takeException(), isNull);

    // Détail d'une ligne (carte mobile).
    await tester.ensureVisible(find.text('Amoxicilline 500 mg').first);
    await _settle(tester);
    await tester.tap(find.text('Amoxicilline 500 mg').first);
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('DCI'), findsOneWidget);
    await tester.tap(find.text('Fermer').first);
    await _settle(tester);
    expect(tester.takeException(), isNull);

    // Onglet Insights : données réelles, plus de placeholder.
    await tester.tap(find.text('Insights'));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.textContaining('Péremption'), findsOneWidget);
    expect(find.text('Ibuprofène 200 mg'), findsOneWidget);
    expect(find.textContaining('à implémenter'), findsNothing);

    // Onglet Historique : commandes réelles.
    await tester.tap(find.text('Historique réappro'));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.textContaining('CMD-00001'), findsOneWidget);
    expect(find.textContaining('à implémenter'), findsNothing);
  });

  testWidgets(
      'InventoryPage : 6 résolutions × thèmes clair/sombre sans débordement',
      (tester) async {
    addTearDown(tester.view.reset);
    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      for (final (w, h) in _sizes) {
        _setSize(tester, w, h);
        await tester.pumpWidget(_app(const InventoryPage(), theme));
        await _settle(tester);

        expect(tester.takeException(), isNull,
            reason: 'InventoryPage ${w}x$h');
        expect(find.text('Pharmacie Centrale'), findsOneWidget,
            reason: 'session rendue ${w}x$h');
      }
    }
  });

  testWidgets('InventoryPage : détail et dialogue de comptage fonctionnels',
      (tester) async {
    addTearDown(tester.view.reset);
    _setSize(tester, 390, 844);
    await tester.pumpWidget(_app(const InventoryPage(), AppTheme.light()));
    await _settle(tester);

    await tester.tap(find.text('Pharmacie Centrale'));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('Paracétamol 500 mg'), findsOneWidget);
    expect(find.textContaining('Stock système'), findsOneWidget);

    await tester.ensureVisible(find.text('Paracétamol 500 mg'));
    await _settle(tester);
    await tester.tap(find.text('Paracétamol 500 mg'));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.textContaining('Stock système : 120'), findsOneWidget);
    await tester.tap(find.text('Annuler'));
    await _settle(tester);

    await tester.tap(find.byTooltip('Valider les ajustements'));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('Valider l\'inventaire ?'), findsOneWidget);
    expect(find.textContaining('article(s) présentent un écart'), findsOneWidget);
    await tester.tap(find.text('Annuler'));
    await _settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AIPageV2 : 6 résolutions × thèmes sans débordement',
      (tester) async {
    addTearDown(tester.view.reset);
    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      for (final (w, h) in _sizes) {
        _setSize(tester, w, h);
        await tester.pumpWidget(_app(const AIPageV2(), theme));
        await _settle(tester);

        expect(tester.takeException(), isNull,
            reason: 'AIPageV2 ${w}x$h');
        expect(find.text('Ruptures / sous seuil'), findsOneWidget,
            reason: 'insights rendus ${w}x$h');
        expect(find.text('Assistant PHARMA+'), findsOneWidget);
      }
    }
  });

  testWidgets('AIPageV2 : prompt rapide et réponse assistant',
      (tester) async {
    addTearDown(tester.view.reset);
    _setSize(tester, 390, 844);
    await tester.pumpWidget(_app(
      const AIPageV2(
        aiContextOverride: AIContext(
          pharmacyId: 'ph-1',
          userId: 'u-1',
          permissions: ['purchases:view', 'stock:view'],
          locale: 'fr',
        ),
      ),
      AppTheme.light(),
    ));
    await _settle(tester);

    expect(find.text('Urgents'), findsOneWidget);
    await tester.tap(find.text('Quels produits dois-je commander ?'));
    await _settle(tester);
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('Quels produits dois-je commander ?'), findsOneWidget);
    expect(find.textContaining('Plan de réapprovisionnement'), findsOneWidget);
  });

  test('Aucun placeholder ni couleur codée en dur dans les 3 pages ciblées', () {
    for (final path in [
      'lib/features/reorder/reorder_page.dart',
      'lib/features/stock/inventory_page.dart',
      'lib/features/ai/ai_page_v2.dart',
    ]) {
      final src = TestFile.read(path);
      expect(src.contains('à implémenter'), isFalse, reason: path);
      expect(src.contains('Colors.white'), isFalse, reason: path);
      expect(src.contains('Colors.black'), isFalse, reason: path);
    }
  });
}

/// Lecture de fichier relative au dossier `frontend` des tests Flutter.
class TestFile {
  static String read(String path) {
    final file = File(path);
    return file.readAsStringSync();
  }
}
