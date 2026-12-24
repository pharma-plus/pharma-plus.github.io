/// ========================================================================
/// PHARMA+ — SUPER ADMIN : RAPPORTS & MONITORING
/// Exports réels (PDF / CSV / Word) construits à partir des routes Edge
/// existantes ; monitoring technique réel (/superadmin/monitoring).
/// Aucune route inexistante, aucune valeur inventée.
/// ========================================================================
import 'package:flutter/material.dart';

import '../../core/services/api_client.dart';
import '../../core/services/api_list.dart';
import '../../core/services/report_export.dart';
import 'sa_theme.dart';

class ReportsMonitoringPage extends StatefulWidget {
  const ReportsMonitoringPage({super.key});

  @override
  State<ReportsMonitoringPage> createState() => _ReportsMonitoringPageState();
}

class _ReportsMonitoringPageState extends State<ReportsMonitoringPage> {
  String _tab = 'reports';
  Map<String, dynamic>? _monitoring;
  bool _monitoringLoading = true;
  String? _monitoringError;
  bool _monitoringFetched = false;
  String? _exporting;

  @override
  void initState() {
    super.initState();
  }

  Future<void> _loadMonitoring() async {
    setState(() {
      _monitoringLoading = true;
      _monitoringError = null;
      _monitoringFetched = true;
    });
    final r = await ApiClient.instance.get('/superadmin/monitoring');
    if (!mounted) return;
    setState(() {
      _monitoringLoading = false;
      if (r.success && r.data is Map) {
        _monitoring = Map<String, dynamic>.from(r.data as Map);
      } else {
        _monitoring = null;
        _monitoringError =
            r.error?.readableMessage ?? 'Réponse de monitoring invalide';
      }
    });
  }

  void _selectTab(String tab) {
    setState(() => _tab = tab);
    if (tab == 'monitoring' && !_monitoringFetched) _loadMonitoring();
  }

  Future<void> _runExport(
    String key,
    Future<List<Map<String, dynamic>>> Function() sectionsBuilder,
    String title,
    String format,
  ) async {
    if (_exporting != null) return;
    setState(() => _exporting = key);
    try {
      final sections = await sectionsBuilder();
      if (!mounted) return;
      if (sections.every((s) => (s['rows'] as List?)?.isEmpty ?? true)) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Aucune donnée disponible pour cet export.'),
          ),
        );
        return;
      }
      final period = 'Généré le ${saDate(DateTime.now().toIso8601String())}';
      switch (format) {
        case 'pdf':
          await ReportExport.exportPdf(title, sections, period);
          break;
        case 'csv':
          ReportExport.exportCsv(title, sections);
          break;
        case 'doc':
          ReportExport.exportDoc(title, sections, period);
          break;
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Export ${format.toUpperCase()} généré : $title')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Export impossible : $e')),
      );
    } finally {
      if (mounted) setState(() => _exporting = null);
    }
  }

  Future<Map<String, dynamic>> _fetchMap(String path) async {
    final r = await ApiClient.instance.get(path);
    if (!r.success || r.data is! Map) {
      throw Exception(r.error?.readableMessage ?? 'Erreur sur $path');
    }
    return Map<String, dynamic>.from(r.data as Map);
  }

  Future<List<Map<String, dynamic>>> _platformSections() async {
    final results = await Future.wait([
      _fetchMap('/superadmin/dashboard-stats'),
      _fetchMap('/superadmin/dashboard-alerts'),
    ]);
    final s = results[0];
    final alerts = results[1];
    final ph = (s['pharmacies'] as Map?) ?? const {};
    final statsRows = <List<dynamic>>[
      ['Pharmacies (total)', saNumber(ph['total'] ?? 0)],
      ['Pharmacies actives', saNumber(ph['active'] ?? 0)],
      ['Pharmacies en essai', saNumber(ph['trial'] ?? 0)],
      ['Pharmacies suspendues', saNumber(ph['suspended'] ?? 0)],
      ['Pharmacies archivées', saNumber(ph['archived'] ?? 0)],
      ['Licences actives', saNumber(s['activeLicenses'] ?? 0)],
      ['Utilisateurs actifs', saNumber(s['users'] ?? 0)],
      ['Ventes clôturées', saNumber(s['sales'] ?? 0)],
      ['Chiffre d’affaires total', saMoney(s['revenue'] ?? 0)],
      ['Prospects', saNumber(s['prospects'] ?? 0)],
      ['Tickets support', saNumber(s['tickets'] ?? 0)],
      ['Licences expirées', saNumber(alerts['expiredLicenses'] ?? 0)],
      ['Licences expirant sous 30 jours', saNumber(alerts['expiringSoon'] ?? 0)],
      ['Articles en rupture (≤ 0)', saNumber(alerts['lowStockItems'] ?? 0)],
    ];
    return [
      {
        'title': 'Synthèse plateforme',
        'headers': ['Indicateur', 'Valeur'],
        'rows': statsRows,
      },
    ];
  }

  Future<List<Map<String, dynamic>>> _pharmaciesSections() async {
    final r = await ApiClient.instance.get('/superadmin/pharmacies');
    if (!r.success) {
      throw Exception(r.error?.readableMessage ?? 'Erreur chargement');
    }
    final rows = ApiList.of(r.data)
        .map((p) => <dynamic>[
              '${p['name'] ?? ''}',
              '${p['slug'] ?? ''}',
              '${p['city'] ?? '—'}',
              saPharmacyStatusLabel(p['status']?.toString()),
              '${p['license_type'] ?? '—'}',
              p['license_expiry'] != null
                  ? '${p['license_expiry']}'.substring(0, 10)
                  : '—',
              '${p['nb_users'] ?? 0}',
              '${p['nb_branches'] ?? 0}',
            ])
        .toList();
    return [
      {
        'title': 'Portefeuille pharmacies',
        'headers': [
          'Nom',
          'Slug',
          'Ville',
          'Statut',
          'Licence',
          'Expiration',
          'Utilisateurs',
          'Agences',
        ],
        'rows': rows,
      },
    ];
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
          child: Row(
            children: [
              _TabButton(
                label: 'Rapports & exports',
                icon: Icons.assignment_outlined,
                active: _tab == 'reports',
                onTap: () => _selectTab('reports'),
              ),
              const SizedBox(width: 8),
              _TabButton(
                label: 'Monitoring',
                icon: Icons.monitor_heart_outlined,
                active: _tab == 'monitoring',
                onTap: () => _selectTab('monitoring'),
              ),
            ],
          ),
        ),
        Expanded(
          child:
              _tab == 'reports' ? _buildReports() : _buildMonitoring(),
        ),
      ],
    );
  }

  Widget _buildReports() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Exports de la plateforme',
            style: TextStyle(
              color: SaColors.text,
              fontSize: 18,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            'Les fichiers sont générés côté client à partir des données réelles '
            'des routes Edge Super Admin (aucun endpoint d’export serveur).',
            style: TextStyle(color: SaColors.textMuted, fontSize: 12),
          ),
          const SizedBox(height: 16),
          _ExportCard(
            title: 'Synthèse plateforme',
            subtitle:
                'KPI consolidés (pharmacies, licences, utilisateurs, ventes, '
                'prospects, tickets) et alertes actives.',
            icon: Icons.insights_outlined,
            accent: SaColors.emerald,
            busyKey: _exporting,
            groupKey: 'platform',
            onExport: (fmt) => _runExport(
              'platform-$fmt',
              _platformSections,
              'Synthese_plateforme',
              fmt,
            ),
          ),
          const SizedBox(height: 12),
          _ExportCard(
            title: 'Portefeuille pharmacies',
            subtitle:
                'Liste complète des pharmacies avec statut de cycle de vie, '
                'licence, expiration, utilisateurs et agences.',
            icon: Icons.local_pharmacy_outlined,
            accent: SaColors.gold,
            busyKey: _exporting,
            groupKey: 'pharmacies',
            onExport: (fmt) => _runExport(
              'pharmacies-$fmt',
              _pharmaciesSections,
              'Portefeuille_pharmacies',
              fmt,
            ),
          ),
          const SizedBox(height: 16),
          const SaCard(
            padding: EdgeInsets.all(14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SaIconBadge(
                  icon: Icons.info_outline,
                  color: SaColors.info,
                  size: 30,
                ),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Le PDF s’ouvre dans l’imprimante système sur mobile ou se '
                    'télécharge sur le web ; CSV et Word sont téléchargés '
                    'directement.',
                    style: TextStyle(color: SaColors.textMuted, fontSize: 11.5),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMonitoring() {
    if (_monitoringLoading) {
      return const SaLoading(label: 'Interrogation de /superadmin/monitoring…');
    }
    if (_monitoringError != null) {
      return SaErrorView(message: _monitoringError!, onRetry: _loadMonitoring);
    }
    final m = _monitoring ?? const {};
    final status = '${m['status'] ?? 'unknown'}';
    final ok = status == 'ok';
    final counts = (m['counts'] as Map?) ?? const {};
    final services = (m['services'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    return RefreshIndicator(
      color: SaColors.emerald,
      backgroundColor: SaColors.surface,
      onRefresh: _loadMonitoring,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SaCard(
              highlight: ok,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      SaIconBadge(
                        icon: ok ? Icons.check_circle_outline : Icons.warning_amber,
                        color: ok ? SaColors.emerald : SaColors.warning,
                      ),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: Text(
                          'Santé de la plateforme',
                          style: TextStyle(
                            color: SaColors.text,
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      SaPill(
                        label: ok ? 'Opérationnel' : 'Dégradé',
                        color: ok ? SaColors.emerald : SaColors.warning,
                        icon: ok ? Icons.check : Icons.warning_amber,
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 16,
                    runSpacing: 10,
                    children: [
                      _Meta('Version Edge', '${m['version'] ?? '—'}'),
                      _Meta(
                        'Latence PostgREST',
                        m['db_latency_ms'] != null
                            ? '${m['db_latency_ms']} ms'
                            : '—',
                      ),
                      _Meta('Heure serveur', saDate(m['server_time'])),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            SaCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SaSectionHeader(
                    title: 'Compteurs tables',
                    subtitle: 'Comptes exacts renvoyés par la base',
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      _CountChip('Pharmacies', counts['pharmacies']),
                      _CountChip('Utilisateurs', counts['users']),
                      _CountChip('Ventes', counts['sales']),
                      _CountChip('Licences', counts['licenses']),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            SaCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SaSectionHeader(
                    title: 'Services',
                    subtitle: 'Sonde HTTP réelle effectuée par l’Edge Function',
                  ),
                  const SizedBox(height: 12),
                  if (services.isEmpty)
                    const Text(
                      'Aucun service retourné.',
                      style: TextStyle(color: SaColors.textMuted, fontSize: 12),
                    )
                  else
                    ...services.map((s) {
                      final online = '${s['status']}' == 'online';
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Row(
                          children: [
                            Container(
                              width: 9,
                              height: 9,
                              decoration: BoxDecoration(
                                color: online
                                    ? SaColors.emerald
                                    : SaColors.danger,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                '${s['name'] ?? 'Service'}',
                                style: const TextStyle(
                                  color: SaColors.text,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            Text(
                              '${s['response_time'] ?? '—'}',
                              style: const TextStyle(
                                color: SaColors.textMuted,
                                fontSize: 11.5,
                              ),
                            ),
                            const SizedBox(width: 10),
                            SaPill(
                              label: online ? 'En ligne' : 'Hors ligne',
                              color:
                                  online ? SaColors.emerald : SaColors.danger,
                              dense: true,
                            ),
                          ],
                        ),
                      );
                    }),
                ],
              ),
            ),
            const SizedBox(height: 14),
            SaSecondaryButton(
              label: 'Relancer la sonde',
              icon: Icons.refresh,
              onPressed: _loadMonitoring,
            ),
          ],
        ),
      ),
    );
  }
}

class _ExportCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final Color accent;
  final String? busyKey;
  final String groupKey;
  final void Function(String format) onExport;

  const _ExportCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.accent,
    required this.busyKey,
    required this.groupKey,
    required this.onExport,
  });

  @override
  Widget build(BuildContext context) {
    return SaCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SaIconBadge(icon: icon, color: accent, size: 38),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        color: SaColors.text,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        color: SaColors.textMuted,
                        fontSize: 11.5,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              SaPrimaryButton(
                label: 'PDF',
                icon: Icons.picture_as_pdf_outlined,
                loading: busyKey == '$groupKey-pdf',
                onPressed: busyKey != null ? null : () => onExport('pdf'),
              ),
              SaSecondaryButton(
                label: 'CSV',
                icon: Icons.table_chart_outlined,
                dense: true,
                onPressed: busyKey != null ? null : () => onExport('csv'),
              ),
              SaSecondaryButton(
                label: 'Word',
                icon: Icons.description_outlined,
                dense: true,
                onPressed: busyKey != null ? null : () => onExport('doc'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TabButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;
  const _TabButton({
    required this.label,
    required this.icon,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: active
              ? SaColors.emerald.withValues(alpha: 0.16)
              : SaColors.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: active
                ? SaColors.emerald.withValues(alpha: 0.45)
                : SaColors.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 15,
              color: active ? SaColors.emerald : SaColors.textMuted,
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: active ? SaColors.text : SaColors.textSoft,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Meta extends StatelessWidget {
  final String label;
  final String value;
  const _Meta(this.label, this.value);

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: const TextStyle(color: SaColors.textMuted, fontSize: 10.5),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: const TextStyle(
            color: SaColors.text,
            fontSize: 13,
            fontWeight: FontWeight.w800,
          ),
        ),
      ],
    );
  }
}

class _CountChip extends StatelessWidget {
  final String label;
  final dynamic value;
  const _CountChip(this.label, this.value);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: SaColors.surfaceHi,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: SaColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: const TextStyle(color: SaColors.textMuted, fontSize: 10.5),
          ),
          const SizedBox(height: 2),
          Text(
            saNumber(value ?? 0),
            style: const TextStyle(
              color: SaColors.text,
              fontSize: 16,
              fontWeight: FontWeight.w900,
            ),
          ),
        ],
      ),
    );
  }
}
