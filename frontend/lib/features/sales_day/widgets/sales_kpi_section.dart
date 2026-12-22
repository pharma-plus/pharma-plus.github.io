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
  final int? productsSold;
  final String? grossProfitLabel;
  final String? marginLabel;
  final bool? dataUnavailable;
  final bool? productsUnavailable;
  final void Function(String)? onNavigate;

  const SalesKpiSection({
    super.key,
    required this.kpis,
    required this.grossDeltaPct,
    required this.countDeltaPct,
    this.productsSold,
    this.grossProfitLabel,
    this.marginLabel,
    this.dataUnavailable,
    this.productsUnavailable,
    this.onNavigate,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final cross = c.maxWidth >= 900 ? 4 : 2;
      final cards = <SalesKpiCard>[
        SalesKpiCard(
          title: 'CA BRUT (TTC)',
          value: _money(kpis.grossRevenue),
          unit: 'MAD',
          icon: Icons.storefront_outlined,
          accent: AppColors.sageGreenInk,
          deltaPct: grossDeltaPct,
        ),
        SalesKpiCard(
          title: 'CA NET (HT)',
          value: _money(kpis.netRevenue),
          unit: 'MAD',
          icon: Icons.paid_outlined,
          accent: AppColors.champagneInkLight,
        ),
        SalesKpiCard(
          title: 'VENTES VALIDÉES',
          value: '${kpis.salesCount}',
          unit: 'ventes',
          icon: Icons.receipt_long_outlined,
          accent: AppColors.sageGreenInk,
          deltaPct: countDeltaPct,
        ),
        SalesKpiCard(
          title: 'PANIER MOYEN',
          value: _money(kpis.averageBasket),
          unit: 'MAD',
          icon: Icons.shopping_bag_outlined,
          accent: AppColors.champagneInk,
        ),
        SalesKpiCard(
          title: 'TOTAL REMISES',
          value: _money(kpis.discountsTotal),
          unit: 'MAD',
          icon: Icons.local_offer_outlined,
          accent: AppColors.cardAmber,
        ),
        SalesKpiCard(
          title: 'VENTES ANNULÉES',
          value: '${kpis.cancelledCount + kpis.returnedCount}',
          unit: 'retours',
          icon: Icons.cancel_outlined,
          accent: AppColors.pharmaDanger,
        ),
        SalesKpiCard(
          title: 'MONTANT ENCAISSÉ',
          value: _money(kpis.paidAmount),
          unit: 'MAD',
          icon: Icons.account_balance_wallet_outlined,
          accent: AppColors.sageGreenInkRich,
        ),
        SalesKpiCard(
          title: 'RESTANT À ENCAISSER',
          value: _money(kpis.outstandingAmount),
          unit: 'MAD',
          icon: Icons.hourglass_bottom_outlined,
          accent: AppColors.cardPurple,
        ),
      ];

      const gap = 12.0;
      final extra = <Widget>[];
      if (productsSold != null) {
        extra.add(SalesKpiCard(
          title: 'PRODUITS VENDUS',
          value: '$productsSold',
          unit: 'articles',
          icon: Icons.inventory_outlined,
          accent: AppColors.cardBlue,
        ));
      }
      if (grossProfitLabel != null) {
        extra.add(SalesKpiCard(
          title: 'MARGE BRUTE',
          value: grossProfitLabel!,
          unit: '',
          icon: Icons.trending_up,
          accent: AppColors.sageGreenInk,
        ));
      }
      if (marginLabel != null) {
        extra.add(SalesKpiCard(
          title: 'MARGE %',
          value: marginLabel!,
          unit: '',
          icon: Icons.percent,
          accent: AppColors.cardPurple,
        ));
      }
      if (dataUnavailable == true || productsUnavailable == true) {
        extra.add(SalesKpiCard(
          title: 'DONNÉES',
          value: (dataUnavailable == true) ? 'Indisponibles' : 'Partielles',
          unit: '',
          icon: Icons.error_outline,
          accent: AppColors.pharmaDanger,
        ));
      }

      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GridView.builder(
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
          ),
          if (extra.isNotEmpty) ...[
            const SizedBox(height: gap),
            Wrap(
              spacing: gap,
              runSpacing: gap,
              children: extra,
            ),
          ],
        ],
      );
    });
  }

  static double _ratio(int cross) => cross == 4 ? 2.55 : 1.5;

  static String _money(double v) => Fmt.number(v, decimals: 2);
}
