import '../../core/models/medication.dart';
import '../../core/utils/calculations.dart';

/// Ligne de panier — RÈGLE TTC validée le 19/11/2026.
///
/// Source unique : [calculations.dart] (aucune formule dupliquée ici).
/// Le prix unitaire est un PRIX TTC (PPV marocain) ; la TVA est EXTRAITE
/// du net après remise de ligne — jamais ajoutée — au taux propre du
/// produit (converti de % vers fraction pour le helper central).
class CartLine {
  final Medication medication;
  double quantity;
  double unitPrice;
  double discountPercent;

  CartLine({
    required this.medication,
    this.quantity = 1,
    double? unitPrice,
    this.discountPercent = 0,
  }) : unitPrice = unitPrice ?? medication.priceSale;

  /// Montant brut TTC avant remise de ligne.
  double get gross => unitPrice * quantity;

  /// Remise de ligne en MAD, bornée au brut (jamais négative).
  double get discountAmount =>
      calculateDiscount(gross, discountPercent, isPercent: true);

  /// Taux de TVA du produit, en POURCENT (ex. 20 pour 20 %).
  double get tvaRate => medication.tvaRate;

  /// Prix TTC après remise de ligne.
  double get net => gross - discountAmount;

  /// TVA INCLUSE dans [net] : net − net / (1 + taux). Le helper central
  /// attend une FRACTION : le taux stocké en pourcentage est converti.
  double get tvaAmount => includedVatOf(net, tvaRate / 100);

  /// Total de la ligne = TTC net (AUCUNE TVA ajoutée).
  double get total => net;

  /// Projection vers le moteur central ([SaleLine]) — taux en fraction.
  SaleLine toSaleLine() => SaleLine(
        unitPrice: unitPrice,
        quantity: quantity,
        tvaRate: tvaRate / 100,
        discountPercent: discountPercent,
      );

  Map<String, dynamic> toPayload() => {
        'medication_id': medication.id,
        'quantity': quantity,
        'unit_price': unitPrice,
        'discount': discountPercent,
      };
}

/// Panier complet avec remise globale — RÈGLE TTC (source unique :
/// [calculateSaleTotal]). Aucun second moteur financier : les grandeurs
/// discount / tva / total proviennent intégralement du helper central.
class Cart {
  final List<CartLine> lines;
  double globalDiscountPercent;
  double globalDiscountFixed;

  Cart({List<CartLine>? lines, this.globalDiscountPercent = 0, this.globalDiscountFixed = 0})
      : lines = List<CartLine>.from(lines ?? const []);

  /// Σ des TTC nets après remises de ligne, avant remise globale.
  /// Sémantique alignée sur le `subtotal` enregistré par l'Edge.
  double get subtotal => lines.fold(0, (s, l) => s + l.net);

  /// Remise globale : en % si [globalDiscountPercent] > 0, sinon montant
  /// fixe [globalDiscountFixed] — PLAFONNÉE au sous-total (jamais de
  /// total négatif), même règle et même priorité que l'Edge.
  double get globalDiscount => calculateDiscount(
        subtotal,
        globalDiscountPercent > 0 ? globalDiscountPercent : globalDiscountFixed,
        isPercent: globalDiscountPercent > 0,
      );

  /// Totaux TTC : TVA incluse recalculée APRÈS remise globale, au prorata
  /// des lignes, au taux propre de chaque produit.
  SaleTotals get totals {
    final t = calculateSaleTotal(
      lines.map((l) => l.toSaleLine()).toList(),
      discountValue: globalDiscountPercent > 0
          ? globalDiscountPercent
          : globalDiscountFixed,
      discountIsPercent: globalDiscountPercent > 0,
    );
    // `discount` inclut les remises de ligne + la remise globale (exigence
    // P0) ; `subtotal` conserve la sémantique « Σ TTC nets après remises
    // de ligne » (alignée sur l'Edge) ; discount/tva/total viennent du
    // moteur central.
    return SaleTotals(
      subtotal: subtotal,
      discount: t.discount,
      tva: t.tva,
      total: t.total,
    );
  }

  /// TVA incluse totale (prorata après remise globale) — source : [totals].
  double get tvaTotal => totals.tva;

  /// Total TTC réellement encaissable — source : [totals].
  double get total => totals.total;

  int get itemCount => lines.fold(0, (s, l) => s + l.quantity.round());

  bool get isEmpty => lines.isEmpty;

  void add(Medication medication, {double? quantity, double? unitPrice}) {
    final existing =
        lines.where((l) => l.medication.id == medication.id).firstOrNull;
    if (existing != null) {
      existing.quantity += quantity ?? 1;
    } else {
      lines.add(CartLine(
          medication: medication,
          quantity: quantity ?? 1,
          unitPrice: unitPrice));
    }
  }

  void removeLine(String medicationId) {
    lines.removeWhere((l) => l.medication.id == medicationId);
  }

  void clear() {
    lines.clear();
    globalDiscountPercent = 0;
    globalDiscountFixed = 0;
  }
}
