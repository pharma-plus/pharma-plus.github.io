import 'package:flutter_test/flutter_test.dart';
import 'package:pharma_maroc_gold/core/utils/calculations.dart';

/// RÈGLE FINANCIÈRE VALIDÉE (19/11/2026) — prix publics TTC.
/// Une remise s'applique sur le TTC, puis la TVA est recalculée sur la base
/// taxable après remise, au taux PROPRE de chaque produit.
/// Exemple : 100 DH TTC, remise 10 DH, TVA 20 % → 90 DH à payer, TVA 15 DH.
void main() {
  group('Règle financière validée — calculateSaleTotal', () {
    test('panier vide : total 0, pas de NaN', () {
      final t = calculateSaleTotal(const []);
      expect(t.subtotal, 0);
      expect(t.discount, 0);
      expect(t.tva, 0);
      expect(t.total, 0);
      expect(t.total.isNaN, isFalse);
    });

    test('EXEMPLE CONTRAT : 100 TTC, remise 10 DH, TVA 20 % → 90, TVA 15', () {
      final t = calculateSaleTotal(
        const [SaleLine(unitPrice: 100, quantity: 1, tvaRate: 0.20)],
        discountValue: 10,
      );
      expect(t.subtotal, 100);
      expect(t.discount, 10);
      expect(t.total, 90);
      // Base taxable 75 → TVA incluse 15 (pas 18, pas 20).
      expect(t.tva, 15);
      expect(t.total - t.tva, 75);
    });

    test('MÊME produit à TVA 10 % → 90 TTC, TVA 8,18 (pas de taux unique)', () {
      final t = calculateSaleTotal(
        const [SaleLine(unitPrice: 100, quantity: 1, tvaRate: 0.10)],
        discountValue: 10,
      );
      expect(t.total, 90);
      expect(t.tva, 8.18);
    });

    test('remise en pourcentage : 100 TTC, 10 %, TVA 20 % → 90, TVA 15', () {
      final t = calculateSaleTotal(
        const [SaleLine(unitPrice: 100, quantity: 1, tvaRate: 0.20)],
        discountValue: 10,
        discountIsPercent: true,
      );
      expect(t.discount, 10);
      expect(t.total, 90);
      expect(t.tva, 15);
    });

    test('deux taux TVA différents : chaque ligne garde son régime', () {
      // 100 TTC à 20 % et 100 TTC à 10 %, remise globale 20 DH.
      final t = calculateSaleTotal(
        const [
          SaleLine(unitPrice: 100, quantity: 1, tvaRate: 0.20),
          SaleLine(unitPrice: 100, quantity: 1, tvaRate: 0.10),
        ],
        discountValue: 20,
      );
      expect(t.subtotal, 200);
      expect(t.total, 180);
      // Pro-rata 90/90 : TVA 15 (20 %) + 8.18 (10 %) = 23.18.
      expect(t.tva, closeTo(23.18, 0.01));
      expect(t.total - t.tva, closeTo(156.82, 0.01));
    });

    test('remise par ligne : 100 TTC -10 % puis remise globale 10', () {
      final t = calculateSaleTotal(
        const [
          SaleLine(
            unitPrice: 100,
            quantity: 1,
            tvaRate: 0.20,
            discountPercent: 10,
          ),
        ],
        discountValue: 10,
      );
      expect(t.discount, 20);
      expect(t.total, 80);
      expect(t.tva, 13.33);
    });

    test('arrondi au centime : TVA 10 % sur 90,05', () {
      final t = calculateSaleTotal(
        const [SaleLine(unitPrice: 100.05, quantity: 1, tvaRate: 0.10)],
        discountValue: 10,
      );
      expect(t.total, 90.05);
      expect(t.tva, closeTo(8.19, 0.01));
    });

    test('remise fixe supérieure au sous-total : plafonnée, total 0', () {
      final t = calculateSaleTotal(
        const [SaleLine(unitPrice: 10, quantity: 2, tvaRate: 0.20)],
        discountValue: 999,
      );
      expect(t.discount, 20);
      expect(t.total, 0);
      expect(t.tva, 0);
    });

    test('remise 100 % : TVA et total nuls', () {
      final t = calculateSaleTotal(
        const [SaleLine(unitPrice: 50, quantity: 1, tvaRate: 0.10)],
        discountValue: 100,
        discountIsPercent: true,
      );
      expect(t.total, 0);
      expect(t.tva, 0);
    });

    test('TVA 0 : total = somme des prix TTC moins remise', () {
      final t = calculateSaleTotal(const [
        SaleLine(unitPrice: 35, quantity: 2, tvaRate: 0),
        SaleLine(unitPrice: 4.2, quantity: 1, tvaRate: 0),
      ]);
      expect(t.subtotal, closeTo(74.2, 1e-9));
      expect(t.tva, 0);
      expect(t.total, closeTo(74.2, 1e-9));
    });

    test('ligne prix nul ou quantité nulle : pas de NaN', () {
      final t = calculateSaleTotal(const [
        SaleLine(unitPrice: 0, quantity: 3, tvaRate: 0.20),
        SaleLine(unitPrice: 10, quantity: 0, tvaRate: 0.20),
      ]);
      expect(t.total.isNaN, isFalse);
      expect(t.total, 0);
      expect(t.tva, 0);
    });

    test('compatibilité : calculateSaleTotalExcl délègue à la même règle', () {
      // ignore: deprecated_member_use
      final old = calculateSaleTotalExcl(
        const [SaleLine(unitPrice: 100, quantity: 1, tvaRate: 0.20)],
        discountValue: 10,
      );
      final current = calculateSaleTotal(
        const [SaleLine(unitPrice: 100, quantity: 1, tvaRate: 0.20)],
        discountValue: 10,
      );
      expect(old.total, current.total);
      expect(old.tva, current.tva);
      expect(old.total, 90);
    });
  });

  group('paiement espèces', () {
    test('monnaie rendue arrondie au centime', () {
      expect(calculateChange(received: 0.3, total: 0.1), closeTo(0.2, 1e-12));
      expect(((calculateChange(received: 0.3, total: 0.1) * 100).round()), 20);
    });

    test('reçu inférieur : monnaie 0 et reste dû', () {
      expect(calculateChange(received: 90, total: 100), 0);
      expect(remainingDue(received: 90, total: 100), 10);
      expect(isPaymentSufficient(received: 90, total: 100), isFalse);
    });

    test('tolérance : résidu flottant accepté, centime réel refusé', () {
      expect(isPaymentSufficient(received: 99.999999, total: 100), isTrue);
      expect(isPaymentSufficient(received: 100, total: 100), isTrue);
      expect(isPaymentSufficient(received: 99.99, total: 100), isFalse);
      expect(isPaymentSufficient(received: 99.97, total: 100), isFalse);
    });

    test('monnaie sur le total conforme : réglé 100 pour un dû de 90', () {
      expect(calculateChange(received: 100, total: 90), 10);
      expect(remainingDue(received: 100, total: 90), 0);
    });
  });

  group('calculateDiscount — remise sur le TTC', () {
    test('remise 0 → 0', () {
      expect(calculateDiscount(100, 0), 0);
    });

    test('remise fixe supérieure au sous-total → plafonnée au sous-total', () {
      expect(calculateDiscount(100, 999), 100);
    });

    test('remise 10 % sur 200 TTC → 20', () {
      expect(calculateDiscount(200, 10, isPercent: true), 20);
    });

    test('remise 50 % sur 100 TTC → 50', () {
      expect(calculateDiscount(100, 50, isPercent: true), 50);
    });

    test('valeur négative → 0', () {
      expect(calculateDiscount(100, -50), 0);
    });
  });

  group('calculateProfit / calculateProfitFromLines', () {
    test('bénéfice = CA − coût', () {
      expect(calculateProfit(revenue: 1000, cost: 650.5), 349.5);
    });

    test('bénéfice nul quand coût = CA', () {
      expect(calculateProfit(revenue: 500, cost: 500), 0);
    });

    test('bénéfice négatif (perte)', () {
      expect(calculateProfit(revenue: 100, cost: 150), -50);
    });

    test('profit from lines — plusieurs produits', () {
      final t = calculateProfitFromLines([
        (priceSale: 100, costPrice: 60, quantity: 2),
        (priceSale: 50, costPrice: 30, quantity: 3),
      ]);
      // (100-60)*2 + (50-30)*3 = 80 + 60 = 140
      expect(t, 140);
    });

    test('profit from lines — quantité nulle', () {
      final t = calculateProfitFromLines([
        (priceSale: 100, costPrice: 60, quantity: 0),
      ]);
      expect(t, 0);
    });
  });
}
