import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:pharma_maroc_gold/app.dart';
import 'package:pharma_maroc_gold/core/services/auth_store.dart';
import 'package:pharma_maroc_gold/core/utils/calculations.dart';
import 'package:pharma_maroc_gold/core/widgets/pharma_logo.dart';
import 'package:pharma_maroc_gold/main.dart';

void main() {
  testWidgets('PHARMA+ app loads', (WidgetTester tester) async {
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: AuthStore.instance,
        child: const PharmaGoldApp(),
      ),
    );

    expect(find.byType(MaterialApp), findsOneWidget);
    // Partie L — UN SEUL Splash visuel (celui du HTML #pmg-loading) :
    // l'état Flutter pendant l'initialisation est un état technique
    // DISCRET — SANS indicateur de chargement Flutter (pas de deuxième
    // splash visuel : pas de logo réaffiché, pas de barre 0→100 %, pas
    // de texte de bienvenue, pas de CircularProgressIndicator). Le fond
    // est identique au splash HTML pour une transition sans saut visuel.
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(PharmaFullLogo), findsNothing);
    expect(find.text('Bienvenue dans votre pharmacie'), findsNothing);

    // Le Splash s'affiche immédiatement au démarrage (RootGate) : il est
    // la première chose visible tant que l'authentification n'est pas
    // initialisée — conforme au cycle de démarrage demandé.
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(RootGate), findsOneWidget);
  });

  testWidgets('calculations.dart : discount et totaux centralisés',
      (WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());

    // Règle validée : 10 % sur 200 TTC → remise 20, total 180 TTC,
    // TVA incluse recalculée sur la base taxable 150 → 30 DH.
    final pct = calculateSaleTotal(
      [const SaleLine(unitPrice: 200, quantity: 1, tvaRate: 0.20)],
      discountValue: 10,
      discountIsPercent: true,
    );
    expect(pct.subtotal, equals(200.0));
    expect(pct.tva, equals(30.0));
    expect(pct.discount, equals(20.0));
    expect(pct.total, equals(180.0));

    // Remise plafonnée au sous-total (jamais négatif / jamais supérieur).
    final capped = calculateSaleTotal(
      [const SaleLine(unitPrice: 50, quantity: 2, tvaRate: 0)],
      discountValue: 999,
      discountIsPercent: false,
    );
    expect(capped.total, equals(0.0));

    // Bénéfice = ventes − coûts d'achat.
    final profit = calculateProfit(revenue: 1000, cost: 650.5);
    expect(profit, equals(349.5));
  });

  testWidgets('calculations.dart : low stock et agrégats',
      (WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());

    final low = calculateLowStock([
      (stock: 4, reorderLevel: 5, minStock: 2),
      (stock: 8, reorderLevel: 5, minStock: 2),
      (stock: 2, reorderLevel: 5, minStock: 2),
    ]);
    expect(low, equals(2));

    final suppliers = calculateSupplierTotals([
      (supplierId: 'a', orderTotal: 100),
      (supplierId: 'b', orderTotal: 50),
      (supplierId: 'a', orderTotal: 25),
    ]);
    expect(suppliers.length, equals(2));
    expect(suppliers[0].value.orders, equals(2));
    expect(suppliers[0].value.total, equals(125.0));
  });
}
