// Vue classique POS (tableau) — vérifie les correctifs demandés en production :
//  · suppression de la barre de recherche, du scan et des cartes KPI catégories
//  · remplacement par la barre de catégories tactile
//  · produits en 3 colonnes remplies colonne par colonne (1,4,7 / 2,5,8 / 3,6,9)
//  · remplacement de l'ancien panneau de caisse par le panneau tactile
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pharma_maroc_gold/core/services/api_client.dart';
import 'package:pharma_maroc_gold/core/services/auth_store.dart';
import 'package:pharma_maroc_gold/features/pos/pos_page.dart';

/// 7 produits synthétiques pour prouver le remplissage colonne par colonne.
List<Map<String, dynamic>> _meds(int count) => [
      for (var i = 0; i < count; i++)
        {
          'id': '0000000${i + 1}-1111-4111-8111-111111111111',
          'name': 'Produit ${i + 1}',
          'dci': 'DCI ${i + 1}',
          'dosage': '${(i + 1) * 100} mg',
          'form': i.isEven ? 'Comprimé' : 'Gélule',
          'laboratory_name': 'Labo ${i + 1}',
          'price_sale': 10.0 + i,
          'tva_rate': 20,
        },
    ];

http.Response _json(Object body) => http.Response(jsonEncode(body), 200);

void _mockApi({required List<Map<String, dynamic>> meds}) {
  ApiClient.setClientForTesting(http_testing.MockClient((req) async {
    final path = req.url.path;
    if (path.endsWith('/catalog/medications/pathologies')) {
      return _json({'data': []});
    }
    if (path.endsWith('/catalog/medications/facets')) {
      return _json({
        'data': {
          'forms': [
            {'label': 'Comprimé', 'value': 'Comprimé', 'total': 4},
            {'label': 'Gélule', 'value': 'Gélule', 'total': 3},
          ],
          'laboratories': [],
          'dosages': [],
          'statuses': [],
          'indications_total': 0,
        },
      });
    }
    if (path.endsWith('/catalog/medications/stock')) {
      final ids = req.url.queryParameters['ids']?.split(',') ?? const [];
      return _json({
        'data': [
          for (final id in ids) {'medication_id': id, 'quantity': 50},
        ],
      });
    }
    if (path.endsWith('/catalog/medications')) {
      return _json({'data': meds, 'meta': {'total': meds.length}});
    }
    if (path.endsWith('/branches')) {
      return _json({
        'data': [
          {'id': 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'name': 'Pharmacie'},
        ],
      });
    }
    return _json({'data': []});
  }));
}

Widget _host(Widget child, {required Size size}) => MediaQuery(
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

Future<void> _pump(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(_host(const PosPage(), size: size));
  await tester.pump(const Duration(milliseconds: 700));
  await tester.pump(const Duration(milliseconds: 700));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ApiClient.resetClientForTesting();
  });
  tearDown(() => ApiClient.resetClientForTesting());

  testWidgets(
      'vue classique : catégories tactiles, 3 colonnes, panneau tactile, '
      'sans recherche/scan/KPI', (tester) async {
    final meds = _meds(7);
    _mockApi(meds: meds);

    await _pump(tester, const Size(1366, 768));

    // Bascule vers la vue classique (bouton d'en-tête).
    await tester.tap(find.byKey(const ValueKey('pos-toggle-view')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));

    // 1) La barre de catégories tactile remplace recherche + scan + KPI.
    expect(find.text('Tous'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('pos-category-autre')),
        findsOneWidget);
    expect(find.text('Scanner un produit'), findsNothing);
    expect(find.byKey(const ValueKey('pos-product-grid')), findsNothing);

    // 2) L'ancien tableau mono-colonne a disparu.
    expect(find.text('PRODUIT'), findsNothing);
    expect(find.text('QTÉ'), findsNothing);

    // 3) Les 7 produits sont affichés (3 colonnes).
    for (var i = 0; i < meds.length; i++) {
      expect(find.text('Produit ${i + 1}'), findsOneWidget);
    }

    final p1 = tester.getCenter(find.text('Produit 1'));
    final p2 = tester.getCenter(find.text('Produit 2'));
    final p3 = tester.getCenter(find.text('Produit 3'));
    final p4 = tester.getCenter(find.text('Produit 4'));
    final p5 = tester.getCenter(find.text('Produit 5'));
    final p6 = tester.getCenter(find.text('Produit 6'));

    // Trois colonnes distinctes (x croissants).
    expect(p1.dx, lessThan(p2.dx));
    expect(p2.dx, lessThan(p3.dx));

    // Remplissage COLONNE PAR COLONNE : 1,4,7 · 2,5,8 · 3,6,9.
    expect(p4.dx, closeTo(p1.dx, 1.0), reason: 'Produit 4 dans la colonne 1');
    expect(p5.dx, closeTo(p2.dx, 1.0), reason: 'Produit 5 dans la colonne 2');
    expect(p6.dx, closeTo(p3.dx, 1.0), reason: 'Produit 6 dans la colonne 3');
    expect(p4.dy, greaterThan(p1.dy));
    expect(p5.dy, greaterThan(p2.dy));
    expect(p6.dy, greaterThan(p3.dy));

    // 4) Le panneau de caisse tactile remplace l'ancien panneau classique.
    expect(find.byKey(const ValueKey('pos-cart-panel')), findsOneWidget);
    expect(find.text('Panier de vente (0)'), findsOneWidget);
    expect(find.text('Moyen de paiement'), findsOneWidget);

    // 5) Ajout au panier depuis une cellule produit.
    await tester.tap(find.text('Produit 1'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Panier de vente (1)'), findsOneWidget);
  });
}
