/// ========================================================================
/// PHARMA+ — SUPER ADMIN : TABLEAU DE BORD
/// Données réelles uniquement (aucun chiffre fictif).
/// ========================================================================
import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../../core/services/api_client.dart';
import 'sa_theme.dart';

class SuperAdminDashboardPage extends StatefulWidget {
  const SuperAdminDashboardPage({super.key});

  @override
  State<SuperAdminDashboardPage> createState() =>
      _SuperAdminDashboardPageState();
}

class _SuperAdminDashboardPageState extends State<SuperAdminDashboardPage> {
  static const _periods = [
    ('7j', '7 jours', 7, 1),
    ('30j', '30 jours', 30, 1),
    ('90j', '90 jours', 90, 3),
    ('1a', '12 mois', 365, 12),
  ];

  String _period = '30j';
  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _stats;
  Map<String, dynamic>? _alerts;
  List<Map<String, dynamic>> _activity = [];
  List<Map<String, dynamic>> _topPharmacies = [];
  List<Map<String, dynamic>> _subscriptionTrend = [];
  List<Map<String, dynamic>> _revenueTrend = [];
  List<Map<String, dynamic>> _recentPayments = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  ({String id, String label, int days, int months}) get _periodSpec {
    final p =
        _periods.firstWhere((p) => p.$1 == _period, orElse: () => _periods[1]);
    return (id: p.$1, label: p.$2, days: p.$3, months: p.$4);
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final months = _periodSpec.months;
    try {
      final results = await Future.wait([
        ApiClient.instance.get('/superadmin/dashboard-stats'),
        ApiClient.instance.get('/superadmin/dashboard-alerts'),
        ApiClient.instance
            .get('/superadmin/dashboard-activity', query: {'limit': 30}),
        ApiClient.instance.get('/superadmin/dashboard-subscription-trend',
            query: {'months': months}),
        ApiClient.instance.get('/superadmin/dashboard-revenue-trend',
            query: {'months': months}),
        ApiClient.instance
            .get('/superadmin/dashboard-top-pharmacies', query: {'limit': 8}),
        ApiClient.instance
            .get('/superadmin/dashboard-recent-payments', query: {'limit': 20}),
      ]);
      if (!mounted) return;

      final statsRes = results[0];
      if (!statsRes.success) {
        setState(() {
          _loading = false;
          _error = statsRes.error?.readableMessage ?? 'Erreur de chargement';
        });
        return;
      }
      setState(() {
        _stats = _asMap(statsRes.data);
        _alerts = _asMap(results[1].data);
        _activity = _extractList(results[2], 'recentSales');
        _subscriptionTrend = _extractList(results[3], 'trend');
        _revenueTrend = _extractList(results[4], 'trend');
        _topPharmacies = _extractList(results[5], 'top_pharmacies');
        _recentPayments = _extractList(results[6], 'recent_payments');
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  void _selectPeriod(String p) {
    if (_period == p) return;
    setState(() => _period = p);
    _load();
  }

  Map<String, dynamic>? _asMap(dynamic d) =>
      d is Map ? Map<String, dynamic>.from(d) : null;

  List<Map<String, dynamic>> _extractList(ApiResult<dynamic> r, String key) {
    if (!r.success) return [];
    dynamic d = r.data;
    if (d is Map && d[key] is List) d = d[key];
    if (d is! List) return [];
    return d.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }

  bool _inPeriod(dynamic date, int days) {
    final dt = DateTime.tryParse('$date');
    if (dt == null) return false;
    return dt.isAfter(DateTime.now().toUtc().subtract(Duration(days: days)));
  }

  @override
  Widget build(BuildContext context) {
    if (_loading)
      return const SaLoading(label: 'Chargement du tableau de bord…');
    if (_error != null) return SaErrorView(message: _error!, onRetry: _load);

    final p = _stats?['pharmacies'] as Map? ?? const {};
    final alerts = _alerts ?? const {};
    final period = _periodSpec;
    final activity = _activity
        .where((a) => _inPeriod(a['created_at'], period.days))
        .toList();
    final payments = _recentPayments
        .where((a) => _inPeriod(a['created_at'], period.days))
        .toList();

    return RefreshIndicator(
      color: SaColors.emerald,
      backgroundColor: SaColors.surface,
      onRefresh: _load,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth;
          final pad = w < 600 ? 12.0 : 20.0;
          final kpiCols = w >= 1280
              ? 5
              : w >= 980
                  ? 4
                  : w >= 620
                      ? 3
                      : 2;
          return SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.all(pad),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _header(context, period, w),
                const SizedBox(height: 18),
                GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: 10,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: kpiCols,
                    mainAxisExtent: 112,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                  ),
                  itemBuilder: (context, i) => _kpis(context, i, p, alerts),
                ),
                const SizedBox(height: 22),
                if (w >= 900)
                  SizedBox(
                    height: 244,
                    child: Row(
                      children: [
                        Expanded(
                            child: _chartCard(
                          title: 'Nouvelles licences',
                          subtitle: '${period.label} · mois par mois',
                          child: _MonthlyBars(
                            data: _subscriptionTrend,
                            valueKey: 'new_subscriptions',
                            color: SaColors.emerald,
                            emptyLabel: 'Aucune licence sur la période',
                          ),
                        )),
                        const SizedBox(width: 14),
                        Expanded(
                            child: _chartCard(
                          title: 'Évolution du chiffre d’affaires',
                          subtitle: '${period.label} · ventes clôturées',
                          child: _MonthlyBars(
                            data: _revenueTrend,
                            valueKey: 'revenue',
                            color: SaColors.gold,
                            money: true,
                            emptyLabel: 'Aucune vente sur la période',
                          ),
                        )),
                      ],
                    ),
                  )
                else ...[
                  _chartCard(
                    title: 'Nouvelles licences',
                    subtitle: '${period.label} · mois par mois',
                    height: 230,
                    child: _MonthlyBars(
                      data: _subscriptionTrend,
                      valueKey: 'new_subscriptions',
                      color: SaColors.emerald,
                      emptyLabel: 'Aucune licence sur la période',
                    ),
                  ),
                  const SizedBox(height: 14),
                  _chartCard(
                    title: 'Évolution du chiffre d’affaires',
                    subtitle: '${period.label} · ventes clôturées',
                    height: 230,
                    child: _MonthlyBars(
                      data: _revenueTrend,
                      valueKey: 'revenue',
                      color: SaColors.gold,
                      money: true,
                      emptyLabel: 'Aucune vente sur la période',
                    ),
                  ),
                ],
                const SizedBox(height: 22),
                LayoutBuilder(builder: (context, c) {
                  final top = _topPharmaciesSection(context);
                  final alertsCard = _alertsSection(context, alerts);
                  if (c.maxWidth >= 900) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(flex: 3, child: top),
                        const SizedBox(width: 14),
                        Expanded(flex: 2, child: alertsCard),
                      ],
                    );
                  }
                  return Column(children: [
                    top,
                    const SizedBox(height: 14),
                    alertsCard,
                  ]);
                }),
                const SizedBox(height: 22),
                LayoutBuilder(builder: (context, c) {
                  final act = _activitySection(context, activity);
                  final pay = _paymentsSection(context, payments);
                  if (c.maxWidth >= 900) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: act),
                        const SizedBox(width: 14),
                        Expanded(child: pay),
                      ],
                    );
                  }
                  return Column(children: [
                    act,
                    const SizedBox(height: 14),
                    pay,
                  ]);
                }),
                const SizedBox(height: 24),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _header(BuildContext context, dynamic period, double width) {
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Vue d’ensemble de la plateforme',
              style: TextStyle(
                color: SaColors.text,
                fontSize: 20,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              'Indicateurs consolidés depuis la base · période : ${period.label}',
              style: const TextStyle(color: SaColors.textMuted, fontSize: 12),
            ),
          ],
        ),
        Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: SaColors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: SaColors.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final p in _periods)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(9),
                    onTap: () => _selectPeriod(p.$1),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 7),
                      decoration: BoxDecoration(
                        color: _period == p.$1
                            ? SaColors.gold.withValues(alpha: 0.2)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(
                          color: _period == p.$1
                              ? SaColors.gold.withValues(alpha: 0.5)
                              : Colors.transparent,
                        ),
                      ),
                      child: Text(
                        p.$1,
                        style: TextStyle(
                          color: _period == p.$1
                              ? SaColors.goldSoft
                              : SaColors.textMuted,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _kpis(BuildContext context, int i, Map p, Map alerts) {
    final total = p['total'] ?? 0;
    final active = p['active'] ?? 0;
    final trial = p['trial'] ?? 0;
    final suspended = p['suspended'] ?? alerts['suspendedPharmacies'] ?? 0;
    final archived = p['archived'] ?? 0;
    final items = [
      (
        'Pharmacies',
        saNumber(total),
        Icons.local_pharmacy_outlined,
        SaColors.gold,
        'Toutes pharmacie confondues'
      ),
      (
        'Actives',
        saNumber(active),
        Icons.verified_outlined,
        SaColors.emerald,
        '${trial is num ? saNumber(trial) : trial} en essai'
      ),
      (
        'Suspendues',
        saNumber(suspended),
        Icons.block_outlined,
        SaColors.warning,
        '${archived is num ? saNumber(archived) : archived} archivées'
      ),
      (
        'Licences actives',
        saNumber(_stats?['activeLicenses'] ?? 0),
        Icons.workspace_premium_outlined,
        SaColors.emeraldSoft,
        '${alerts['expiredLicenses'] ?? 0} expirées · ${alerts['expiringSoon'] ?? 0} < 30j'
      ),
      (
        'Utilisateurs actifs',
        saNumber(_stats?['users'] ?? 0),
        Icons.people_outline,
        SaColors.info,
        'Comptes statut actif'
      ),
      (
        'Prospects',
        saNumber(_stats?['prospects'] ?? 0),
        Icons.person_search_outlined,
        SaColors.warning,
        'Pipeline commercial'
      ),
      (
        'Tickets support',
        saNumber(_stats?['tickets'] ?? 0),
        Icons.support_agent_outlined,
        SaColors.danger,
        'Tous statuts'
      ),
      (
        'Ventes clôturées',
        saNumber(_stats?['sales'] ?? 0),
        Icons.receipt_long_outlined,
        SaColors.textSoft,
        'Total historique'
      ),
      (
        'Chiffre d’affaires',
        saMoney(_stats?['revenue'] ?? 0),
        Icons.trending_up_outlined,
        SaColors.emerald,
        'Total historique'
      ),
      (
        'Stock en alerte',
        saNumber(alerts['lowStockItems'] ?? 0),
        Icons.inventory_2_outlined,
        SaColors.warning,
        'Lignes à quantité ≤ 0'
      ),
    ];
    final it = items[i];
    return SaKpiCard(
      label: it.$1,
      value: it.$2,
      icon: it.$3,
      accent: it.$4,
      caption: it.$5,
      onTap: () {
        switch (i) {
          case 0:
          case 1:
          case 2:
            SuperAdminNavScope.navigate(context, 'pharmacies');
            break;
          case 3:
            SuperAdminNavScope.navigate(context, 'subscriptions');
            break;
          case 4:
            SuperAdminNavScope.navigate(context, 'users');
            break;
          case 5:
          case 6:
            SuperAdminNavScope.navigate(context, 'crm');
            break;
          case 7:
          case 8:
          case 9:
            SuperAdminNavScope.navigate(context, 'reports');
            break;
        }
      },
    );
  }

  Widget _chartCard({
    required String title,
    required String subtitle,
    required Widget child,
    double? height,
  }) {
    final card = SaCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SaSectionHeader(title: title, subtitle: subtitle),
          const SizedBox(height: 12),
          Expanded(child: child),
        ],
      ),
    );
    if (height != null) return SizedBox(height: height, child: card);
    return card;
  }

  Widget _topPharmaciesSection(BuildContext context) {
    return SaCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SaSectionHeader(
            title: 'Pharmacies les plus actives',
            subtitle: 'Classement par chiffre d’affaires (ventes clôturées)',
            trailing: TextButton(
              onPressed: () =>
                  SuperAdminNavScope.navigate(context, 'pharmacies'),
              child: const Text(
                'Voir toutes',
                style: TextStyle(color: SaColors.gold, fontSize: 12),
              ),
            ),
          ),
          const SizedBox(height: 10),
          if (_topPharmacies.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: SaEmptyState(
                icon: Icons.local_pharmacy_outlined,
                title: 'Aucune vente enregistrée',
                message:
                    'Le classement apparaîtra dès la première vente clôturée.',
              ),
            )
          else
            ..._topPharmacies.asMap().entries.map((entry) {
              final idx = entry.key + 1;
              final p = entry.value;
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  children: [
                    Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: idx == 1
                            ? SaColors.gold.withValues(alpha: 0.2)
                            : SaColors.surfaceHi,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        '$idx',
                        style: TextStyle(
                          color:
                              idx == 1 ? SaColors.goldSoft : SaColors.textSoft,
                          fontSize: 11,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${p['pharmacy_name'] ?? p['name'] ?? 'Pharmacie'}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: SaColors.text,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            p['city'] != null && '${p['city']}'.isNotEmpty
                                ? '${p['city']}'
                                : 'Ventes consolidées',
                            style: const TextStyle(
                              color: SaColors.textMuted,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      saMoney(p['revenue'] ?? p['total_revenue'] ?? 0),
                      style: const TextStyle(
                        color: SaColors.text,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              );
            }),
        ],
      ),
    );
  }

  Widget _alertsSection(BuildContext context, Map alerts) {
    final expired = (alerts['expiredLicenses'] as num?)?.toInt() ?? 0;
    final expiring = (alerts['expiringSoon'] as num?)?.toInt() ?? 0;
    final suspended = (alerts['suspendedPharmacies'] as num?)?.toInt() ?? 0;
    final lowStock = (alerts['lowStockItems'] as num?)?.toInt() ?? 0;
    final total = expired + expiring + suspended + lowStock;
    return SaCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SaSectionHeader(
            title: 'Alertes',
            subtitle: '$total point${total > 1 ? 's' : ''} à traiter',
          ),
          const SizedBox(height: 12),
          _alertRow(
            Icons.event_busy_outlined,
            SaColors.danger,
            'Licences expirées',
            '$expired',
            expired > 0,
          ),
          _alertRow(
            Icons.schedule_outlined,
            SaColors.warning,
            'Licences expirant sous 30 jours',
            '$expiring',
            expiring > 0,
          ),
          _alertRow(
            Icons.block_outlined,
            SaColors.warning,
            'Pharmacies suspendues',
            '$suspended',
            suspended > 0,
          ),
          _alertRow(
            Icons.inventory_2_outlined,
            SaColors.info,
            'Articles en rupture (≤ 0)',
            '$lowStock',
            lowStock > 0,
          ),
          if (total == 0)
            const Padding(
              padding: EdgeInsets.only(top: 10),
              child: Text(
                'Aucune alerte active sur la plateforme.',
                style: TextStyle(color: SaColors.textMuted, fontSize: 12),
              ),
            ),
          const SizedBox(height: 10),
          SaSecondaryButton(
            label: 'Voir les pharmacies',
            icon: Icons.arrow_forward,
            dense: true,
            onPressed: () => SuperAdminNavScope.navigate(context, 'pharmacies'),
          ),
        ],
      ),
    );
  }

  Widget _alertRow(
      IconData icon, Color color, String label, String value, bool active) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          SaIconBadge(
              icon: icon, color: active ? color : SaColors.textMuted, size: 30),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: const TextStyle(color: SaColors.textSoft, fontSize: 12.5),
            ),
          ),
          Text(
            value,
            style: TextStyle(
              color: active ? color : SaColors.textMuted,
              fontSize: 14,
              fontWeight: FontWeight.w900,
            ),
          ),
        ],
      ),
    );
  }

  Widget _activitySection(
      BuildContext context, List<Map<String, dynamic>> rows) {
    return SaCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SaSectionHeader(
            title: 'Activité récente',
            subtitle: 'Ventes les plus récentes sur la période',
          ),
          const SizedBox(height: 10),
          if (rows.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Text(
                'Aucune activité sur cette période.',
                style: TextStyle(color: SaColors.textMuted, fontSize: 12),
              ),
            )
          else
            ...rows.take(8).map((a) => Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(
                    children: [
                      const SaIconBadge(
                        icon: Icons.receipt_long_outlined,
                        color: SaColors.emerald,
                        size: 32,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              a['subject']?.toString() ??
                                  'Vente #${'${a['id'] ?? ''}'.padRight(8).substring(0, 8)}',
                              style: const TextStyle(
                                color: SaColors.text,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              '${a['pharmacy_name'] ?? 'Pharmacie'} · ${saDate(a['created_at'])}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: SaColors.textMuted,
                                fontSize: 10.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Text(
                        saMoney(a['total'] ?? 0),
                        style: const TextStyle(
                          color: SaColors.emeraldSoft,
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                )),
        ],
      ),
    );
  }

  Widget _paymentsSection(
      BuildContext context, List<Map<String, dynamic>> rows) {
    return SaCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SaSectionHeader(
            title: 'Paiements récents',
            subtitle: 'Derniers encaissements remontés',
          ),
          const SizedBox(height: 10),
          if (rows.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Text(
                'Aucun paiement sur cette période.',
                style: TextStyle(color: SaColors.textMuted, fontSize: 12),
              ),
            )
          else
            ...rows.take(8).map((p) => Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(
                    children: [
                      const SaIconBadge(
                        icon: Icons.payments_outlined,
                        color: SaColors.gold,
                        size: 32,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Vente #${'${p['id'] ?? ''}'.padRight(8).substring(0, 8)}',
                              style: const TextStyle(
                                color: SaColors.text,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              '${p['pharmacy_name'] ?? 'Pharmacie'} · ${saDate(p['created_at'])}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: SaColors.textMuted,
                                fontSize: 10.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            saMoney(p['total'] ?? p['amount'] ?? 0),
                            style: const TextStyle(
                              color: SaColors.text,
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          Text(
                            '${p['method'] ?? 'cash'}',
                            style: const TextStyle(
                              color: SaColors.textMuted,
                              fontSize: 10,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                )),
        ],
      ),
    );
  }
}

class _MonthlyBars extends StatelessWidget {
  final List<Map<String, dynamic>> data;
  final String valueKey;
  final Color color;
  final bool money;
  final String emptyLabel;
  const _MonthlyBars({
    required this.data,
    required this.valueKey,
    required this.color,
    this.money = false,
    required this.emptyLabel,
  });

  @override
  Widget build(BuildContext context) {
    final values = data
        .map((e) => (e[valueKey] as num? ?? 0).toDouble())
        .toList(growable: false);
    final maxVal = values.isEmpty ? 0.0 : values.reduce(math.max);
    if (values.isEmpty || maxVal <= 0) {
      return Center(
        child: Text(
          emptyLabel,
          style: const TextStyle(color: SaColors.textMuted, fontSize: 12),
        ),
      );
    }
    return LayoutBuilder(builder: (context, constraints) {
      final h = constraints.maxHeight;
      return Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: List.generate(data.length, (i) {
          final d = data[i];
          final v = values[i];
          final ratio = maxVal <= 0 ? 0.0 : v / maxVal;
          final barH = math.max(3.0, ratio * (h - 38));
          final month = '${d['month'] ?? ''}';
          final label = month.length >= 7 ? month.substring(5, 7) : month;
          return Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (data.length <= 6)
                    Text(
                      money ? saNumber(v) : '${v.toInt()}',
                      style: const TextStyle(
                        color: SaColors.textMuted,
                        fontSize: 9,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  const SizedBox(height: 3),
                  Container(
                    height: barH,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.bottomCenter,
                        end: Alignment.topCenter,
                        colors: [
                          color.withValues(alpha: 0.35),
                          color,
                        ],
                      ),
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(4),
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    label,
                    style: const TextStyle(
                      color: SaColors.textMuted,
                      fontSize: 9,
                    ),
                  ),
                ],
              ),
            ),
          );
        }),
      );
    });
  }
}
