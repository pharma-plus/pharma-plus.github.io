/// ============================================================
/// CALCULS CENTRALISÉS PHARMA+
/// ============================================================
library;

/// Toute l'application utilise CE fichier pour les totaux,
/// remises, bénéfices, seuils de stock et agrégats métier.
/// Interdiction de recopier ces formules dans les widgets.
/// ============================================================
import 'dart:math' as math;

/// Ligne de panier minimale attendue par les helpers de vente.
class SaleLine {
  final double unitPrice;
  final double quantity;
  final double tvaRate; // fraction : ex. 0.20 pour 20 %
  /// Remise propre à la ligne, en pourcentage du montant brut de la ligne.
  final double discountPercent;
  const SaleLine({
    required this.unitPrice,
    required this.quantity,
    this.tvaRate = 0,
    this.discountPercent = 0,
  });

  /// Montant brut TTC de la ligne avant remise.
  double get lineTotal => unitPrice * quantity;

  /// Remise de ligne en MAD (plafonnée au brut).
  double get lineDiscount =>
      calculateDiscount(lineTotal, discountPercent, isPercent: true);

  /// Montant TTC de la ligne après remise de ligne, avant remise globale.
  double get lineNet => lineTotal - lineDiscount;

  /// TVA incluse dans la ligne nette, au taux PROPRE DU PRODUIT.
  double get lineTva => includedVatOf(lineNet, tvaRate);
}

/// Arrondi commercial à 2 décimales (centime MAD).
double round2(double v) => (v * 100).roundToDouble() / 100;

/// Extrait la TVA incluse d'un montant TTC au taux [rate] (fraction).
/// TVA = TTC − TTC / (1 + taux). Jamais un taux unique global.
double includedVatOf(double ttc, double rate) {
  if (ttc <= 0 || rate <= 0) return 0;
  return round2(ttc - ttc / (1 + rate));
}

/// Montant réellement déduit par une remise.
/// [discountValue] : valeur saisie ; [isPercent] : % ou montant fixe.
/// Le résultat est plafonné au sous-total (jamais négatif).
double calculateDiscount(
  double subtotal,
  double discountValue, {
  bool isPercent = false,
}) {
  if (discountValue <= 0) return 0;
  final raw = isPercent ? subtotal * (discountValue / 100) : discountValue;
  return math.max(0, math.min(subtotal, raw));
}

/// Résultat complet d'une vente (sous-total, remise, TVA, total).
class SaleTotals {
  final double subtotal;
  final double discount;
  final double tva;
  final double total;
  const SaleTotals({
    required this.subtotal,
    required this.discount,
    required this.tva,
    required this.total,
  });
}

/// ============================================================
/// RÈGLE FINANCIÈRE VALIDÉE (19/11/2026) — SOURCE UNIQUE
/// ============================================================
/// Les prix publics marocains (PPV) sont TTC. Une remise s'applique sur
/// le prix TTC, puis la TVA est RECALCULÉE sur la base taxable après remise,
/// au TAUX PROPRE DE CHAQUE PRODUIT (jamais un taux unique).
///
/// Exemple : produit 100 DH TTC, remise 10 DH, TVA 20 %
///   → net à payer 90 DH TTC, base taxable 75 DH, TVA incluse 15 DH.
/// Exemple : même produit à TVA 10 %
///   → net 90 DH TTC, TVA incluse 8,18 DH (pas 15 DH).
///
/// [subtotal] = Σ brut TTC avant remises (informationnel).
/// [discount] = remises ligne + remise globale.
/// [total]    = montant TTC réellement à payer = encaissement.
/// [tva]      = TVA incluse recalculée après remise (pro-rata par ligne).
/// ============================================================
SaleTotals calculateSaleTotal(
  List<SaleLine> lines, {
  double discountValue = 0,
  bool discountIsPercent = false,
}) {
  final subtotal =
      round2(lines.fold<double>(0, (s, l) => s + l.unitPrice * l.quantity));
  final netBeforeGlobal =
      round2(lines.fold<double>(0, (s, l) => s + l.lineNet));
  final global = calculateDiscount(netBeforeGlobal, discountValue,
      isPercent: discountIsPercent);
  final lineDiscounts = lines.fold<double>(0, (s, l) => s + l.lineDiscount);
  final net = round2(netBeforeGlobal - global);

  // La TVA est extraite du net TTC, répartie au prorata de chaque ligne
  // après remise de ligne, avec le taux de cette ligne.
  var tva = 0.0;
  if (net > 0 && netBeforeGlobal > 0) {
    for (final l in lines) {
      if (l.lineNet <= 0 || l.tvaRate <= 0) continue;
      final share = l.lineNet / netBeforeGlobal * net;
      tva += includedVatOf(share, l.tvaRate);
    }
    tva = round2(tva);
  }
  return SaleTotals(
    subtotal: subtotal,
    discount: round2(lineDiscounts + global),
    tva: tva,
    total: net,
  );
}

/// Ancienne convention « prix HT + TVA ajoutée ». Conservée uniquement pour
/// compatibilité source ; elle DÉLÈGUE désormais à la règle TTC validée afin
/// qu'aucun appelant oublié ne produise un montant divergent.
@Deprecated('Utiliser calculateSaleTotal (prix TTC, TVA incluse après remise).')
SaleTotals calculateSaleTotalExcl(
  List<SaleLine> lines, {
  double discountValue = 0,
  bool discountIsPercent = false,
}) =>
    calculateSaleTotal(lines,
        discountValue: discountValue, discountIsPercent: discountIsPercent);

/// Bénéfice = ventes − coûts d'achat (par ligne : (prix vente − coût) × qté).
double calculateProfit({
  required double revenue,
  required double cost,
}) =>
    revenue - cost;

double calculateProfitFromLines(
  List<({double priceSale, double costPrice, double quantity})> lines,
) =>
    lines.fold<double>(
        0, (s, l) => s + (l.priceSale - l.costPrice) * l.quantity);

/// Produits en stock faible : stock ≤ seuil configuré (reorder/min).
int calculateLowStock(
  Iterable<({double stock, double reorderLevel, double minStock})> items,
) =>
    items
        .where((i) =>
            i.stock <= math.max(i.reorderLevel, i.minStock.clamp(0, 1e9)))
        .length;

/// Produits expirés / expirant avant [deadline].
int calculateExpiredProducts(
  Iterable<DateTime?> expiryDates,
  DateTime deadline,
) =>
    expiryDates.where((d) => d != null && d.isBefore(deadline)).length;

/// Somme des ventes du jour (lignes `total` de ventes du jour).
double calculateDailySales(Iterable<double> saleTotalsOfToday) =>
    saleTotalsOfToday.fold(0, (s, v) => s + v);

/// Somme des ventes du mois.
double calculateMonthlySales(Iterable<double> saleTotalsOfMonth) =>
    saleTotalsOfMonth.fold(0, (s, v) => s + v);

/// Agrégats par fournisseur (commandes + total achats).
List<MapEntry<String, ({int orders, double total})>> calculateSupplierTotals(
  Iterable<({String supplierId, double orderTotal})> orders,
) {
  final map = <String, ({int orders, double total})>{};
  for (final o in orders) {
    final cur = map[o.supplierId] ?? (orders: 0, total: 0.0);
    map[o.supplierId] = (
      orders: cur.orders + 1,
      total: cur.total + o.orderTotal,
    );
  }
  return map.entries.toList();
}

/// Agrégats par client (achats + total dépensé).
List<MapEntry<String, ({int purchases, double total})>> calculateCustomerTotals(
  Iterable<({String customerId, double saleTotal})> sales,
) {
  final map = <String, ({int purchases, double total})>{};
  for (final s in sales) {
    final cur = map[s.customerId] ?? (purchases: 0, total: 0.0);
    map[s.customerId] = (
      purchases: cur.purchases + 1,
      total: cur.total + s.saleTotal,
    );
  }
  return map.entries.toList();
}

/// Variation en % entre deux périodes ; null si incomparable.
double? periodVariation(double current, double previous) {
  if (previous == 0) return null;
  return ((current - previous) / previous) * 100;
}

/// ============================================================
/// PAIEMENT ESPÈCES (POS) — monnaie et couverture du total.
/// Source unique : ni le POS ni la feuille de paiement ne
/// recalculent ces valeurs localement.
/// ============================================================

/// Monnaie à rendre = montant reçu − total (0 si reçu ≤ total).
/// Ex. reçu 1200 · total 140 → 1060 MAD.
/// Arrondie au centime pour éviter les résidus flottants.
double calculateChange({required double received, required double total}) {
  if (received <= total) return 0;
  return ((received - total) * 100).roundToDouble() / 100;
}

/// Montant encore dû par le client (0 dès que reçu ≥ total).
double remainingDue({required double received, required double total}) {
  if (received >= total) return 0;
  return ((total - received) * 100).roundToDouble() / 100;
}

/// Le montant reçu couvre-t-il le total ? (tolérance 1 centime)
bool isPaymentSufficient({required double received, required double total}) =>
    received + 0.009 >= total;
