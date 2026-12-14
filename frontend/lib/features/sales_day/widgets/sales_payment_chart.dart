/// ============================================================
/// VENTES DU JOUR — Répartition des paiements (données réelles)
/// ============================================================
/// Secteurs alimentés par le détail payments JSONB, sinon payment_method
/// (montant encaissé réel par vente) — mention explicite sous le titre.
/// ============================================================

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import '../../../core/theme/colors.dart';
import '../../../core/utils/format.dart';
import '../models/sales_day_model.dart';
import 'sales_design_system.dart';

class SalesPaymentChart extends StatelessWidget {
  final List<SalesPaymentSlice> slices;
  final String title;

  /// Quand les données de la période sont indisponibles, aucun graphique ni
  /// « 0 paiement » n'est affiché : l'état est explicitement inconnu.
  final bool unavailable;

  const SalesPaymentChart({
    super.key,
    required this.slices,
    this.title = 'Répartition des paiements',
    this.unavailable = false,
  });

  static const List<Color> _palette = [
    AppColors.sageGreen,
    AppColors.champagne,
    AppColors.cardBlue,
    AppColors.cardPurple,
    AppColors.cardAmber,
    AppColors.sageGreen,
  ];

  @override
  Widget build(BuildContext context) {
    final total = slices.fold(0.0, (s, p) => s + p.amount);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            color: SalesDesign.onDark,
            fontWeight: FontWeight.w700,
            fontSize: 14,
          ),
        ),
        const SizedBox(height: 2),
        const Text(
          'Détail réel des paiements de la période (décaissé, hors monnaie rendue)',
          style: TextStyle(color: SalesDesign.onDarkMuted, fontSize: 10.5),
        ),
        const SizedBox(height: 14),
        if (unavailable)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Center(
              child: Text(
                'Répartition des paiements indisponible (données non chargées)',
                textAlign: TextAlign.center,
                style: TextStyle(color: SalesDesign.onDarkMuted, fontSize: 12),
              ),
            ),
          )
        else if (slices.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Center(
              child: Text(
                'Aucun paiement enregistré sur la période',
                style: TextStyle(color: SalesDesign.onDarkMuted, fontSize: 12),
              ),
            ),
          )
        else
          Column(
            children: [
              SizedBox(
                height: 150,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    PieChart(
                      PieChartData(
                        centerSpaceRadius: 42,
                        sectionsSpace: 1.5,
                        pieTouchData: PieTouchData(enabled: false),
                        sections: [
                          for (final (i, p) in slices.indexed)
                            PieChartSectionData(
                              value: p.amount <= 0 ? 0.0001 : p.amount,
                              color: _palette[i % _palette.length],
                              radius: 52,
                              showTitle: false,
                            ),
                        ],
                      ),
                    ),
                    // Total réel = somme des moyens de paiement affichés.
                    IgnorePointer(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '100%',
                            style: const TextStyle(
                              color: SalesDesign.onDark,
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          Text(
                            Fmt.money(total),
                            style: const TextStyle(
                              color: SalesDesign.onDarkMuted,
                              fontSize: 8,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              for (final (i, p) in slices.indexed)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: _palette[i % _palette.length],
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          p.label,
                          style: const TextStyle(
                            color: SalesDesign.onDark,
                            fontSize: 11.5,
                          ),
                        ),
                      ),
                      Text(
                        '${Fmt.number(p.amount, decimals: 2)} MAD · '
                        '${total > 0 ? ((p.amount / total) * 100).toStringAsFixed(1) : '0'} %',
                        style: const TextStyle(
                          color: SalesDesign.onDarkMuted,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
      ],
    );
  }
}
