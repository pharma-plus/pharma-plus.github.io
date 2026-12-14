// RM-PHARMA+ Session 2 — captures réelles du module Sales Intelligence
// (sans shell POS : le module est rendu directement dans MaterialApp).
// MR_SI_CAPTURE=1 + --update-goldens → frontend/captures_si_session2/.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/core/services/api_client.dart';
import '../lib/core/services/auth_store.dart';
import '../lib/features/sales_day/controllers/sales_day_controller.dart';
import '../lib/features/sales_day/pages/sales_intelligence_shell.dart';

bool get _capture => Platform.environment['MR_SI_CAPTURE'] == '1';

const _analytics = {
  'data': {
    'kpis': {
      'gross_revenue': '12850.50',
      'net_revenue': 10650.0,
      'tax_total': 2200.50,
      'discounts_total': 850.30,
      'sales_count': 243,
      'average_basket': 52.88,
      'cancelled_count': 18,
      'returned_count': 4,
      'paid_amount': 11625.0,
      'outstanding_amount': 1225.60,
      'refunded_amount': 420.75,
      'cost_total': 7330.30,
      'total_rows': 265,
    },
    'hourly': [
      {'hour': 8, 'label': '08:00', 'revenue': 1100, 'count': 12},
      {'hour': 12, 'label': '12:00', 'revenue': 2850, 'count': 48},
      {'hour': 16, 'label': '16:00', 'revenue': 1800, 'count': 31},
    ],
    'payment_breakdown': [
      {'method': 'cash', 'amount': 5800.0, 'count': 120},
      {'method': 'card', 'amount': 4970.0, 'count': 88},
      {'method': 'credit', 'amount': 2080.5, 'count': 35},
    ],
    'top_products_by_rev': [
      {
        'name': 'DOLIPRANE',
        'quantity': 124.0,
        'revenue': 3670.0,
        'profit': 1450.0,
        'marginPct': 39.5,
        'sales': 96,
        'sortBy': 'rev',
      }
    ],
    'top_products_by_qty': [],
    'top_products_by_profit': [],
  },
};

void _mockApi() {
  ApiClient.setClientForTesting(http_testing.MockClient((req) async {
    if (req.url.path.endsWith('/sales/day/transactions')) {
      final rows = List.generate(
        8,
        (i) => {
          'id': 't$i',
          'number': 'VTE-000$i',
          'created_at': '2026-11-20T${(9 + i).toString().padLeft(2, '0')}:15:00Z',
          'status': i == 6 ? 'voided' : 'completed',
          'total': '${120.0 + i * 13.5}',
          'subtotal': '${100.0 + i * 11.25}',
          'tax_total': '${18.0 + i * 2.25}',
          'discount_total': '0',
          'paid_amount': '${120.0 + i * 13.5}',
          '_items_count': 1 + (i % 3),
          '_user': 'Pharmacien A',
        },
      );
      return http.Response(
        jsonEncode({
          'data': rows,
          'meta': {'page': 1, 'limit': 200, 'total': rows.length},
        }),
        200,
      );
    }
    if (req.url.path.endsWith('/sales/day')) {
      return http.Response(jsonEncode(_analytics), 200);
    }
    return http.Response(jsonEncode({'data': [], 'meta': {'total': 0}}), 200);
  }));
}

Future<void> _loadFonts() async {
  for (final path in [
    r'C:\Windows\Fonts\segoeui.ttf',
    r'C:\Windows\Fonts\arial.ttf',
  ]) {
    final file = File(path);
    if (!file.existsSync()) continue;
    final bytes = await file.readAsBytes();
    await (FontLoader('SegoeCapture')
          ..addFont(Future.value(ByteData.view(bytes.buffer))))
        .load();
    break;
  }
  final icon = File(
      '${File(Platform.resolvedExecutable).parent.parent.parent.parent.path}'
      '/bin/cache/artifacts/material_fonts/materialicons-regular.otf');
  if (!icon.existsSync()) return;
  final bytes = await icon.readAsBytes();
  for (final family in [
    'MaterialIcons',
    'MaterialIconsRound',
    'MaterialIconsOutlined',
    'MaterialIconsSharp',
  ]) {
    await (FontLoader(family)
          ..addFont(Future.value(ByteData.view(bytes.buffer))))
        .load();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeDateFormatting('fr');
    if (_capture) await _loadFonts();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ApiClient.resetClientForTesting();
    _mockApi();
  });

  tearDown(() => ApiClient.resetClientForTesting());

  for (final (name, size) in <(String, Size)>[
    ('si_pc_1920x1080', const Size(1920, 1080)),
    ('si_pc_1366x768', const Size(1366, 768)),
    ('si_tablette_1024x768', const Size(1024, 768)),
    ('si_smartphone_390x844', const Size(390, 844)),
  ]) {
    testWidgets('capture module SI $name', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final controller = SalesDayController();
      addTearDown(controller.dispose);
      await controller.setCustomRange(DateTimeRange(
        start: DateTime(2026, 11, 20),
        end: DateTime(2026, 11, 21),
      ));
      await tester.pumpWidget(MediaQuery(
        data: MediaQueryData(size: size, devicePixelRatio: 1),
        child: ChangeNotifierProvider<AuthStore>.value(
          value: AuthStore.instance,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData(
                brightness: Brightness.dark,
                fontFamily: 'SegoeCapture',
                useMaterial3: true),
            home: RepaintBoundary(
              key: const ValueKey('si-capture'),
              child: SalesIntelligenceShell(controller: controller),
            ),
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.byType(SalesIntelligenceShell), findsOneWidget);
      expect(tester.takeException(), isNull);
      if (_capture) {
        await expectLater(
          find.byKey(const ValueKey('si-capture')),
          matchesGoldenFile('../captures_si_session2/$name.png'),
        );
      }
    });
  }
}
