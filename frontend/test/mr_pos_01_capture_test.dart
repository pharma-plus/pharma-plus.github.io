// MR-POS-01 — Captures locales (preuves visuelles) du Point de vente.
//
// Exécution normale : simples assertions sémantiques (aucune dépendance CI
// aux polices ou à l'anti-aliasing).
// Exécution avec captures :
//   $env:MR_POS_CAPTURE="1"
//   flutter test --no-pub --update-goldens test/mr_pos_01_capture_test.dart
// Les PNG sont écrits dans frontend/captures_mr_pos_01/.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pharma_maroc_gold/core/models/medication.dart';
import 'package:pharma_maroc_gold/core/services/api_client.dart';
import 'package:pharma_maroc_gold/core/services/auth_store.dart';
import 'package:pharma_maroc_gold/features/pos/pos_page.dart';
import 'package:pharma_maroc_gold/features/pos/therapeutic/therapeutic_page.dart';

const _meds = [
  {
    'id': '11111111-1111-4111-8111-111111111111',
    'name': 'Doliprane 1000mg',
    'dci': 'Paracétamol',
    'dosage': '1000 mg',
    'form': 'Comprimé',
    'presentation': 'Boîte de 8',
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
    'presentation': 'Boîte de 8',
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
    'presentation': 'Sachet',
    'laboratory_name': 'Ipsen',
    'price_sale': 28.00,
    'tva_rate': 10,
  },
  {
    'id': '44444444-4444-4444-8444-444444444444',
    'name': 'Actifed',
    'dci': 'Pseudoéphédrine + Triprolidine',
    'dosage': '60 mg',
    'form': 'Sirop',
    'presentation': 'Flacon 150 ml',
    'laboratory_name': 'GSK',
    'price_sale': 22.00,
    'tva_rate': 20,
  },
  {
    'id': '55555555-5555-4555-8555-555555555555',
    'name': 'Vitamine C',
    'dci': 'Acide ascorbique',
    'dosage': '500 mg',
    'form': 'Comprimé',
    'presentation': 'Boîte de 30',
    'laboratory_name': 'UPSA',
    'price_sale': 35.00,
    'tva_rate': 10,
  },
  {
    'id': '66666666-6666-4666-8666-666666666666',
    'name': 'Ventoline 100µg',
    'dci': 'Salbutamol',
    'dosage': '100 µg',
    'form': 'Aérosol',
    'presentation': 'Flacon 200 doses',
    'laboratory_name': 'GSK',
    'price_sale': 58.50,
    'tva_rate': 10,
  },
];

List<Medication> get _medications =>
    _meds.map((e) => Medication.fromJson(e)).toList();

bool get _capture => Platform.environment['MR_POS_CAPTURE'] == '1';
bool get _allowKnownExceptions =>
    Platform.environment['MR_POS_ALLOW_EXCEPTIONS'] == '1';
String get _captureDir =>
    Platform.environment['MR_POS_CAPTURE_DIR'] ?? 'captures_mr_pos_01';

Future<void> _loadSegoeFont() async {
  // Police système Windows pour des captures lisibles en local. Si absente,
  // le test continue avec la police de test (aucune erreur).
  const candidates = [
    r'C:\Windows\Fonts\segoeui.ttf',
    r'C:\Windows\Fonts\arial.ttf',
  ];
  for (final path in candidates) {
    final file = File(path);
    if (!file.existsSync()) continue;
    final bytes = await file.readAsBytes();
    final loader = FontLoader('SegoeCapture')
      ..addFont(Future.value(ByteData.view(bytes.buffer)));
    await loader.load();
    break;
  }
  // Les polices MaterialIcons ne sont pas chargées automatiquement dans un
  // test golden local : on les enregistre explicitement pour que les captures
  // montrent les vraies icônes (sinon la police de test dessine des carrés).
  final exe = File(Platform.resolvedExecutable);
  final flutterRoot = exe.parent.parent.parent.parent.path;
  final iconFont = File(
      '$flutterRoot/bin/cache/artifacts/material_fonts/materialicons-regular.otf');
  if (iconFont.existsSync()) {
    final bytes = await iconFont.readAsBytes();
    for (final family in [
      'MaterialIcons',
      'MaterialIconsRound',
      'MaterialIconsOutlined',
      'MaterialIconsSharp',
    ]) {
      final loader = FontLoader(family)
        ..addFont(Future.value(ByteData.view(bytes.buffer)));
      await loader.load();
    }
  }
}

void _mockApi() {
  ApiClient.setClientForTesting(http_testing.MockClient((req) async {
    final path = req.url.path;
    if (path.endsWith('/catalog/medications/facets')) {
      return http.Response(
        '{"data":{"forms":[{"label":"Comprimé","value":"Comprimé","total":4},'
        '{"label":"Sirop","value":"Sirop","total":1},'
        '{"label":"Poudre","value":"Poudre","total":1}],'
        '"laboratories":[],"dosages":[],"statuses":[],"indications_total":12}}',
        200,
      );
    }
    if (path.endsWith('/catalog/medications/pathologies')) {
      return http.Response(
        '{"data":[{"pathologie":"Asthme","count":1},'
        '{"pathologie":"Rhume","count":2},'
        '{"pathologie":"Douleur","count":3}]}',
        200,
      );
    }
    if (path.endsWith('/catalog/medications/stock')) {
      final ids =
          req.url.queryParameters['ids']?.split(',') ?? const <String>[];
      final rows = [
        for (var i = 0; i < ids.length; i++)
          '{"medication_id":"${ids[i]}","quantity":${120 - i * 10}}',
      ];
      return http.Response('{"data":[${rows.join(',')}]}', 200);
    }
    if (path.endsWith('/catalog/medications')) {
      return http.Response(
          '{"data":[${_meds.map((e) => '${_json(e)}').join(',')}],"meta":{"total":${_meds.length}}}',
          200);
    }
    if (path.endsWith('/branches')) {
      return http.Response(
          '{"data":[{"id":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb","name":"Pharmacie Centrale"}]}',
          200);
    }
    if (path.endsWith('/customers')) {
      return http.Response('{"data":[]}', 200);
    }
    return http.Response('{"data":[]}', 200);
  }));
}

String _json(Map<String, dynamic> m) {
  final parts = m.entries.map((e) {
    final v = e.value;
    if (v is num) return '"${e.key}":$v';
    return '"${e.key}":"${v.toString().replaceAll('"', r'\"')}"';
  });
  return '{${parts.join(',')}}';
}

Widget _host(Widget child, {required Size size}) {
  return MediaQuery(
    data: MediaQueryData(size: size, devicePixelRatio: 1),
    child: ChangeNotifierProvider<AuthStore>.value(
      value: AuthStore.instance,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          brightness: Brightness.dark,
          fontFamily: 'SegoeCapture',
          useMaterial3: true,
        ),
        home: RepaintBoundary(key: const ValueKey('capture'), child: child),
      ),
    ),
  );
}

Future<void> _pump(
  WidgetTester tester,
  Widget page, {
  required Size size,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(_host(page, size: size));
  await tester.pump(const Duration(milliseconds: 800));
  await tester.pump(const Duration(milliseconds: 800));
}

Future<void> _shot(WidgetTester tester, String name) async {
  if (!_capture) return;
  await expectLater(
    find.byKey(const ValueKey('capture')),
    matchesGoldenFile('../$_captureDir/$name.png'),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Polices chargées une seule fois, même hors mode capture : le rendu doit
  // être identique en CI (sinon la police de test Ahem élargit les libellés et
  // provoque des débordements qui n'existent pas dans l'application).
  setUpAll(_loadSegoeFont);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ApiClient.resetClientForTesting();
    _mockApi();
  });
  tearDown(() => ApiClient.resetClientForTesting());

  for (final (name, size) in <(String, Size)>[
    ('maquette1_pc_1366x768', const Size(1366, 768)),
    ('maquette1_pc_1920x1080', const Size(1920, 1080)),
    ('maquette1_tablette_1024x768', const Size(1024, 768)),
    ('maquette1_smartphone_390x844', const Size(390, 844)),
  ]) {
    testWidgets('capture caisse $name', (tester) async {
      await _pump(
        tester,
        PosPage(initialItems: _medications.take(2).toList()),
        size: size,
      );
      expect(find.byType(PosPage), findsOneWidget);
      if (!_allowKnownExceptions) expect(tester.takeException(), isNull);
      await _shot(tester, name);
    });
  }

  for (final (name, size) in <(String, Size)>[
    ('maquette3_pc_1366x768', const Size(1366, 768)),
    ('maquette3_pc_1920x1080', const Size(1920, 1080)),
    ('maquette3_smartphone_390x844', const Size(390, 844)),
  ]) {
    testWidgets('capture recherche thérapeutique $name', (tester) async {
      await _pump(
        tester,
        const TherapeuticPage(embedded: true),
        size: size,
      );
      expect(find.text('Assistant Thérapeutique'), findsOneWidget);
      if (!_allowKnownExceptions) expect(tester.takeException(), isNull);
      await _shot(tester, name);
    });
  }
}
