// Tests du modèle panier POS — RÈGLE TTC validée le 19/11/2026.
// Les valeurs attendues sont celles du moteur central (calculations.dart),
// strictement alignées sur l'Edge (sale_financials.test.ts).
import 'package:flutter_test/flutter_test.dart';
import 'package:pharma_maroc_gold/features/pos/pos_models.dart';
import 'package:pharma_maroc_gold/core/models/medication.dart';

Medication med({
  String id = 'm1',
  double priceSale = 100,
  double tvaRate = 20,
}) =>
    Medication(id: id, name: 'Médicament $id', priceSale: priceSale, tvaRate: tvaRate);

void main() {
  group('CartLine — règle TTC (TVA extraite, jamais ajoutée)', () {
    test('TTC 100 × 2, TVA 20% : total = TTC net, TVA incluse 33,33', () {
      final line = CartLine(medication: med(priceSale: 100), quantity: 2);
      expect(line.gross, 200);
      expect(line.net, 200);
      expect(line.tvaAmount, closeTo(33.33, 1e-9));
      expect(line.total, 200);
    });

    test('remise de ligne 10% : TVA incluse extraite du net', () {
      final line = CartLine(
        medication: med(priceSale: 100),
        quantity: 3,
        discountPercent: 10,
      );
      expect(line.gross, 300);
      expect(line.discountAmount, 30);
      expect(line.net, 270);
      expect(line.tvaAmount, closeTo(45, 1e-9));
      expect(line.total, 270);
    });

    test('remise de 100% -> net nul', () {
      final line = CartLine(medication: med(priceSale: 100), discountPercent: 100);
      expect(line.net, 0);
      expect(line.total, 0);
      expect(line.tvaAmount, 0);
    });

    test('arrondis flottants maîtrisés', () {
      final line = CartLine(
        medication: med(priceSale: 99.99),
        quantity: 3,
        discountPercent: 33.33,
      );
      // Attendu indépendant :
      //   brut = 99.99 × 3 = 299.97
      //   remise 33.33 % = 299.97 × 0.3333 = 99.980001 → net = 199.989999
      //   TVA incluse 20 % = 199.989999 − 166.658332… = 33.331666… → 33.33
      expect(line.net, closeTo(199.989999, 1e-9));
      expect(line.total, closeTo(199.989999, 1e-9));
      expect(line.tvaAmount, closeTo(33.33, 1e-9));
    });

    test('payload en snake_case conforme API', () {
      final line = CartLine(medication: med(priceSale: 50), quantity: 2, unitPrice: 45);
      expect(line.toPayload(), {
        'medication_id': 'm1',
        'quantity': 2,
        'unit_price': 45,
        'discount': 0,
      });
    });

    test('toSaleLine convertit le taux en fraction (helper central)', () {
      final line = CartLine(medication: med(priceSale: 100, tvaRate: 20));
      final sl = line.toSaleLine();
      expect(sl.tvaRate, closeTo(0.2, 1e-12));
      expect(sl.lineNet, 100);
      expect(sl.lineTva, closeTo(16.67, 1e-9));
    });
  });

  group('Cart — règle TTC (remises sur le TTC, TVA après remise)', () {
    test('sous-total TTC et TVA incluse par produit', () {
      final cart = Cart(lines: [
        CartLine(medication: med(priceSale: 100), quantity: 1),
        CartLine(medication: med(id: 'm2', priceSale: 50, tvaRate: 10), quantity: 2),
      ]);
      expect(cart.subtotal, 200);
      expect(cart.tvaTotal, closeTo(25.76, 1e-9)); // 16,67 + 9,09
      expect(cart.total, 200);
      expect(cart.totals.discount, 0);
    });

    test('remise globale % sur le TTC (pas sur la TVA)', () {
      final cart = Cart(
        lines: [CartLine(medication: med(priceSale: 100), quantity: 2)],
        globalDiscountPercent: 10,
      );
      expect(cart.subtotal, 200);
      expect(cart.globalDiscount, 20);
      expect(cart.total, 180);
      expect(cart.tvaTotal, closeTo(30, 1e-9)); // TVA incluse de 180 @ 20%
      expect(cart.totals.discount, 20);
    });

    test('remise globale fixe simple', () {
      final cart = Cart(
        lines: [CartLine(medication: med(priceSale: 100))],
        globalDiscountFixed: 10,
      );
      expect(cart.total, 90);
      expect(cart.tvaTotal, closeTo(15, 1e-9));
      expect(cart.totals.discount, 10);
    });

    test('remise globale plafonnée : jamais de total négatif', () {
      final cart = Cart(
        lines: [CartLine(medication: med(priceSale: 100))],
        globalDiscountFixed: 500,
      );
      expect(cart.globalDiscount, 100);
      expect(cart.total, 0);
      expect(cart.tvaTotal, 0);
    });

    test('add fusionne les lignes du même médicament', () {
      final cart = Cart();
      cart.add(med(), quantity: 2);
      cart.add(med(), quantity: 3);
      expect(cart.itemCount, 5);
      expect(cart.lines.length, 1);
    });

    test('removeLine et clear', () {
      final cart = Cart(lines: [
        CartLine(medication: med(priceSale: 10), quantity: 1),
        CartLine(medication: med(id: 'm2', priceSale: 20), quantity: 1),
      ]);
      cart.removeLine('m2');
      expect(cart.lines.length, 1);
      cart.clear();
      expect(cart.isEmpty, true);
      expect(cart.total, 0);
    });

    test('itemCount compte les unités', () {
      final cart = Cart(lines: [
        CartLine(medication: med(priceSale: 10), quantity: 2),
        CartLine(medication: med(id: 'm2', priceSale: 20), quantity: 1),
      ]);
      expect(cart.itemCount, 3);
    });
  });
}
