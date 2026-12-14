/// ============================================================
/// VENTES DU JOUR — Section des 8 KPI (grille responsive premium)
/// ============================================================
/// Grille 2 colonnes (smartphone) / 4 colonnes (tablette / PC).
/// Chiffre d'affaires et ventes affichent l'évolution réelle vs période
/// précédente quand elle est disponible — jamais de % inventé.
/// ============================================================

import 'package:flutter/material.dart';

import '../../../core/theme/colors.dart';
import '../../../core/utils/format.dart';
import '../models/sales_day_model.dart';
import 'sales_kpi_card.dart';

class SalesKpiSection extends StatelessWidget {
  final SalesDayKpis kpis;
  final double? grossDeltaPct;
  final double? countDeltaPct;

  /// Indicateurs enrichis de la vue générale. Optionnels : les autres
  /// rubriques continuent d'utiliser la grille historique à 8 cartes.
  final int? productsSold;
  final String? grossProfitLabel;
  final String? marginLabel;
  final bool dataUnavailable;
  final bool productsUnavailable;
  final ValueChanged<String>? onNavigate;

  const SalesKpiSection({
    super.key,
    required this.kpis,
    required this.grossDeltaPct,
    required this.countDeltaPct,
    this.productsSold,
    this.grossProfitLabel,
    this.marginLabel,
    this.dataUnavailable = false,
    this.productsUnavailable = false,
    this.onNavigate,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final cross = c.maxWidth >= 900 ? 4 : 2;
      final cards = <Widget>[
        SalesKpiCard(
          title: 'CA BRUT (TTC)',
          value: _v(_money(kpis.grossRevenue)),
          unit: 'MAD',
          icon: Icons.storefront_outlined,
          accent: AppColors.sageGreenInk,
          deltaPct: grossDeltaPct,
        ),
        SalesKpiCard(
          title: 'CA NET (HT)',
          value: _v(_money(kpis.netRevenue)),
          unit: 'MAD',
          icon: Icons.paid_outlined,
          accent: AppColors.champagneInkLight,
        ),
        SalesKpiCard(
          title: 'VENTES VALIDÉES',
          value: _v('${kpis.salesCount}'),
          unit: 'ventes',
          icon: Icons.receipt_long_outlined,
          accent: AppColors.sageGreenInk,
          deltaPct: countDeltaPct,
        ),
        SalesKpiCard(
          title: 'PANIER MOYEN',
          value: _v(_money(kpis.averageBasket)),
          unit: 'MAD',
          icon: Icons.shopping_bag_outlined,
          accent: AppColors.champagneInk,
        ),
        SalesKpiCard(
          title: 'TOTAL REMISES',
          value: kpis.salesCount > 0 && kpis.discountsTotal == 0
              ? 'N/D'
              : _v(_money(kpis.discountsTotal)),
          unit: 'MAD',
          icon: Icons.local_offer_outlined,
          accent: AppColors.cardAmber,
        ),
        SalesKpiCard(
          title: 'VENTES ANNULÉES',
          value: _v('${kpis.cancelledCount + kpis.returnedCount}'),
          unit: 'retours',
          icon: Icons.cancel_outlined,
          accent: AppColors.pharmaDanger,
        ),
        SalesKpiCard(
          title: 'MONTANT ENCAISSÉ',
          value: _v(_money(kpis.paidAmount)),
          unit: 'MAD',
          icon: Icons.account_balance_wallet_outlined,
          accent: AppColors.sageGreenInkRich,
        ),
        SalesKpiCard(
          title: 'RESTANT À ENCAISSER',
          value: _v(_money(kpis.outstandingAmount)),
          unit: 'MAD',
          icon: Icons.hourglass_bottom_outlined,
          accent: AppColors.cardPurple,
        ),
      ];

      if (productsSold != null) {
        cards.add(
          InkWell(
            onTap:
                onNavigate == null ? null : () => onNavigate!('products'),
            child: SalesKpiCard(
              title: 'PRODUITS VENDUS',
              value: productsUnavailable || dataUnavailable
                  ? 'N/D'
                  : '$productsSold',
              unit: 'unités',
              icon: Icons.inventory_2_outlined,
              accent: AppColors.cardBlue,
            ),
          ),
        );
      }
      if (grossProfitLabel != null) {
        cards.add(SalesKpiCard(
          title: 'BÉNÉFICE BRUT',
          value: grossProfitLabel!,
          unit: 'MAD',
          icon: Icons.trending_up_rounded,
          accent: AppColors.sageGreenInkRich,
        ));
      }
      if (marginLabel != null) {
        cards.add(SalesKpiCard(
          title: 'TAUX DE MARGE',
          value: marginLabel!,
          icon: Icons.percent_rounded,
          accent: AppColors.champagneInk,
        ));
      }

      const gap = 12.0;
      return GridView.builder(
        padding: EdgeInsets.zero,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: cross,
          mainAxisSpacing: gap,
          crossAxisSpacing: gap,
          childAspectRatio: _ratio(cross),
        ),
        itemCount: cards.length,
        itemBuilder: (_, i) => cards[i],
      );
    });
  }

  static double _ratio(int cross) => cross == 4 ? 2.55 : 1.5;

  static String _money(double v) => Fmt.number(v, decimals: 2);

  String _v(String value) => dataUnavailable ? 'N/D' : value;
}
