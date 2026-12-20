// MR-POS-01 — Tests fonctionnels : maquette 1 ↔ maquette 3, panier unique et
// moteur commercial unique (aucune logique financière dupliquée).
import 'dart:convert';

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
import 'package:pharma_maroc_gold/core/services/receipt_pdf.dart';
import 'package:pharma_maroc_gold/features/pos/pos_page.dart';
import 'package:pharma_maroc_gold/features/pos/therapeutic/therapeutic_page.dart';
import 'package:pharma_maroc_gold/features/pos/therapeutic/therapeutic_service.dart';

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

List<Medication> get _medications =>
    _meds.map((e) => Medication.fromJson(e)).toList();

http.Response _jsonResponse(Object body) => http.Response(jsonEncode(body), 200);

void _mockApi({
  List<Map<String, dynamic>>? salesSink,
  List<Uri>? medUris,
  List<Map<String, dynamic>>? customers,
}) {
  ApiClient.setClientForTesting(http_testing.MockClient((req) async {
    final path = req.url.path;
    if (path.endsWith('/catalog/medications/pathologies')) {
      return _jsonResponse({
        'data': [
          {'pathologie': 'Asthme', 'count': 1},
          {'pathologie': 'Douleur', 'count': 2},
        ],
      });
    }
    if (path.endsWith('/catalog/medications/facets')) {
      return _jsonResponse({
        'data': {
          'forms': [
            {'label': 'Comprimé', 'value': 'Comprimé', 'total': 2},
            {'label': 'Poudre', 'value': 'Poudre', 'total': 1},
          ],
          'laboratories': [],
          'dosages': [],
          'statuses': [],
          'indications_total': 3,
        },
      });
    }
    if (path.endsWith('/catalog/medications/stock')) {
      final ids = req.url.queryParameters['ids']?.split(',') ?? const [];
      return _jsonResponse({
        'data': [
          for (var i = 0; i < ids.length; i++)
            {'medication_id': ids[i], 'quantity': 100 - i},
        ],
      });
    }
    if (path.endsWith('/catalog/medications')) {
      medUris?.add(req.url);
      return _jsonResponse({'data': _meds, 'meta': {'total': _meds.length}});
    }
    if (path.endsWith('/branches')) {
      return _jsonResponse({
        'data': [
          {
            'id': 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
            'name': 'Pharmacie Centrale',
          },
        ],
      });
    }
    if (path.endsWith('/customers')) {
      return _jsonResponse({'data': customers ?? const []});
    }
    if (path.endsWith('/sales') && req.method == 'POST') {
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      salesSink?.add(body);
      return _jsonResponse({'data': {'number': 'POS-000001'}});
    }
    return _jsonResponse({'data': []});
  }));
}

Widget _host(Widget child, {required Size size}) {
  return MediaQuery(
    data: MediaQueryData(size: size, devicePixelRatio: 1),
    child: ChangeNotifierProvider<AuthStore>.value(
      value: AuthStore.instance,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(brightness: Brightness.dark, useMaterial3: true),
        home: child,
      ),
    ),
  );
}

Future<void> _pump(
  WidgetTester tester,
  Widget page, {
  Size size = const Size(1366, 768),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(_host(page, size: size));
  await tester.pump(const Duration(milliseconds: 700));
  await tester.pump(const Duration(milliseconds: 700));
}

void _mockPrinting() {
  const channel = MethodChannel('net.nfet.printing');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, (call) async => null);
  addTearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ApiClient.resetClientForTesting();
  });
  tearDown(() => ApiClient.resetClientForTesting());

  test('MR-POS-01 — service thérapeutique : domaines réels + filtres API',
      () async {
    final uris = <Uri>[];
    _mockApi(medUris: uris);
    final domains = await TherapeuticService.instance.loadDomains();
    expect(domains.map((d) => d.label), contains('Asthme'));
    expect(domains.firstWhere((d) => d.label == 'Douleur').count, 2);

    final meds = await TherapeuticService.instance.search(
      domain: 'Asthme',
      query: 'douleur',
    );
    expect(meds.length, 3);
    final last = uris.last;
    expect(last.queryParameters['pathologie'], 'Asthme');
    expect(last.queryParameters['q'], 'douleur');
  });

  testWidgets('MR-POS-01 — maquette 3 : mono/multi + validation retourne '
      'la sélection', (tester) async {
    _mockApi();
    List<Medication>? picked;
    await _pump(
      tester,
      TherapeuticPage(
        embedded: true,
        onValidate: (list) => picked = list,
      ),
    );
    expect(find.text('Assistant Thérapeutique'), findsOneWidget);
    expect(find.byKey(const ValueKey('therapeutic-domain')), findsOneWidget);

    // Multiple (défaut) : deux sélections conservées.
    await tester.tap(find.byKey(
        const ValueKey('therapeutic-check-22222222-2222-4222-8222-222222222222')));
    await tester.pump();
    await tester.tap(find.byKey(
        const ValueKey('therapeutic-check-33333333-3333-4333-8333-333333333333')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('therapeutic-validate')));
    await tester.pump();
    expect(picked, isNotNull);
    expect(picked!.length, 2);
  });

  testWidgets('MR-POS-01 — intégration : « Autre » ajoute au panier existant '
      'sans perte, une seule vente', (tester) async {
    _mockPrinting();
    final sales = <Map<String, dynamic>>[];
    _mockApi(salesSink: sales);

    await _pump(tester, PosPage(initialItems: _medications.take(1).toList()));
    expect(find.byKey(const ValueKey('pos-product-grid')), findsOneWidget);
    expect(find.byKey(const ValueKey('pos-cart-panel')), findsOneWidget);
    expect(find.text('Panier de vente (1)'), findsOneWidget);

    // Maquette 3 via le bouton « Autre ».
    await tester.tap(find.byKey(const ValueKey<String>('pos-category-autre')));
    await tester.pump();
    expect(find.byType(TherapeuticPage), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 700));

    await tester.tap(find.byKey(
        const ValueKey('therapeutic-check-22222222-2222-4222-8222-222222222222')));
    await tester.pump();
    await tester.tap(find.byKey(
        const ValueKey('therapeutic-check-33333333-3333-4333-8333-333333333333')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('therapeutic-validate')));
    await tester.pump(const Duration(milliseconds: 700));

    // Retour automatique à la caisse + panier conservé et enrichi.
    expect(find.byType(TherapeuticPage), findsNothing);
    expect(find.text('Panier de vente (3)'), findsOneWidget);
    expect(sales, isEmpty, reason: 'la recherche n’enregistre aucune vente');

    // Paiement carte (le mot de passe n'est pas demandé en caisse), une seule
    // vente avec les 3 lignes et un clientSaleId idempotent complet.
    await tester.tap(find.byKey(const ValueKey('pos-pay-card')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('pos-checkout')));
    await tester.pump(const Duration(milliseconds: 900));

    expect(sales.length, 1);
    expect(sales.first['items'], hasLength(3));
    expect(sales.first['saleType'], 'pos');
    expect('${sales.first['clientSaleId']}', contains('-'));
    expect('${sales.first['clientSaleId']}', isNot(contains('NaN')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('MR-POS-01 — crédit : vente enregistrée sans encaissement immédiat',
      (tester) async {
    _mockPrinting();
    final sales = <Map<String, dynamic>>[];
    _mockApi(
      salesSink: sales,
      customers: [
        {'id': 'cust-1', 'first_name': 'Ahmed', 'last_name': 'Beni'},
      ],
    );
    // Client requis pour tracer le solde dû (injecté comme dans un retour
    // depuis le mini-POS ; le sélecteur tactile reste testé ailleurs).
    await _pump(
      tester,
      PosPage(
        initialItems: _medications.take(1).toList(),
        initialCustomerId: 'cust-1',
      ),
    );

    await tester.tap(find.byKey(const ValueKey('pos-pay-credit')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('pos-checkout')));
    await tester.pump(const Duration(milliseconds: 900));

    expect(sales, hasLength(1));
    expect(sales.first['saleType'], 'credit');
    expect((sales.first['payments'] as List).first['method'], 'credit');
  });

  testWidgets('MR-POS-01 — raccourcis F1/F3/F5 et réimpression depuis la caisse',
      (tester) async {
    _mockPrinting();
    _mockApi();
    await _pump(tester, PosPage(initialItems: _medications.take(1).toList()));

    // F3 : le chèque est refusé sans créer de vente.
    await tester.sendKeyEvent(LogicalKeyboardKey.f3);
    await tester.pump();
    expect(find.textContaining('Chèque non pris en charge'), findsOneWidget);

    // F4 : crédit sélectionné ⇒ l'encaissement exige un client.
    await tester.sendKeyEvent(LogicalKeyboardKey.f4);
    await tester.pump();
    expect(
        find.text('Vente à crédit — facture générée (client requis)'),
        findsOneWidget,
        reason: 'F4 doit sélectionner le mode crédit');
    // On vide le SnackBar F3 pour que le nouveau message soit visible.
    ScaffoldMessenger.of(tester.element(find.byType(PosPage)))
        .clearSnackBars();
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('pos-checkout')));
    await tester.pump();
    expect(find.textContaining('Sélectionnez un client'), findsOneWidget);

    // F1 : retour aux espèces ⇒ le montant reçu devient requis.
    await tester.sendKeyEvent(LogicalKeyboardKey.f1);
    await tester.pump();
    ScaffoldMessenger.of(tester.element(find.byType(PosPage)))
        .clearSnackBars();
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('pos-checkout')));
    await tester.pump();
    expect(find.textContaining('Montant reçu insuffisant'), findsOneWidget);

    // Réimpression : action présente dans la caisse et tap sans exception.
    // Le message exact dépend de l'état statique du dernier ticket imprimé
    // (session de test), il n'est donc pas asserté ici.
    expect(find.byKey(const ValueKey('pos-action-reprint')), findsOneWidget);
    ScaffoldMessenger.of(tester.element(find.byType(PosPage)))
        .clearSnackBars();
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('pos-action-reprint')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  });

  test('MR-POS-01 — ticket : génération PDF logicielle (sans imprimante)',
      () async {
    final bytes = await ReceiptPdf.buildSaleReceiptBytes(
      lines: [
        const CartLineLike(
          name: 'Doliprane 1000mg',
          quantity: 2,
          unitPrice: 18.50,
          tvaRate: 20,
        ),
      ],
      pharmacyName: 'Pharmacie Centrale',
      locale: 'fr',
      amountReceived: 40,
      change: 3,
    );
    expect(bytes.length, greaterThan(100));
    expect(bytes.sublist(0, 4), orderedEquals(<int>[0x25, 0x50, 0x44, 0x46]));
    // La réimpression effective (`ReceiptPdf.reprintLast`) est couverte par
    // l'action « Ticket » de la caisse ; elle nécessite une imprimante ou un
    // mock de plateforme complet ( voir limite matérielle du rapport ).
  });
}
