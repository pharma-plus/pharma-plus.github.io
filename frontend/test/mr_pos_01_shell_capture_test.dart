// MR-POS-01 — Captures de l'application RÉELLE avec son shell global.
// Aucune maquette recréée : HomeShell + PosPage (index 2) + bascule « Autre ».
// MR_POS_CAPTURE=1 + --update-goldens écrit dans frontend/captures_mr_pos_01_shell/.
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

import 'package:pharma_maroc_gold/core/services/api_client.dart';
import 'package:pharma_maroc_gold/core/services/auth_store.dart';
import 'package:pharma_maroc_gold/features/shell/home_shell.dart';
import 'package:pharma_maroc_gold/features/shell/shell_nav.dart';

const _meds = [
  {
    'id': '11111111-1111-4111-8111-111111111111',
    'name': 'Doliprane 1000mg',
    'dci': 'Paracétamol',
    'dosage': '1000 mg',
    'form': 'Comprimé',
    'laboratory_name': 'Sanofi',
    'price_sale': 18.50,
    'tva_rate': 20,
  },
  {
    'id': '22222222-2222-4222-8222-222222222222',
    'name': 'Efferalgan 1g',
    'dci': 'Paracétamol',
    'dosage': '1 g',
    'form': 'Comprimé effervescent',
    'laboratory_name': 'UPSA',
    'price_sale': 16.00,
    'tva_rate': 20,
  },
  {
    'id': '33333333-3333-4333-8333-333333333333',
    'name': 'Smecta',
    'dci': 'Diosmectite',
    'dosage': '3 g',
    'form': 'Poudre',
    'laboratory_name': 'Ipsen',
    'price_sale': 28.00,
    'tva_rate': 10,
  },
];

http.Response _json(Object body) => http.Response(jsonEncode(body), 200);

void _mockApi() {
  ApiClient.setClientForTesting(http_testing.MockClient((req) async {
    final p = req.url.path;
    if (p.endsWith('/catalog/medications/facets')) {
      return _json({
        'data': {
          'forms': [
            {'label': 'Comprimé', 'value': 'Comprimé', 'total': 2},
            {'label': 'Poudre', 'value': 'Poudre', 'total': 1},
          ],
          'laboratories': [],
          'dosages': [],
          'statuses': [],
          'indications_total': 2,
        },
      });
    }
    if (p.endsWith('/catalog/medications/pathologies')) {
      return _json({
        'data': [
          {'pathologie': 'Asthme', 'count': 1},
          {'pathologie': 'Douleur', 'count': 2},
        ],
      });
    }
    if (p.endsWith('/catalog/medications/stock')) {
      final ids = req.url.queryParameters['ids']?.split(',') ?? const [];
      return _json({
        'data': [
          for (var i = 0; i < ids.length; i++)
            {'medication_id': ids[i], 'quantity': 120 - i},
        ],
      });
    }
    if (p.endsWith('/catalog/medications')) {
      return _json({'data': _meds, 'meta': {'total': _meds.length}});
    }
    if (p.endsWith('/branches')) {
      return _json({
        'data': [
          {
            'id': 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
            'name': 'Pharmacie Centrale',
          },
        ],
      });
    }
    if (p.endsWith('/customers')) return _json({'data': []});
    return _json({'data': []});
  }));
}

bool get _capture => Platform.environment['MR_POS_CAPTURE'] == '1';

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
  final exe = File(Platform.resolvedExecutable);
  final root = exe.parent.parent.parent.parent.path;
  final icon = File('$root/bin/cache/artifacts/material_fonts/materialicons-regular.otf');
  if (icon.existsSync()) {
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
}

Future<void> _pumpShell(WidgetTester tester, Size size, bool therapeutic) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  ShellNav.index.value = 2;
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
          key: const ValueKey('shell-capture'),
          child: const HomeShell(),
        ),
      ),
    ),
  ));
  await tester.pump(const Duration(milliseconds: 1200));
  await tester.pump(const Duration(milliseconds: 1200));
  if (therapeutic) {
    if (find.byKey(const ValueKey<String>('pos-category-autre')).evaluate().isEmpty) {
      final bar = find.byWidgetPredicate(
          (w) => w.toStringShort().contains('PosCategoryBar'));
      await tester.drag(bar.first, const Offset(-500, 0));
      await tester.pump();
    }
    await tester.tap(find.byKey(const ValueKey<String>('pos-category-autre')));
    await tester.pump(const Duration(milliseconds: 1200));
    if (find.byKey(const ValueKey('therapeutic-refresh')).evaluate().isNotEmpty) {
      await tester.tap(find.byKey(const ValueKey('therapeutic-refresh')));
    }
    await tester.pump(const Duration(milliseconds: 1500));
  }
}

Future<void> _shot(WidgetTester tester, String name) async {
  if (!_capture) return;
  await expectLater(
    find.byKey(const ValueKey('shell-capture')),
    matchesGoldenFile('../captures_mr_pos_01_shell/$name.png'),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeDateFormatting('fr');
    await _loadFonts();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ApiClient.resetClientForTesting();
    AuthStore.instance.unlock();
    _mockApi();
  });

  tearDown(() {
    ApiClient.resetClientForTesting();
    ShellNav.index.value = 0;
  });

  for (final (name, size) in <(String, Size)>[
    ('maquette1_shell_pc_1366x768', const Size(1366, 768)),
    ('maquette1_shell_pc_1920x1080', const Size(1920, 1080)),
    ('maquette1_shell_tablette_1024x768', const Size(1024, 768)),
    ('maquette1_shell_smartphone_390x844', const Size(390, 844)),
  ]) {
    testWidgets('capture caisse avec shell $name', (tester) async {
      await _pumpShell(tester, size, false);
      expect(find.byType(HomeShell), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _shot(tester, name);
    });
  }

  for (final (name, size) in <(String, Size)>[
    ('maquette3_shell_pc_1366x768', const Size(1366, 768)),
    ('maquette3_shell_pc_1920x1080', const Size(1920, 1080)),
    ('maquette3_shell_tablette_1024x768', const Size(1024, 768)),
    ('maquette3_shell_smartphone_390x844', const Size(390, 844)),
  ]) {
    testWidgets('capture assistant avec shell $name', (tester) async {
      await _pumpShell(tester, size, true);
      expect(tester.takeException(), isNull);
      await _shot(tester, name);
    });
  }
}
