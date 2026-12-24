/// ========================================================================
/// PHARMA+ — SUPER ADMIN : SHELL NAVIGATION
/// Portail unifié graphite / émeraude / champagne, responsive mobile/desktop.
/// ========================================================================
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/services/api_client.dart';
import '../../core/services/auth_store.dart';
import 'chatbot_management.dart';
import 'crm_support.dart';
import 'reports_monitoring.dart';
import 'role_management_page.dart';
import 'sa_theme.dart';
import 'settings_security.dart';
import 'subscription_management.dart';
import 'super_admin_dashboard.dart';
import 'super_admin_portal.dart';
import 'users_management_page.dart';
import 'whatsapp_management.dart';

class _SaNavItem {
  final String id;
  final String group;
  final String label;
  final String subtitle;
  final IconData icon;
  final Color accent;
  const _SaNavItem({
    required this.id,
    required this.group,
    required this.label,
    required this.subtitle,
    required this.icon,
    required this.accent,
  });
}

const List<_SaNavItem> _saItems = [
  _SaNavItem(
    id: 'dashboard',
    group: 'Pilotage',
    label: 'Tableau de bord',
    subtitle: 'Vue globale temps réel',
    icon: Icons.space_dashboard_outlined,
    accent: SaColors.gold,
  ),
  _SaNavItem(
    id: 'pharmacies',
    group: 'Pilotage',
    label: 'Pharmacies',
    subtitle: 'Cycle de vie & statistiques',
    icon: Icons.local_pharmacy_outlined,
    accent: SaColors.emerald,
  ),
  _SaNavItem(
    id: 'subscriptions',
    group: 'Clients & revenus',
    label: 'Abonnements & licences',
    subtitle: 'Plans, renouvellements, statuts',
    icon: Icons.workspace_premium_outlined,
    accent: SaColors.gold,
  ),
  _SaNavItem(
    id: 'users',
    group: 'Clients & revenus',
    label: 'Utilisateurs',
    subtitle: 'Comptes & accès',
    icon: Icons.group_outlined,
    accent: SaColors.info,
  ),
  _SaNavItem(
    id: 'roles',
    group: 'Clients & revenus',
    label: 'Rôles & permissions',
    subtitle: 'Matrice RBAC',
    icon: Icons.admin_panel_settings_outlined,
    accent: SaColors.emerald,
  ),
  _SaNavItem(
    id: 'crm',
    group: 'Relation client',
    label: 'CRM & Support',
    subtitle: 'Prospects, tickets, factures',
    icon: Icons.support_agent_outlined,
    accent: SaColors.warning,
  ),
  _SaNavItem(
    id: 'whatsapp',
    group: 'Relation client',
    label: 'WhatsApp',
    subtitle: 'Canal de messagerie',
    icon: Icons.chat_outlined,
    accent: SaColors.emerald,
  ),
  _SaNavItem(
    id: 'chatbot',
    group: 'Relation client',
    label: 'Chatbot IA',
    subtitle: 'Assistant & transfert humain',
    icon: Icons.smart_toy_outlined,
    accent: SaColors.info,
  ),
  _SaNavItem(
    id: 'reports',
    group: 'Système',
    label: 'Rapports & monitoring',
    subtitle: 'Exports & santé technique',
    icon: Icons.monitor_heart_outlined,
    accent: SaColors.emerald,
  ),
  _SaNavItem(
    id: 'settings',
    group: 'Système',
    label: 'Paramètres & sécurité',
    subtitle: 'Configuration de la plateforme',
    icon: Icons.settings_outlined,
    accent: SaColors.gold,
  ),
];

class SuperAdminShell extends StatefulWidget {
  final String initialSection;
  const SuperAdminShell({super.key, this.initialSection = 'dashboard'});

  @override
  State<SuperAdminShell> createState() => _SuperAdminShellState();
}

class _SuperAdminShellState extends State<SuperAdminShell> {
  late String _selected;
  int _refreshTick = 0;
  Map<String, dynamic>? _stats;
  bool _statsLoading = false;

  @override
  void initState() {
    super.initState();
    _selected = _saItems.any((i) => i.id == widget.initialSection)
        ? widget.initialSection
        : 'dashboard';
    _loadStats();
  }

  _SaNavItem get _current => _saItems.firstWhere(
        (i) => i.id == _selected,
        orElse: () => _saItems.first,
      );

  Future<void> _loadStats() async {
    if (_statsLoading) return;
    _statsLoading = true;
    try {
      final r = await ApiClient.instance.get('/superadmin/dashboard-stats');
      if (mounted && r.success && r.data is Map) {
        setState(() => _stats = Map<String, dynamic>.from(r.data as Map));
      }
    } catch (_) {
      // Indicateur secondaire : pas d'erreur bloquante dans le shell.
    } finally {
      _statsLoading = false;
    }
  }

  void _go(String id) {
    if (!_saItems.any((i) => i.id == id)) return;
    if (Navigator.of(context).canPop()) {
      // Le shell est racine : aucun push ne doit être dépilé ici.
    }
    setState(() {
      _selected = id;
      _refreshTick++;
    });
    _loadStats();
  }

  void _refreshCurrent() {
    setState(() => _refreshTick++);
    _loadStats();
  }

  Widget _buildPage() {
    final Widget page;
    switch (_selected) {
      case 'pharmacies':
        page = const SuperAdminPortal();
        break;
      case 'subscriptions':
        page = const SubscriptionManagementPage();
        break;
      case 'users':
        page = const UsersManagementPage(embedded: true);
        break;
      case 'roles':
        page = const RoleManagementPage(embedded: true);
        break;
      case 'crm':
        page = const CRMSupportPage();
        break;
      case 'whatsapp':
        page = const WhatsAppManagementPage();
        break;
      case 'chatbot':
        page = const ChatbotManagementPage();
        break;
      case 'reports':
        page = const ReportsMonitoringPage();
        break;
      case 'settings':
        page = const SettingsSecurityPage();
        break;
      default:
        page = const SuperAdminDashboardPage();
    }
    return KeyedSubtree(
      key: ValueKey('$_selected-$_refreshTick'),
      child: page,
    );
  }

  Widget _sidebar({required bool inDrawer}) {
    final user = context.watch<AuthStore>().user;
    final groups = <String>[];
    for (final item in _saItems) {
      if (!groups.contains(item.group)) groups.add(item.group);
    }
    final ph = (_stats?['pharmacies'] as Map?) ?? const {};
    return Container(
      decoration: const BoxDecoration(
        color: SaColors.sidebar,
        border: Border(right: BorderSide(color: SaColors.border)),
      ),
      child: SafeArea(
        right: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 18, 14, 14),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [SaColors.goldSoft, SaColors.gold],
                      ),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(Icons.shield_rounded,
                        color: Color(0xFF1A1F24), size: 21),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'PHARMA+',
                          style: TextStyle(
                            color: SaColors.text,
                            fontWeight: FontWeight.w900,
                            fontSize: 16,
                            letterSpacing: 1.2,
                          ),
                        ),
                        Text(
                          'CONSOLE SUPER ADMIN',
                          style: TextStyle(
                            color: SaColors.gold,
                            fontSize: 9,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 1,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (inDrawer)
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close, color: SaColors.textMuted),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: SaColors.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: SaColors.border),
                ),
                child: Row(
                  children: [
                    const SaIconBadge(
                      icon: Icons.local_pharmacy_outlined,
                      color: SaColors.emerald,
                      size: 32,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${ph['total'] ?? '—'} pharmacies',
                            style: const TextStyle(
                              color: SaColors.text,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          Text(
                            '${ph['active'] ?? '—'} actives · ${ph['suspended'] ?? '—'} suspendues',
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
                  ],
                ),
              ),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(10, 4, 10, 16),
                children: [
                  for (final group in groups) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 14, 10, 6),
                      child: Text(
                        group.toUpperCase(),
                        style: const TextStyle(
                          color: SaColors.textMuted,
                          fontSize: 9.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.2,
                        ),
                      ),
                    ),
                    for (final item in _saItems.where((i) => i.group == group))
                      _navTile(item),
                  ],
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
              decoration: const BoxDecoration(
                border: Border(top: BorderSide(color: SaColors.border)),
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 17,
                    backgroundColor: SaColors.emerald.withValues(alpha: 0.18),
                    child: Text(
                      user?.initials ?? 'SA',
                      style: const TextStyle(
                        color: SaColors.emeraldSoft,
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          user?.fullName ?? 'Super Admin',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: SaColors.text,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          user?.email ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: SaColors.textMuted,
                            fontSize: 10,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Déconnexion',
                    onPressed: () => context.read<AuthStore>().signOut(),
                    icon: const Icon(Icons.logout,
                        color: SaColors.textMuted, size: 18),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _navTile(_SaNavItem item) {
    final selected = item.id == _selected;
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Material(
        color: selected
            ? item.accent.withValues(alpha: 0.12)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(11),
        child: InkWell(
          borderRadius: BorderRadius.circular(11),
          onTap: () {
            if (Navigator.of(context).canPop() && _isDrawerOpen()) {
              Navigator.pop(context);
            }
            _go(item.id);
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(11),
              border: Border.all(
                color: selected
                    ? item.accent.withValues(alpha: 0.28)
                    : Colors.transparent,
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: selected
                        ? item.accent.withValues(alpha: 0.2)
                        : SaColors.surface,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Icon(
                    item.icon,
                    size: 16,
                    color: selected ? item.accent : SaColors.textMuted,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    item.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: selected ? SaColors.text : SaColors.textSoft,
                      fontSize: 12.5,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                    ),
                  ),
                ),
                if (selected)
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: item.accent,
                      shape: BoxShape.circle,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  bool _isDrawerOpen() {
    final scope = Scaffold.maybeOf(context);
    return scope?.isDrawerOpen ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final compact = width < 1024;
    final page = _buildPage();

    return Theme(
      data: buildSuperAdminTheme(),
      child: SuperAdminNavScope(
        current: _selected,
        go: _go,
        child: Scaffold(
          backgroundColor: SaColors.bg,
          drawer: compact
              ? Drawer(
                  width: 282,
                  backgroundColor: SaColors.sidebar,
                  child: _sidebar(inDrawer: true),
                )
              : null,
          body: Row(
            children: [
              if (!compact) SizedBox(width: 262, child: _sidebar(inDrawer: false)),
              Expanded(
                child: Column(
                  children: [
                    _topBar(compact),
                    Expanded(child: page),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _topBar(bool compact) {
    final item = _current;
    return Container(
      height: 64,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: const BoxDecoration(
        color: SaColors.bg,
        border: Border(bottom: BorderSide(color: SaColors.border)),
      ),
      child: Row(
        children: [
          if (compact)
            Builder(
              builder: (ctx) => IconButton(
                tooltip: 'Menu',
                onPressed: () => Scaffold.of(ctx).openDrawer(),
                icon: const Icon(Icons.menu, color: SaColors.text),
              ),
            ),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Super Admin  /  ${item.group}',
                  style: const TextStyle(
                    color: SaColors.textMuted,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.3,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  item.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: SaColors.text,
                    fontSize: 17,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ],
            ),
          ),
          if (!compact)
            SaPill(
              label: 'Session chiffrée',
              color: SaColors.emerald,
              icon: Icons.lock_outline,
              dense: true,
            ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: 'Actualiser',
            onPressed: _refreshCurrent,
            icon: const Icon(Icons.refresh, color: SaColors.textSoft, size: 20),
          ),
        ],
      ),
    );
  }
}

/// Conservé pour compatibilité avec les anciens imports.
class ShellBackButton extends StatelessWidget {
  const ShellBackButton({super.key});
  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: const Icon(Icons.arrow_back, color: SaColors.textSoft),
      onPressed: () => Navigator.of(context).maybePop(),
    );
  }
}
