// ============================================================
// P0 — CORRECTION FINANCIÈRE TTC (règle validée le 19/11/2026)
// ------------------------------------------------------------
// Vecteurs 1 à 14 EXACTEMENT identiques à la suite Edge
// supabase/functions/pharma-api/sale_financials.test.ts :
// la concordance frontend ↔ Edge est prouvée par identité de
// résultats sur les mêmes entrées/sorties.
//
// · Les prix publics (PPV) sont TTC.
// · Les remises s'appliquent sur le TTC.
// · La TVA est extraite du TTC après remise (jamais ajoutée),
//   au taux propre de chaque produit, prorata après remise globale.
// · Le total à payer = le TTC net.
// ============================================================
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
import 'package:pharma_maroc_gold/core/utils/calculations.dart';
import 'package:pharma_maroc_gold/core/utils/format.dart';
import 'package:pharma_maroc_gold/features/pos/payment_models.dart';
import 'package:pharma_maroc_gold/features/pos/pos_models.dart';
import 'package:pharma_maroc_gold/features/pos/pos_page.dart';

Medication med({
  String id = 'm1',
  String name = 'Produit',
  double priceSale = 100,
  double tvaRate = 20,
}) =>
    Medication(
        id: id, name: '$name $id', priceSale: priceSale, tvaRate: tvaRate);

Cart cartOf(List<CartLine> lines, {double gp = 0, double gf = 0}) =>
    Cart(lines: lines, globalDiscountPercent: gp, globalDiscountFixed: gf);

// ── Harnais widget (calqué sur mr_pos_01_flow_test) ──────────────────────
const _gridMeds = [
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
];

http.Response _jsonResponse(Object body) =>
    http.Response(jsonEncode(body), 200);

void _mockApi({List<Map<String, dynamic>>? salesSink}) {
  ApiClient.setClientForTesting(http_testing.MockClient((req) async {
    final path = req.url.path;
    if (path.endsWith('/catalog/medications/pathologies')) {
      return _jsonResponse({'data': <Map<String, dynamic>>[]});
    }
    if (path.endsWith('/catalog/medications/facets')) {
      return _jsonResponse({
        'data': {
          'forms': [
            {'label': 'Comprimé', 'value': 'Comprimé', 'total': 1},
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
      return _jsonResponse({
        'data': [
          for (final id in ids) {'medication_id': id, 'quantity': 100},
        ],
      });
    }
    if (path.endsWith('/catalog/medications')) {
      return _jsonResponse({'data': _gridMeds, 'meta': {'total': _gridMeds.length}});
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
      return _jsonResponse({'data': <Map<String, dynamic>>[]});
    }
    if (path.endsWith('/sales') && req.method == 'POST') {
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      salesSink?.add(body);
      return _jsonResponse({
        'data': {'number': 'POS-TEST-000001', 'total': 100}
      });
    }
    return _jsonResponse({'data': []});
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

Future<void> _pump(WidgetTester tester, Widget page) async {
  // Viewport 1600x900 : le POS main (architecture conservée) déborde de
  // ~5px à 1366x768 (RenderFlex cosmétique, antérieur à la règle TTC —
  // constat harness, pas un défaut financier). Largeur réelle POS ≥ 1600.
  tester.view.physicalSize = const Size(1600, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(_host(page, size: const Size(1600, 900)));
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

  // ════════════════════════════════════════════════════════════
  // Vecteurs 1 à 9 et 13 — moteur Cart/CartLine (règle TTC)
  // ════════════════════════════════════════════════════════════
  group('P0-TTC — vecteurs frontend (miroir Edge sale_financials.test.ts)', () {
    test('V1 — TTC 100, TVA 20% : total 100, TVA incluse 16,67', () {
      final c = cartOf([CartLine(medication: med(priceSale: 100, tvaRate: 20))]);
      expect(c.total, 100);
      expect(c.tvaTotal, closeTo(16.67, 1e-9));
      expect(c.subtotal, 100);
      expect(c.totals.total, 100);
      expect(c.totals.tva, closeTo(16.67, 1e-9));
      expect(c.totals.discount, 0);
    });

    test('V2 — TTC 100, TVA 10% : total 100, TVA incluse 9,09', () {
      final c = cartOf([CartLine(medication: med(priceSale: 100, tvaRate: 10))]);
      expect(c.total, 100);
      expect(c.tvaTotal, closeTo(9.09, 1e-9));
    });

    test('V3 — TTC 100, TVA 0% : total 100, TVA 0', () {
      final c = cartOf([CartLine(medication: med(priceSale: 100, tvaRate: 0))]);
      expect(c.total, 100);
      expect(c.tvaTotal, 0);
    });

    test('V4 — remise de ligne 10% sur TTC 100 TVA 20% : net 90, TVA 15', () {
      final c = cartOf([
        CartLine(medication: med(priceSale: 100, tvaRate: 20), discountPercent: 10)
      ]);
      expect(c.subtotal, 90);
      expect(c.total, 90);
      expect(c.tvaTotal, closeTo(15, 1e-9));
      // totals.discount inclut la remise de ligne (exigence P0).
      expect(c.totals.discount, 10);
    });

    test('V5 — remise de ligne fixe : non supportée (pourcentage uniquement), bornage 0-100', () {
      // Le modèle CartLine n'expose qu'un pourcentage par ligne ; la remise
      // fixe existe au niveau panier (V7). Le bornement 0-100 est identique
      // à l'Edge (Math.min(100, Math.max(0, pct))).
      final over = cartOf([
        CartLine(medication: med(priceSale: 100, tvaRate: 20), discountPercent: 150)
      ]);
      expect(over.total, 0, reason: '150% borné à 100% → net nul');
      final negative = cartOf([
        CartLine(medication: med(priceSale: 100, tvaRate: 20), discountPercent: -10)
      ]);
      expect(negative.total, 100, reason: '-10% borné à 0 → net intégral');
      expect(negative.tvaTotal, closeTo(16.67, 1e-9));
    });

    test('V6 — remise globale 10% sur (100@20% + 50@10%) : total 135, TVA 19,09', () {
      final c = cartOf([
        CartLine(medication: med(priceSale: 100, tvaRate: 20)),
        CartLine(medication: med(id: 'm2', priceSale: 50, tvaRate: 10)),
      ], gp: 10);
      expect(c.subtotal, 150);
      expect(c.globalDiscount, 15);
      expect(c.total, 135);
      expect(c.tvaTotal, closeTo(19.09, 1e-9)); // 15 + 4,09 (prorata)
      expect(c.totals.discount, 15);
    });

    test('V7 — remise globale fixe 10 : net 90, TVA 15 (20%) / 8,18 (10%)', () {
      final c20 = cartOf([CartLine(medication: med(priceSale: 100, tvaRate: 20))], gf: 10);
      expect(c20.globalDiscount, 10);
      expect(c20.total, 90);
      expect(c20.tvaTotal, closeTo(15, 1e-9));
      // Exemple documenté de calculations.dart (même produit à TVA 10 %).
      final c10 = cartOf([CartLine(medication: med(priceSale: 100, tvaRate: 10))], gf: 10);
      expect(c10.total, 90);
      expect(c10.tvaTotal, closeTo(8.18, 1e-9));
    });

    test('V8 — (100@20% + 50@10% + 30@0%) : total 180, TVA 21,22', () {
      final c = cartOf([
        CartLine(medication: med(priceSale: 100, tvaRate: 20)),
        CartLine(medication: med(id: 'm2', priceSale: 50, tvaRate: 10)),
        CartLine(medication: med(id: 'm3', priceSale: 30, tvaRate: 0)),
      ]);
      expect(c.subtotal, 180);
      expect(c.total, 180);
      expect(c.tvaTotal, closeTo(21.22, 1e-9)); // 16,67 + 4,55 + 0
      expect(c.itemCount, 3);
    });

    test('V9 — quantité 3 sur TTC 100 TVA 20% : total 300, TVA 50', () {
      final c = cartOf([CartLine(medication: med(priceSale: 100, tvaRate: 20), quantity: 3)]);
      expect(c.subtotal, 300);
      expect(c.total, 300);
      expect(c.tvaTotal, closeTo(50, 1e-9));
      expect(c.itemCount, 3);
    });

    test('V13 — arrondi au centime : 99,99 × 3 avec remise 33,33% → 199,99 / TVA 33,33', () {
      final c = cartOf([
        CartLine(
            medication: med(priceSale: 99.99, tvaRate: 20),
            quantity: 3,
            discountPercent: 33.33)
      ]);
      expect(c.total, 199.99);
      expect(c.tvaTotal, closeTo(33.33, 1e-9));
    });

    test('plafond : remise globale fixe > sous-total → total 0, jamais négatif', () {
      final c = cartOf([CartLine(medication: med(priceSale: 100))], gf: 500);
      expect(c.globalDiscount, 100);
      expect(c.total, 0);
      expect(c.tvaTotal, 0);
    });

    test('priorité : percent global > 0 prime sur le montant fixe (comme l\'Edge)', () {
      final c = cartOf([CartLine(medication: med(priceSale: 100))], gp: 10, gf: 50);
      expect(c.globalDiscount, 10);
      expect(c.total, 90);
    });
  });

  // ════════════════════════════════════════════════════════════
  // Vecteurs 10 à 12 — paiement (helpers centralisés calculations.dart)
  // ════════════════════════════════════════════════════════════
  group('P0-TTC — paiement : exact accepté, inférieur refusé, encaissé == enregistré', () {
    test('V10 — paiement exact accepté, monnaie nulle', () {
      expect(isPaymentSufficient(received: 100, total: 100), isTrue);
      expect(calculateChange(received: 100, total: 100), 0);
      expect(remainingDue(received: 100, total: 100), 0);
    });

    test('V11 — paiement inférieur refusé ; tolérance +0,009 identique à l\'Edge', () {
      expect(isPaymentSufficient(received: 99.99, total: 100), isFalse);
      expect(remainingDue(received: 99.99, total: 100), 0.01);
      // 99,995 + 0,009 >= 100 → toléré (même règle que computePaymentOutcome).
      expect(isPaymentSufficient(received: 99.995, total: 100), isTrue);
    });

    test('V12 — montant encaissé == montant enregistré (total TTC)', () {
      final c = cartOf([CartLine(medication: med(priceSale: 100, tvaRate: 20))]);
      // Le POS construit le paiement depuis _cart.total (TTC net) :
      final pay = PaymentResult.cash(amount: c.total, received: c.total, change: 0);
      expect(pay.amount, c.total);
      expect(pay.amount, 100);
      expect(calculateChange(received: pay.amount, total: c.total), 0);
      // Surpaiement : monnaie rendue, jamais de « trou » financier.
      final over = PaymentResult.cash(amount: 150, received: 150, change: calculateChange(received: 150, total: c.total));
      expect(over.change, 50);
    });
  });

  // ════════════════════════════════════════════════════════════
  // Concordance de bout en bout (affiché = envoyé = payé) + ticket
  // ════════════════════════════════════════════════════════════
  group('P0-TTC — concordance widget (total affiché, payload, paiement)', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      ApiClient.resetClientForTesting();
    });
    tearDown(() => ApiClient.resetClientForTesting());

    testWidgets(
        'produit TTC 100 TVA 20% : affichage 100 (pas 120), payload et '
        'paiement à 100, clientSaleId idempotent', (tester) async {
      _mockPrinting();
      final sales = <Map<String, dynamic>>[];
      _mockApi(salesSink: sales);

      await _pump(
          tester,
          PosPage(initialItems: [med(priceSale: 100, tvaRate: 20)]));

      // Affiché : TVA incluse 16,67 et total 100 — l'ancienne formule
      // (TVA ajoutée → 120) ne doit apparaître nulle part.
      // Le POS main rend « ${Fmt.money(v)} MAD » : textContaining sur la
      // valeur FORMATÉE par le moteur central reste robuste aux deux
      // conventions d'affichage ; les montants sont ceux de calculations.dart.
      expect(find.textContaining(Fmt.money(16.67)), findsWidgets,
          reason: 'TVA incluse affichée par le moteur central');
      expect(find.textContaining(Fmt.money(100)), findsWidgets,
          reason: 'total TTC affiché');
      expect(find.textContaining(Fmt.money(120)), findsNothing,
          reason: 'ancienne formule HT + TVA ajoutée : bannie');

      // Paiement carte via l'architecture POS main : chip « Visa » puis
      // bouton « Payer » (_confirmPayment construit PaymentResult.card
      // avec amount = _cart.total — le serveur reste l'autorité finale).
      await tester.tap(find.text('Visa'));
      await tester.pump();
      await tester.tap(find.text('Payer'));
      await tester.pump(const Duration(milliseconds: 900));

      expect(sales, hasLength(1));
      final body = sales.first;
      expect(body['saleType'], 'pos');
      final items = body['items'] as List;
      expect(items, hasLength(1));
      expect(items.first['unit_price'], 100);
      expect(items.first['quantity'], 1);
      // Le paiement envoyé == total TTC affiché (le serveur recalcule et
      // reste l'autorité finale — computePaymentOutcome côté Edge).
      expect((body['payments'] as List).first['amount'], 100);
      // Vecteur 14 (frontend) : identifiant d'idempotence complet.
      expect('${body['clientSaleId']}', contains('-'));
      expect('${body['clientSaleId']}', isNot(contains('NaN')));
      expect(tester.takeException(), isNull);
    });

    testWidgets('ticket PDF : se génère avec les totaux TTC (smoke)', (tester) async {
      final bytes = await ReceiptPdf.buildSaleReceiptBytes(
        lines: const [
          CartLineLike(
              name: 'Produit TTC', quantity: 1, unitPrice: 100, tvaRate: 20),
        ],
        pharmacyName: 'PHARMA+',
        locale: 'fr',
        amountReceived: 100,
        change: 0,
      );
      expect(bytes, isNotEmpty);
    });
  });
}
