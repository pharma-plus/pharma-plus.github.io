/// ========================================================================
/// PHARMA+ — SUPER ADMIN : PARAMÈTRES & SÉCURITÉ
/// Informations réelles issues de /superadmin/monitoring + navigation vers
/// les modules de contrôle. Aucune action factice.
/// ========================================================================
import 'package:flutter/material.dart';

import '../../core/services/api_client.dart';
import 'sa_theme.dart';

class SettingsSecurityPage extends StatefulWidget {
  const SettingsSecurityPage({super.key});

  @override
  State<SettingsSecurityPage> createState() => _SettingsSecurityPageState();
}

class _SettingsSecurityPageState extends State<SettingsSecurityPage> {
  Map<String, dynamic>? _info;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final r = await ApiClient.instance.get('/superadmin/monitoring');
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (r.success && r.data is Map) {
        _info = Map<String, dynamic>.from(r.data as Map);
      } else {
        _info = null;
        _error = r.error?.readableMessage ?? 'Informations indisponibles';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      color: SaColors.emerald,
      backgroundColor: SaColors.surface,
      onRefresh: _load,
      child: _loading
          ? const SaLoading(label: 'Chargement des paramètres…')
          : _error != null
              ? SaErrorView(message: _error!, onRetry: _load)
              : _content(),
    );
  }

  Widget _content() {
    final m = _info ?? const {};
    final ok = '${m['status']}' == 'ok';
    final counts = (m['counts'] as Map?) ?? const {};
    return SingleChildScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Paramètres de la plateforme',
            style: TextStyle(
              color: SaColors.text,
              fontSize: 20,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 3),
          const Text(
            'État technique réel et accès direct aux modules de contrôle.',
            style: TextStyle(color: SaColors.textMuted, fontSize: 12),
          ),
          const SizedBox(height: 16),
          SaCard(
            highlight: ok,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    SaIconBadge(
                      icon: ok ? Icons.verified_user_outlined : Icons.warning_amber,
                      color: ok ? SaColors.emerald : SaColors.warning,
                    ),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'API Edge pharma-api',
                        style: TextStyle(
                          color: SaColors.text,
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    SaPill(
                      label: ok ? 'Base accessible' : 'Base dégradée',
                      color: ok ? SaColors.emerald : SaColors.warning,
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 20,
                  runSpacing: 12,
                  children: [
                    _Info(
                      'Version Edge',
                      '${m['version'] ?? '—'}',
                      Icons.tag,
                    ),
                    _Info(
                      'Heure serveur',
                      saDate(m['server_time']),
                      Icons.schedule,
                    ),
                    _Info(
                      'Latence PostgREST',
                      m['db_latency_ms'] != null
                          ? '${m['db_latency_ms']} ms'
                          : '—',
                      Icons.speed,
                    ),
                    _Info(
                      'Compteurs',
                      '${counts['pharmacies'] ?? 0} ph. · ${counts['users'] ?? 0} util. · ${counts['licenses'] ?? 0} lic.',
                      Icons.numbers,
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          const SaSectionHeader(
            title: 'Contrôles d’accès',
            subtitle: 'Ouvrir directement les modules concernés',
          ),
          const SizedBox(height: 10),
          _NavRow(
            icon: Icons.admin_panel_settings_outlined,
            color: SaColors.emerald,
            title: 'Rôles & permissions',
            subtitle: 'Matrice RBAC et rôle super administrateur',
            onTap: () => SuperAdminNavScope.navigate(context, 'roles'),
          ),
          const SizedBox(height: 8),
          _NavRow(
            icon: Icons.group_outlined,
            color: SaColors.info,
            title: 'Utilisateurs',
            subtitle: 'Comptes, statuts, réinitialisations PIN / accès',
            onTap: () => SuperAdminNavScope.navigate(context, 'users'),
          ),
          const SizedBox(height: 8),
          _NavRow(
            icon: Icons.local_pharmacy_outlined,
            color: SaColors.gold,
            title: 'Pharmacies',
            subtitle: 'Cycle de vie : activation, suspension, archivage',
            onTap: () => SuperAdminNavScope.navigate(context, 'pharmacies'),
          ),
          const SizedBox(height: 8),
          _NavRow(
            icon: Icons.monitor_heart_outlined,
            color: SaColors.emeraldSoft,
            title: 'Rapports & monitoring',
            subtitle: 'Sonde technique et exports de données réelles',
            onTap: () => SuperAdminNavScope.navigate(context, 'reports'),
          ),
          const SizedBox(height: 16),
          const SaSectionHeader(
            title: 'Sécurité appliquée',
            subtitle: 'Faits vérifiables dans le code déployé',
          ),
          const SizedBox(height: 10),
          const SaCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _FactRow(
                  icon: Icons.key_outlined,
                  text:
                      'Authentification Supabase Auth : jetons JWT vérifiés '
                      'côté Edge (signature ES256 via JWKS du projet).',
                ),
                SizedBox(height: 10),
                _FactRow(
                  icon: Icons.devices_outlined,
                  text:
                      'Sessions applicatives enregistrées dans user_sessions ; '
                      'la suspension, l’archivage et la suppression d’une '
                      'pharmacie révoquent ses sessions actives.',
                ),
                SizedBox(height: 10),
                _FactRow(
                  icon: Icons.shield_outlined,
                  text:
                      'Routes Super Admin et licences protégées par requireSuperAdmin '
                      '(profil actif + is_super_admin), journalisées dans audit_logs.',
                ),
                SizedBox(height: 10),
                _FactRow(
                  icon: Icons.lock_outline,
                  text:
                      'Isolation multi-pharmacies (RLS) : migration Session 2 '
                      'présente dans le dépôt ; son activation en production '
                      'dépend de son application et de la validation staging.',
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          const SaSectionHeader(
            title: 'Limites connues',
            subtitle: 'Fonctions non exposées par l’API actuelle',
          ),
          const SizedBox(height: 10),
          const SaCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _FactRow(
                  icon: Icons.cloud_off_outlined,
                  text:
                      'Aucune route Edge de sauvegarde/restauration de base ni de '
                      'purge des journaux : ces opérations restent manuelles côté '
                      'console Supabase.',
                ),
                SizedBox(height: 10),
                _FactRow(
                  icon: Icons.chat_outlined,
                  text:
                      'WhatsApp et Chatbot ne sont pas configurés : leurs routes '
                      'répondent 503 NOT_CONFIGURED et aucune donnée n’est simulée.',
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
      ),
    );
  }
}

class _Info extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  const _Info(this.label, this.value, this.icon);

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: SaColors.textMuted),
            const SizedBox(width: 5),
            Text(
              label,
              style: const TextStyle(color: SaColors.textMuted, fontSize: 10.5),
            ),
          ],
        ),
        const SizedBox(height: 3),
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

class _NavRow extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  const _NavRow({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return SaCard(
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          SaIconBadge(icon: icon, color: color, size: 36),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    color: SaColors.text,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: const TextStyle(
                    color: SaColors.textMuted,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          const Icon(Icons.chevron_right, color: SaColors.textMuted),
        ],
      ),
    );
  }
}

class _FactRow extends StatelessWidget {
  final IconData icon;
  final String text;
  const _FactRow({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: SaColors.gold),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(
              color: SaColors.textSoft,
              fontSize: 12,
              height: 1.45,
            ),
          ),
        ),
      ],
    );
  }
}
