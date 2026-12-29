import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/services/api_client.dart';
import '../../core/services/app_guards.dart';
import '../../core/services/auth_store.dart';
import '../../core/theme/colors.dart';
import '../../core/utils/calculations.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/connection_status_indicator.dart';
import '../../core/widgets/marble_texture.dart';
import '../../core/widgets/medication_image.dart';
import '../../core/widgets/pharma_logo.dart';

import '../../core/services/scaffold_key.dart';
import '../floor_plan/pharmacy_plan_page.dart';
import '../notifications/notifications_page.dart';
import '../pos/payment_models.dart';
import '../pos/pos_models.dart';
import '../pos/pos_page.dart';
import '../scanner/scanner_page.dart';
import '../sales_day/pages/sales_intelligence_shell.dart';
import '../shell/app_side_menu.dart';
import '../shell/shell_nav.dart';
import '../stock/stock_page.dart';
import 'pos_panel.dart';
import 'global_search.dart';

/// Vrai si le thème système est sombre (fond graphite).
bool dashDark(BuildContext c) => Theme.of(c).brightness == Brightness.dark;

/// Vrai quand le fond des pages est FONCÉ : émeraude métallisée (thème
/// clair) ET graphite (thème sombre). Les deux fonds étant foncés, le
/// dashboard utilise TOUJOURS le rendu « verre fumé » + écritures claires
/// (l'ancien rendu marbre clair / encre foncée n'est plus utilisé).
bool dashDarkUi(BuildContext c) => true;

Color dashText(BuildContext c) => Colors.white;
Color dashTextSoft(BuildContext c) => Colors.white70;

/// Panneaux translucides : la texture (émeraude / graphite) reste visible.
Color dashPanel(BuildContext c) =>
    dashDarkUi(c) ? AppColors.graphite : Colors.black.withValues(alpha: 0.15);

/// ============================================================
/// DASHBOARD PHARMA+ — reconstruction IDENTIQUE à la maquette :
/// SIDEBAR (logo croix+feuille, 13 modules, admin, horloge)
/// TOPBAR (recherche + scan or + pharmacie + alertes)
/// 8 KPI 3D en 4x2 · ALERTES STOCK · PLAN 3D ISOMÉTRIQUE
/// BARRE STATS (5 tuiles) · POINT DE VENTE
/// ============================================================
class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});
  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  Map<String, dynamic>? _data;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    // Affiche immédiatement la structure du dashboard pendant que les
    // données réelles arrivent. Les getters utilisent 0/vides tant que
    // l'aperçu n'est pas encore disponible : on évite un écran bloquant.
    _data = const <String, dynamic>{};
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final result = await ApiClient.instance.get('/dashboard/overview', query: {
      'offsetMin': '${DateTime.now().timeZoneOffset.inMinutes}',
    });
    if (!mounted) return;
    if (!result.success) {
      setState(() {
        _loading = false;
        _error = result.error?.message ?? 'Erreur';
      });
      return;
    }
    setState(() {
      final d = result.data;
      _data = d is Map<String, dynamic>
          ? d
          : (d is Map ? Map<String, dynamic>.from(d) : null);
      _loading = false;
    });
    _loadNotificationCount();
    _loadStockAlerts();
  }

  /// Alertes stock : produits réellement en stock faible / expirant /
  /// expirés (API /stock/alerts). Aucun produit fictif affiché.
  Future<void> _loadStockAlerts() async {
    final r = await ApiClient.instance.get('/stock/alerts');
    if (!mounted || !r.success || r.data == null) return;
    List<Map<String, dynamic>> listOf(dynamic v) =>
        (v is List ? v : const []).whereType<Map<String, dynamic>>().toList();
    final d = r.data;
    if (d is Map) {
      setState(() {
        _lowStockRows = listOf(d['low_stock']);
        _expiringRows = listOf(d['expiring']);
        _expiredRows = listOf(d['expired']);
      });
    } else {
      setState(() {
        _lowStockRows = listOf(d);
        _expiringRows = [];
        _expiredRows = [];
      });
    }
  }

  /// Badge de notifications : valeur réelle depuis l'API (aucun chiffre
  /// codé en dur). Silencieux en cas d'échec (badge = 0).
  Future<void> _loadNotificationCount() async {
    final r = await ApiClient.instance.get('/notifications');
    if (!mounted || !r.success) return;
    final d = r.data;
    final meta = (d is Map) ? d['meta'] : null;
    final unread = meta is Map ? meta['unread'] : null;
    setState(() => _notificationCount = _int(unread ?? 0));
  }

  // ============================================================
  // DONNÉES 100 % RÉELLES — aucune valeur de repli : si la base
  // est vide, l'indicateur vaut 0. Les pourcentages de tendance
  // sont calculés depuis les comparatifs renvoyés par l'API.
  // ============================================================
  double _num(dynamic v) =>
      v == null ? 0 : (num.tryParse('$v') ?? 0).toDouble();
  int _int(dynamic v) =>
      v == null ? 0 : (int.tryParse('$v') ?? num.tryParse('$v')?.round() ?? 0);

  double get _revenueToday => _num(_flat0(_data, 'revenue', 'revenue_today'));
  double get _revenueYesterday =>
      _num(_flat0(_data, 'revenue', 'revenue_yesterday'));
  double get _revenueMonth => _num(_flat0(_data, 'revenue', 'revenue_month'));
  double get _profitMonth => _num(_flat0(_data, 'revenue', 'profit_month'));
  double get _profitLastMonth =>
      _num(_flat0(_data, 'revenue', 'profit_last_month'));
  int get _medications =>
      _int(_nested(_data, 'counts', 'medications', 'total'));
  int get _productsInStock =>
      _int(_flat0(_data, 'alerts', 'products_in_stock'));
  int get _lowStock => _int(_flat0(_data, 'alerts', 'low_stock'));
  int get _expiring => _int(_flat0(_data, 'alerts', 'expiring'));
  int get _expired => _int(_flat0(_data, 'alerts', 'expired'));
  int get _pendingOrders => _int(_flat0(_data, 'alerts', 'pending_orders'));
  int get _suppliers => _int(_nested(_data, 'counts', 'suppliers', 'total'));
  int get _customers => _int(_nested(_data, 'counts', 'customers', 'total'));
  int get _employees => _int(_top0(_data, 'employees_present'));

  /// Tendances réelles (% de variation vs période précédente) —
  /// null = pas de comparaison possible → aucune invention affichée.
  double? get _trendRevenueToday =>
      periodVariation(_revenueToday, _revenueYesterday);
  double? get _trendProfitMonth =>
      periodVariation(_profitMonth, _profitLastMonth);

  int _notificationCount = 0;

  /// Alertes stock RÉELLES (listes renvoyées par /stock/alerts).
  List<Map<String, dynamic>> _lowStockRows = [];
  List<Map<String, dynamic>> _expiringRows = [];
  List<Map<String, dynamic>> _expiredRows = [];

  static dynamic _flat0(
    Map<String, dynamic>? map,
    String section,
    String key,
  ) =>
      _nested(map, section, key);

  static dynamic _top0(Map<String, dynamic>? map, String key) =>
      map == null ? null : map[key];

  static dynamic _nested(
    Map<String, dynamic>? map,
    String a,
    String b, [
    String? c,
  ]) {
    if (map == null) return null;
    final section = map[a];
    if (section is! Map) return null;
    if (c == null) return section[b];
    final inner = section[b];
    return inner is Map ? inner[c] : null;
  }

  void _push(Widget page) =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));

  Future<void> _onLogout() async {
    // Déconnexion RÉELLE avec confirmation humaine (jamais par accident).
    if (await confirmSignOut(context)) {
      if (!mounted) return;
      await context.read<AuthStore>().signOut();
    }
  }

  /// Ouvre le drawer latéral (mobile/tablette) via le service de clé Scaffold.
  void _openMenuDrawer() {
    final scaffold = ScaffoldKeyService.scaffoldKey?.currentState;
    if (scaffold != null) {
      scaffold.openDrawer();
    }
  }

  VoidCallback? _kpiTap(String label) {
    switch (label) {
      case 'VENTES DU JOUR':
        // Nouveau module PHARMA+ SALES INTELLIGENCE (indépendant du POS,
        // données réelles directes) : 2 appels API légers /sales/day +
        // /sales/day/transactions. JAMAIS le POS complet : son ouverture
        // charge catalogue, clients, branches, facets, ventes suspendues
        // et sessions de caisse — c'était la cause du gel du dashboard
        // sur smartphone.
        return () => _push(const SalesIntelligenceShell());
      case 'MÉDICAMENTS':
        return () => ShellNav.index.value = 3; // catalogue
      case 'PRODUITS EN STOCK':
        // Carte « Produits en stock » → onglet Stock (navigation shell).
        return StockPage.openWith;
      case 'COMMANDES':
        return () => ShellNav.index.value = 6; // achats
      case 'FOURNISSEURS':
        return () => ShellNav.index.value = 5; // fournisseurs
      case 'CLIENTS':
        return () => ShellNav.index.value = 7; // clients
      case 'EMPLOYÉS':
        return () => ShellNav.index.value = 8; // employés
      case 'BÉNÉFICE MOIS':
        // Le KPI « Bénéfice » doit ouvrir la page Bénéfices/marges (index 18),
        // pas la page Rapports (index 9) du fallback historique.
        return () => ShellNav.index.value = 18;
      default:
        return () => ShellNav.index.value = 9; // rapports
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Scaffold(
        key: _scaffoldKey,
        backgroundColor: Colors.transparent,
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.cloud_off, size: 64, color: AppColors.warning),
              const SizedBox(height: 12),
              Text(_error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: AppColors.textPrimary)),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                  onPressed: _load,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Recommencer')),
            ]),
          ),
        ),
      );
    }
    // ---- Smartphones & tablettes (< 1150 px) : disposition DÉDIÉE ----
    // La disposition desktop (top bar 62 px, KPI 4 colonnes, Alertes +
    // Plan 3D en ligne, POS latéral) reste EXACTEMENT celle d'origine à
    // partir de 1150 px. En dessous, on construit une expérience mobile
    // propre : top bar compacte, KPI 1-3 colonnes, sections verticales.
    final vwNow = MediaQuery.sizeOf(context).width;
    if (vwNow < 1150) return _buildCompactLayout(context, vwNow);
    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: Colors.transparent,
      body: Builder(builder: (context) {
        // Breakpoints calculés sur la LARGEUR TOTALE de la fenêtre (et non
        // le cadre du dashboard) : la sidebar fixe est rendue par le shell,
        // le dashboard vit dans un Expanded à droite.
        final vw = MediaQuery.sizeOf(context).width;
        // Mini-POS latéral fixe sur dashboard PC (zone dédiée, visible pendant
        // le défilement du contenu gauche). Largeur adaptative pour rester
        // stable sans masquer KPI/sections sur les résolutions PC demandées.
        final showPosPanel = vw >= 1200;
        final posWidth = vw >= 1366
            ? 430.0
            : vw >= 1280
                ? 390.0
                : 360.0;
        // Sidebar fixe sur desktop ; hamburger + overlay sur écrans réduits.
        final showSidebar = vw >= 1150;
        // Écrans bas (1366×768, 1536×864...) : proportions compactes pour
        // que TOUT le dashboard (KPI, alertes, plan 3D, barre basse) reste
        // entièrement visible, sans carte ni cellule coupée.
        final vh = MediaQuery.sizeOf(context).height;
        final compact = vh < 900;
        return Stack(children: [
          Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ValueListenableBuilder<bool>(
                      valueListenable: SideMenuState.collapsed,
                      builder: (context, collapsed, _) => _TopBar(
                        onMenu: showSidebar ? null : _openMenuDrawer,
                        collapsed: collapsed,
                        onToggleSidebar:
                            showSidebar ? SideMenuState.toggle : null,
                        onScan: () => _push(const ScannerPage()),
                        onNotifications: () => _push(const NotificationsPage()),
                        onSettings: () => ShellNav.index.value = 11,
                        onLock: () =>
                            context.read<AuthStore>().lockSession(manual: true),
                        onLogout: _onLogout,
                        notificationCount: _notificationCount,
                      ),
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        // L'analytique doit rester atteignable sur les
                        // écrans desktop bas, à la molette comme au tactile.
                        physics: const ClampingScrollPhysics(),
                        padding: EdgeInsets.fromLTRB(
                            14, compact ? 10 : 14, 14, compact ? 8 : 10),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _buildKpiGrid(compact: compact),
                              SizedBox(height: compact ? 10 : 12),
                              Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(
                                      flex: 5,
                                      child: _AlertsStockPanel(
                                        lowStock: _lowStock,
                                        expiring: _expiring,
                                        lowStockRows: _lowStockRows,
                                        expiringRows: _expiringRows,
                                        expiredRows: _expiredRows,
                                        onViewAll: () =>
                                            StockPage.openWith(filter: 'low'),
                                        compact: compact,
                                      ),
                                    ),
                                    SizedBox(width: compact ? 10 : 12),
                                    Expanded(
                                      flex: 7,
                                      child: _Plan3DPanel(
                                          onOpen: () =>
                                              _push(const PharmacyPlanPage()),
                                          compact: compact),
                                    ),
                                  ]),
                              SizedBox(height: compact ? 10 : 12),
                              // Analytics : sur mobile pleine largeur, sur desktop aligné sur Alertes Stock (flex: 5)
                              compact
                                  ? _AnalyticsSection(
                                      revenueToday: _revenueToday,
                                      revenueMonth: _revenueMonth,
                                      profitMonth: _profitMonth,
                                      expiring: _expiring,
                                      expired: _expired,
                                      lowStock: _lowStock,
                                      compact: compact,
                                    )
                                  : Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Expanded(
                                          flex: 5,
                                          child: _AnalyticsSection(
                                            revenueToday: _revenueToday,
                                            revenueMonth: _revenueMonth,
                                            profitMonth: _profitMonth,
                                            expiring: _expiring,
                                            expired: _expired,
                                            lowStock: _lowStock,
                                            compact: compact,
                                          ),
                                        ),
                                        // Espace flex: 7 pour aligner avec la proportion Alertes Stock / Plan3D
                                        const Expanded(
                                            flex: 7, child: SizedBox.shrink()),
                                      ],
                                    ),
                            ]),
                      ),
                    ),
                  ]),
            ),
            if (showPosPanel) ...[
              Container(width: 1, color: AppColors.dividerDark),
              SizedBox(
                  width: posWidth,
                  child: _PosPanel(
                      onCheckout: () => _push(const PosPage()),
                      onPrefilled:
                          (lines, discount, isPercent, payment, customerId) =>
                              _push(PosPage(
                                  initialLines: lines,
                                  initialDiscount: discount,
                                  initialDiscountIsPercent: isPercent,
                                  initialPayment: payment,
                                  initialCustomerId: customerId)),
                      compact: compact)),
            ],
          ]),
          if (_loading)
            const Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: LinearProgressIndicator(
                minHeight: 2,
                color: AppColors.emerald,
                backgroundColor: Colors.transparent,
              ),
            ),
        ]);
      }),
    );
  }

  /// ============================================================
  /// DISPOSITION COMPACTE (smartphone + tablette, < 1150 px).
  ///
  /// Top bar mobile compacte → accueil (bienvenue, pharmacie, date) →
  /// 8 KPI (1-3 colonnes) → Alertes stock → Plan 3D → Analytique.
  /// Défilement vertical naturel, aucune largeur fixe héritée du PC,
  /// aucun panneau POS latéral (le POS complet reste accessible via
  /// la navigation inférieure et les KPI, sans modification du POS).
  /// ============================================================
  Widget _buildCompactLayout(BuildContext context, double vw) {
    final mq = MediaQuery.of(context);
    final phone = mq.size.shortestSide < 600;
    final isDark = dashDarkUi(context);
    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: Colors.transparent,
      body: Stack(children: [
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _MobileTopBar(
            onMenu: _openMenuDrawer,
            onScan: () => _push(const ScannerPage()),
            onNotifications: () => _push(const NotificationsPage()),
            onSettings: () => ShellNav.index.value = 11,
            onLock: () => context.read<AuthStore>().lockSession(manual: true),
            onLogout: _onLogout,
            notificationCount: _notificationCount,
          ),
          Expanded(
            child: SingleChildScrollView(
              // Défilement vertical naturel : ClampingPhysics comme desktop.
              physics: const ClampingScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _MobileWelcomeHeader(isDark: isDark),
                    const SizedBox(height: 12),
                    _buildMobileKpiGrid(context, vw),
                    const SizedBox(height: 12),
                    // Sections métier empilées verticalement (pleine largeur).
                    _AlertsStockPanel(
                      lowStock: _lowStock,
                      expiring: _expiring,
                      lowStockRows: _lowStockRows,
                      expiringRows: _expiringRows,
                      expiredRows: _expiredRows,
                      onViewAll: () => StockPage.openWith(filter: 'low'),
                      compact: true,
                    ),
                    const SizedBox(height: 12),
                    _Plan3DPanel(
                      onOpen: () => _push(const PharmacyPlanPage()),
                      compact: true,
                      phone: phone,
                    ),
                    const SizedBox(height: 12),
                    _AnalyticsSection(
                      revenueToday: _revenueToday,
                      revenueMonth: _revenueMonth,
                      profitMonth: _profitMonth,
                      expiring: _expiring,
                      expired: _expired,
                      lowStock: _lowStock,
                      compact: true,
                      // Smartphones : graphiques empilés pleine largeur
                      // (pas de scroll horizontal global) ; tablettes :
                      // deux graphiques côte à côte.
                      layout: phone
                          ? _AnalyticsLayout.stacked
                          : _AnalyticsLayout.sideBySide,
                    ),
                  ]),
            ),
          ),
        ]),
        if (_loading)
          const Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: LinearProgressIndicator(
              minHeight: 2,
              color: AppColors.emerald,
              backgroundColor: Colors.transparent,
            ),
          ),
      ]),
    );
  }

  Widget _buildKpiGrid({required bool compact}) {
    final kpis = _kpiDefs();
    // Gabarit précédent validé : quatre colonnes sur PC, deux sur mobile.
    // La largeur de fenêtre décide du mode, pas la largeur réduite après le
    // panneau POS, afin d'éviter des cartes géantes en deux colonnes.
    final cols = MediaQuery.of(context).size.width >= 980 ? 4 : 2;
    return GridView.count(
      crossAxisCount: cols,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      crossAxisSpacing: compact ? 10 : 12,
      mainAxisSpacing: compact ? 10 : 12,
      childAspectRatio: compact ? 1.28 : 0.95,
      children: [
        for (var i = 0; i < kpis.length; i++)
          _KpiCard(
            key: ValueKey('kpi-${kpis[i].label}'),
            def: kpis[i],
            onTap: _kpiTap(kpis[i].label),
          ),
      ],
    );
  }

  /// Définitions des 8 KPI - source unique partagée par la grille desktop
  /// (4 colonnes) et la grille mobile/tablette (1-3 colonnes). Le filtrage
  /// par `canSeeModule` est conservé à l'identique, aucune valeur inventée.
  List<_KpiDef> _kpiDefs() {
    // Tendance affichée UNIQUEMENT si un comparatif réel existe.
    String? pct(double? v) =>
        v == null ? null : '${v >= 0 ? '+' : ''}${v.toStringAsFixed(1)}%';
    final auth = AuthStore.instance;
    final kpis = <_KpiDef>[
      _KpiDef(
          label: 'VENTES DU JOUR',
          value: Fmt.money(_revenueToday),
          trendPct: pct(_trendRevenueToday),
          trendVs: 'vs hier',
          image: 'assets/images/kpi_bg_1.webp',
          badge: Icons.point_of_sale_rounded,
          badgeColor: AppColors.emeraldRich,
          module: 'pos',
          // NOUVELLE illustration client (theme clair) : fond sombre -> plein
          // cadre sur l'emeraude des KPI.
          lightFullBleed: true,
          lightImage: 'assets/images/kpi_ventes_du_jour.png',
          // Image centrée et légèrement réduite, légèrement descendue pour caler le socle 3D.
          imageScale: 1.05,
          imageAlignment: const Alignment(0, 0.03)),
      _KpiDef(
          label: 'MÉDICAMENTS',
          value: Fmt.number(_medications),
          sub: 'Références catalogue',
          image: 'assets/images/kpi_bg_2.webp',
          badge: Icons.medication_rounded,
          badgeColor: AppColors.cardBlue,
          module: 'catalog',
          // NOUVELLE illustration client (theme clair) : fond sombre -> plein cadre.
          lightFullBleed: true,
          lightImage: 'assets/images/kpi_medicaments.png',
          // Descendre l'illustration pour bien caler le socle 3D en bas.
          imageAlignment: const Alignment(0, 0.92)),
      _KpiDef(
          label: 'PRODUITS EN STOCK',
          value: Fmt.number(_productsInStock),
          sub: 'En pharmacie',
          image: 'assets/images/kpi_bg_3.webp',
          badge: Icons.warning_amber_rounded,
          badgeColor: AppColors.cardAmber,
          module: 'stock',
          // Descendre l'illustration pour bien caler le socle 3D en bas.
          imageAlignment: const Alignment(0, 0.92),
          imageScale: 1.05),
      _KpiDef(
          label: 'COMMANDES',
          value: '$_pendingOrders',
          sub: 'En attente',
          image: 'assets/images/kpi_bg_4.webp',
          badge: Icons.fact_check_rounded,
          badgeColor: AppColors.cardPurple,
          module: 'purchases',
          // Image centrée et légèrement réduite, légèrement descendue pour caler le socle 3D.
          imageScale: 1.05,
          imageAlignment: const Alignment(0, 0.03)),
      _KpiDef(
        label: 'FOURNISSEURS',
        value: Fmt.number(_suppliers),
        sub: '',
        image: 'assets/images/kpi_bg_5.webp',
        badge: Icons.local_shipping_rounded,
        badgeColor: AppColors.petroleumBlue,
        module: 'suppliers',
        // NOUVELLE illustration client (theme clair) : fond sombre -> plein cadre.
        lightFullBleed: true,
        lightImage: 'assets/images/kpi_fournisseurs.png',
      ),
      _KpiDef(
          label: 'CLIENTS',
          value: Fmt.number(_customers),
          sub: '',
          image: 'assets/images/kpi_bg_6.webp',
          badge: Icons.groups_rounded,
          badgeColor: AppColors.emeraldDeep,
          module: 'customers',
          // Thème clair : illustration agrandie et CENTRÉE sur l'émeraude.
          lightWidthFactor: 0.90,
          lightAlign: Alignment(0, 0.45)),
      _KpiDef(
        label: 'EMPLOYÉS',
        value: '$_employees',
        sub: '',
        image: 'assets/images/kpi_bg_7.webp',
        badge: Icons.person_rounded,
        badgeColor: AppColors.emeraldInk,
        module: 'employees',
        // Illustration employe : en thème clair, l'asset "light" original
        // (kpi_bg_light_7, fond transparent + brossard blanc) est pose plein
        // cadre sur l'emeraude -> plus de fond blanc ni fond graphite, et le
        // cheveux / le visage sont conserves.
        lightFullBleed: true,
        lightImage: 'assets/images/kpi_employes.png',
        lightScale: 1.0,
      ),
      _KpiDef(
          label: 'BÉNÉFICE MOIS',
          value: Fmt.money(_profitMonth),
          trendPct: pct(_trendProfitMonth),
          trendVs: 'vs mois dernier',
          image: 'assets/images/kpi_bg_8.webp',
          badge: Icons.bar_chart_rounded,
          badgeColor: AppColors.champagneGold,
          module: 'reports',
          // Légèrement zoomé + descendu pour caler le socle 3D.
          imageScale: 1.10,
          imageAlignment: const Alignment(0, 0.92)),
    ].where((k) => k.module == null || auth.canSeeModule(k.module!)).toList();
    return kpis;
  }

  /// Grille KPI mobile/tablette : 1 colonne sous 360 px (très petit
  /// écran), 2 colonnes smartphone, 3 colonnes tablette. Hauteur des
  /// cartes fixée (`mainAxisExtent`) pour des cartes régulières,
  /// lisibles et sans débordement, illustrations conservées.
  Widget _buildMobileKpiGrid(BuildContext context, double vw) {
    final kpis = _kpiDefs();
    final cols = vw < 360 ? 1 : (vw < 700 ? 2 : 3);
    final extent = cols == 2 ? 142.0 : 150.0;
    return GridView.builder(
      key: const ValueKey('mobile-kpi-grid'),
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: cols,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
        mainAxisExtent: extent,
      ),
      itemCount: kpis.length,
      itemBuilder: (context, i) => _KpiCard(
        key: ValueKey('kpi-${kpis[i].label}'),
        def: kpis[i],
        onTap: _kpiTap(kpis[i].label),
      ),
    );
  }
}

/// Définition d'une carte KPI : badge, sous-titre et tendance RÉELLE
/// (null = pas de comparaison disponible → rien n'est inventé).
class _KpiDef {
  final String label;
  final String value;
  final String sub;
  final String? trendPct;
  final String trendVs;

  /// Illustration 3D d'arrière-plan extraite de la maquette
  /// (assets/images/kpi_bg_N.webp). Les anciens cartons avec une seconde
  /// illustration au premier plan ne sont plus utilisés.
  final String image;
  final IconData badge;
  final Color badgeColor;

  /// Facteur d'échelle de l'illustration (1.0 = cover normal).
  /// >1.0 = zoom (plus présent), <1.0 = recule.
  final double imageScale;

  /// Alignement vertical de l'illustration (défaut: bottomCenter).
  /// Pour "descendre" l'image (montrer plus le bas), utiliser un y < 1.0.
  /// Ex: Alignment(0, 0.85) montre plus le bas que bottomCenter (0, 1.0).
  final Alignment imageAlignment;

  /// Largeur relative de l'illustration détourée en thème clair (défaut 0.62).
  final double lightWidthFactor;

  /// Alignement de l'illustration détourée en thème clair (défaut bas-droite).
  final Alignment lightAlign;

  /// Si true, en THÈME CLAIR, l'illustration est affichée PLEIN CADRE
  /// (BoxFit.cover) comme en thème sombre.
  final bool lightFullBleed;

  /// Mise à l'échelle de l'illustration pleine cadre en THÈME CLAIR
  /// (defaut 1.0 = taille native). Utilisée pour « agrandir » une
  /// illustration sans toucher le rendu du thème sombre.
  final double lightScale;

  /// Asset spécifique pour le THÈME CLAIR (sinon l'asset `image` est dérivé
  /// en `kpi_bg_light_N`). Utilisé quand l'asset d'origine a un fond clair
  /// opaque : on fournit une version détourée (fond transparent).
  final String? lightImage;

  /// Clé de module visible (null = toujours visible).
  final String? module;
  const _KpiDef({
    required this.label,
    required this.value,
    this.sub = '',
    this.trendPct,
    this.trendVs = '',
    required this.image,
    required this.badge,
    required this.badgeColor,
    this.imageScale = 1.0,
    this.imageAlignment = Alignment.bottomCenter,
    this.module,
    this.lightWidthFactor = 0.62,
    this.lightAlign = Alignment.bottomRight,
    this.lightFullBleed = false,
    this.lightScale = 1.0,
    this.lightImage,
  });
}

/// Carte KPI maquette : titre blanc · badge d'option en haut à droite ·
/// grande valeur · sous-titre · tendance verte · une seule illustration 3D
/// d'arrière-plan, sans doublon au premier plan.
/// Animations RÉELLES codées : survol → élévation + liseré or lumineux ;
/// pression → léger retrait (feedback immédiat).
class _KpiCard extends StatefulWidget {
  final _KpiDef def;
  final VoidCallback? onTap;
  const _KpiCard({
    super.key,
    required this.def,
    this.onTap,
  });
  @override
  State<_KpiCard> createState() => _KpiCardState();
}

class _KpiCardState extends State<_KpiCard> {
  bool _hover = false;
  bool _press = false;

  _KpiDef get def => widget.def;

  @override
  Widget build(BuildContext context) {
    // Illustration selon le thème :
    // - thème sombre : image plein cadre (socle graphite validé) ;
    // - thème clair : illustration DÉTOURÉE (fond transparent) posée sur le
    //   fond ÉMERAUDE officiel de la carte — plus aucun fond clair.
    final bool kpiDark = dashDark(context);
    final bool fullBleed = kpiDark || def.lightFullBleed;
    final String kpiImg = fullBleed
        ? (kpiDark
            ? def.image
            : (def.lightImage ??
                def.image.replaceFirst('kpi_bg_', 'kpi_bg_light_')))
        : def.image.replaceFirst('kpi_bg_', 'kpi_bg_light_');
    // Sur smartphone, les cartes KPI sont plus petites : on reduit l'ombre
    // (blur/offset) pour eviter qu'elle deborde en dehors de la carte et
    // chevauche l'illustration / les cartes voisines.
    final bool mobile = MediaQuery.of(context).size.width < 980;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTapDown: (_) => setState(() => _press = true),
        onTapCancel: () => setState(() => _press = false),
        onTapUp: (_) => setState(() => _press = false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _press ? 0.97 : (_hover ? 1.015 : 1.0),
          duration: const Duration(milliseconds: 130),
          curve: Curves.easeOut,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                  color: _hover
                      ? const Color(0xFFC9A24B).withValues(alpha: 0.85)
                      : AppColors.goldBorder),
              boxShadow: [
                BoxShadow(
                    color: Colors.black.withValues(alpha: mobile ? 0.18 : 0.30),
                    blurRadius: mobile ? 6 : 10,
                    offset: Offset(0, mobile ? 3 : 5)),
                if (_hover)
                  BoxShadow(
                      color: AppColors.sageGreen.withValues(alpha: 0.16),
                      blurRadius: mobile ? 10 : 18,
                      offset: const Offset(0, 6)),
              ],
              // Le fond 3D est la seule illustration de la carte. Les anciens
              // assets kpi/kpi_N.webp (cartons avec image au premier plan) ne
              // sont volontairement plus composés par-dessus.
              // Thème clair : carte ÉMERAUDE (le vert officiel) ; thème
              // sombre : graphite validé.
              color: kpiDark ? AppColors.graphiteDark : const Color(0xFF0B2A1E),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (!kpiDark)
                  // Fond ÉMERAUDE officiel de la carte (texture MarbleBackground)
                  // sur lequel l'illustration détourée est posée.
                  const Positioned.fill(
                    child: MarbleBackground(dark: false),
                  ),
                if (fullBleed)
                  // Illustration plein cadre (thème sombre validé, ou thème
                  // clair d'un KPI dont l'asset "light" avait un fond clair).
                  // Pour imageScale != 1.0, on utilise Transform.scale SANS
                  // ClipRect parent (AnimatedContainer a déjà Clip.antiAlias).
                  Positioned.fill(
                    child: (kpiDark ? def.imageScale : def.lightScale) != 1.0
                        ? Transform.scale(
                            scale: (kpiDark ? def.imageScale : def.lightScale),
                            alignment: def.imageAlignment,
                            child: Image.asset(
                              kpiImg,
                              fit: BoxFit.cover,
                              alignment: def.imageAlignment,
                              filterQuality: FilterQuality.low,
                            ),
                          )
                        : Image.asset(
                            kpiImg,
                            fit: BoxFit.cover,
                            alignment: def.imageAlignment,
                            filterQuality: FilterQuality.low,
                          ),
                  )
                else
                  // Clair : illustration détourée (fond transparent) posée SUR
                  // la texture émeraude, alignée selon le KPI (centrée pour
                  // clients / fournisseurs, agrandie).
                  Align(
                    alignment: def.lightAlign,
                    child: FractionallySizedBox(
                      widthFactor: def.lightWidthFactor,
                      heightFactor: 1.0,
                      child: Image.asset(
                        kpiImg,
                        fit: BoxFit.contain,
                        alignment: def.lightAlign,
                        filterQuality: FilterQuality.medium,
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 11, 14, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Expanded(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(def.label,
                                maxLines: 1,
                                style: TextStyle(
                                    color: _gold,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.8)),
                          ),
                        ),
                        const SizedBox(width: 6),
                        // Badge icône seul, sans fond coloré décoratif
                        Icon(def.badge,
                            key: ValueKey('kpi-badge-${def.label}'),
                            size: 18,
                            color: def.badgeColor),
                      ]),
                      const SizedBox(height: 6),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(def.value,
                            maxLines: 1,
                            style: TextStyle(
                                color: _gold,
                                fontSize: 20,
                                fontWeight: FontWeight.w900)),
                      ),
                      if (def.sub.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(def.sub,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: _gold.withValues(alpha: 0.85),
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700)),
                      ],
                      if (def.trendPct != null) ...[
                        const SizedBox(height: 3),
                        (() {
                          final t = def.trendPct!;
                          final isPositive = !t.startsWith('-');
                          return Text(t,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  color: isPositive
                                      ? AppColors.success
                                      : AppColors.danger,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w900));
                        })(),
                        Text(def.trendVs,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.70),
                                fontSize: 9.5,
                                fontWeight: FontWeight.w600)),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Or de marque utilisé par les accents dorés du dashboard.
const Color _gold = Color(0xFFD9B45C);

/// ============================================================
/// TOP BAR MOBILE COMPACTE (smartphone + tablette < 1150 px).
///
/// PHARMA+ (logo officiel) · pharmacie · utilisateur connecté ·
/// notifications (badge réel) · menu (drawer « Tous les modules ») ·
/// actions secondaires regroupées (Paramètres / Verrouiller /
/// Déconnexion). Hauteur 56 px : identité lisible sans jamais déborder
/// à 320 px. Les icônes gardent une zone tactile ≥ 44 px.
/// ============================================================
class _MobileTopBar extends StatelessWidget {
  final VoidCallback onMenu;
  final VoidCallback onScan;
  final VoidCallback onNotifications;
  final VoidCallback onSettings;
  final VoidCallback onLock;
  final VoidCallback onLogout;
  final int notificationCount;
  const _MobileTopBar({
    required this.onMenu,
    required this.onScan,
    required this.onNotifications,
    required this.onSettings,
    required this.onLock,
    required this.onLogout,
    this.notificationCount = 0,
  });

  @override
  Widget build(BuildContext context) {
    final user = context.watch<AuthStore>().user;
    final pharmacyName = (user?.pharmacyName?.trim().isNotEmpty ?? false)
        ? user!.pharmacyName!
        : 'PHARMA+';
    final roleLabel = user?.roleName ?? 'Admin';
    final userName = (user?.fullName.trim().isNotEmpty ?? false)
        ? user!.fullName.trim()
        : 'Admin';
    final textColor = MarbleBackground.of(context)?.textColor ?? Colors.white;
    return MarbleBackground(
      dark: dashDark(context),
      child: Container(
        height: 56,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
            color: dashDark(context)
                ? AppColors.surfaceDark
                : Colors.black.withValues(alpha: 0.15),
            border: Border(
                bottom: BorderSide(
                    color: dashDark(context)
                        ? AppColors.dividerDark.withValues(alpha: 0.7)
                        : Colors.white.withValues(alpha: 0.14)))),
        child: Row(children: [
          // Menu (drawer mobile « Tous les modules »).
          InkWell(
            key: const ValueKey('mobile-topbar-menu'),
            onTap: onMenu,
            borderRadius: BorderRadius.circular(10),
            child: const Padding(
              padding: EdgeInsets.all(10),
              child: Icon(Icons.menu_rounded, size: 24, color: _gold),
            ),
          ),
          // Identité PHARMA+ (logo officiel).
          const PharmaPlusLogo(size: 28),
          const SizedBox(width: 8),
          // Pharmacie + utilisateur connecté.
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(pharmacyName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: textColor,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800)),
                Text('$userName · $roleLabel',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: textColor,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700)),
              ],
            ),
          ),
          // Notifications (badge = compteur réel de l'API).
          _TopIcon(
              icon: Icons.notifications_outlined,
              badge: notificationCount > 0 ? '$notificationCount' : null,
              onTap: onNotifications),
          // Synchronisation : INTÉGRÉE à la barre du haut, à droite de la
          // cloche (n'est plus flottante par-dessus l'interface).
          const ConnectionStatusIndicator(
            key: ValueKey('sync-indicator-topbar'),
            position: ConnectionStatusIndicatorPosition.topBar,
            showDetails: false,
            showLabel: false,
            iconSize: 13,
          ),
          // Actions secondaires regroupées (jamais de débordement).
          PopupMenuButton<String>(
            tooltip: 'Plus d\'actions',
            icon: const Icon(Icons.more_vert_rounded, size: 22, color: _gold),
            itemBuilder: (context) => [
              PopupMenuItem(
                value: 'settings',
                onTap: onSettings,
                child: const Row(children: [
                  Icon(Icons.settings_outlined, size: 18, color: _gold),
                  SizedBox(width: 10),
                  Text('Paramètres', style: TextStyle(fontSize: 14)),
                ]),
              ),
              PopupMenuItem(
                value: 'lock',
                onTap: onLock,
                child: const Row(children: [
                  Icon(Icons.lock_open_outlined, size: 18, color: _gold),
                  SizedBox(width: 10),
                  Text('Verrouiller', style: TextStyle(fontSize: 14)),
                ]),
              ),
              PopupMenuItem(
                value: 'logout',
                onTap: onLogout,
                child: const Row(children: [
                  Icon(Icons.logout_rounded, size: 18, color: _gold),
                  SizedBox(width: 10),
                  Text('Déconnexion', style: TextStyle(fontSize: 14)),
                ]),
              ),
            ],
          ),
        ]),
      ),
    );
  }
}

/// ============================================================
/// ACCUEIL MOBILE COMPACT - bienvenue + pharmacie + date.
/// Carte premium (vert profond / champagne, relief subtil) : identité
/// conservée, hauteur maîtrisée pour que les 8 KPI restent visibles
/// dès le premier écran.
/// ============================================================
class _MobileWelcomeHeader extends StatelessWidget {
  final bool isDark;
  const _MobileWelcomeHeader({required this.isDark});

  /// Date du jour en français, construite SANS intl (aucune dépendance
  /// à l'initialisation des symboles de locale - aucune donnée inventée).
  static const _frMonths = <String>[
    'janvier',
    'février',
    'mars',
    'avril',
    'mai',
    'juin',
    'juillet',
    'août',
    'septembre',
    'octobre',
    'novembre',
    'décembre',
  ];
  static const _frDays = <String>[
    'lundi',
    'mardi',
    'mercredi',
    'jeudi',
    'vendredi',
    'samedi',
    'dimanche',
  ];
  String get _date {
    final now = DateTime.now();
    final raw =
        '${_frDays[now.weekday - 1]} ${now.day} ${_frMonths[now.month - 1]} ${now.year}';
    return raw[0].toUpperCase() + raw.substring(1);
  }

  String _greeting() {
    final h = DateTime.now().hour;
    if (h < 12) return 'Bonjour';
    if (h < 18) return 'Bon après-midi';
    return 'Bonsoir';
  }

  @override
  Widget build(BuildContext context) {
    final user = context.watch<AuthStore>().user;
    final pharmacyName = (user?.pharmacyName?.trim().isNotEmpty ?? false)
        ? user!.pharmacyName!
        : 'PHARMA+';
    final firstName = (user?.fullName.trim().isNotEmpty ?? false) &&
            user!.fullName.trim().contains(' ')
        ? user.fullName.trim().split(' ').first
        : (user?.fullName.trim() ?? '');
    return Container(
      key: const ValueKey('mobile-welcome-header'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.goldBorder),
        gradient: isDark
            ? const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFF12241C), Color(0xFF0D1713)],
              )
            : const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFFE9F1EC), Color(0xFFDDE8E1)],
              ),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.25 : 0.08),
              blurRadius: 8,
              offset: const Offset(0, 3)),
        ],
      ),
      child: Row(children: [
        Expanded(
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('${_greeting()}${firstName.isEmpty ? '' : ', $firstName'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: isDark
                            ? Colors.white.withValues(alpha: 0.75)
                            : AppColors.sageGreenInk,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(pharmacyName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: isDark ? _gold : AppColors.champagneInk,
                        fontSize: 17,
                        fontWeight: FontWeight.w900)),
                const SizedBox(height: 2),
                Text(_date,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: isDark
                            ? Colors.white.withValues(alpha: 0.55)
                            : AppColors.inkDarkLight,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600)),
              ]),
        ),
        const SizedBox(width: 10),
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isDark
                  ? AppColors.graphiteDark
                  : AppColors.sageGreen.withValues(alpha: 0.30),
              border: Border.all(
                  color: isDark
                      ? AppColors.champagne.withValues(alpha: 0.55)
                      : AppColors.sageGreenDark.withValues(alpha: 0.55))),
          child: const Icon(Icons.local_pharmacy_rounded,
              size: 24, color: AppColors.champagne),
        ),
      ]),
    );
  }
}

/// ============================================================
/// SIDEBAR — logo croix+feuille · PHARMA+ blanc · 13 modules ·
/// carte Admin · Se déconnecter · horloge + date (maquette).
///
/// NAVIGATION DYNAMIQUE (phase 30) : les entrées sont filtrées
/// selon les permissions de l'utilisateur connecté. Cacher un
/// bouton ne suffit pas : le backend refuse aussi la requête
/// (enforcePathPermission, matrice ROUTE_MODULE).
/// ============================================================
class _TopBar extends StatelessWidget {
  final VoidCallback? onMenu;

  /// Bouton « réduire/ouvrir la sidebar » (desktop) : icône dynamique
  /// chevron_left / chevron_right selon l'état actuel.
  final bool collapsed;
  final VoidCallback? onToggleSidebar;
  final VoidCallback onScan;
  final VoidCallback onNotifications;
  final VoidCallback onSettings;
  final VoidCallback onLock;
  final VoidCallback onLogout;
  final int notificationCount;
  const _TopBar({
    this.onMenu,
    this.collapsed = false,
    this.onToggleSidebar,
    required this.onScan,
    required this.onNotifications,
    required this.onSettings,
    required this.onLock,
    required this.onLogout,
    this.notificationCount = 0,
  });

  @override
  Widget build(BuildContext context) {
    final user = context.watch<AuthStore>().user;
    final pharmacyName = (user?.pharmacyName?.trim().isNotEmpty ?? false)
        ? user!.pharmacyName!
        : 'PHARMA+';
    final roleLabel = user?.roleName ?? 'Admin';
    final userName = (user?.fullName.trim().isNotEmpty ?? false)
        ? user!.fullName.trim()
        : pharmacyName;
    final narrow = MediaQuery.sizeOf(context).width < 700;
    final isDark = dashDarkUi(context);
    final textColor = MarbleBackground.of(context)?.textColor ?? Colors.white;
    return MarbleBackground(
      dark: dashDark(context),
      child: Container(
        height: 62,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
            color: dashDark(context)
                ? AppColors.surfaceDark
                : Colors.black.withValues(alpha: 0.15),
            border: Border(
                bottom: BorderSide(
                    color: dashDark(context)
                        ? AppColors.dividerDark.withValues(alpha: 0.7)
                        : Colors.white.withValues(alpha: 0.14)))),
        child: Row(children: [
          // ☰ — menu rétractable sur tablette/mobile (masqué sur desktop).
          if (onMenu != null) ...[
            InkWell(
              onTap: onMenu,
              borderRadius: BorderRadius.circular(10),
              child: const Padding(
                padding: EdgeInsets.all(8),
                child: Icon(Icons.menu, size: 26, color: _gold),
              ),
            ),
            const SizedBox(width: 8),
          ],
          // ← / → — réduire ou rouvrir la sidebar (desktop) : le dashboard
          // et le POS récupèrent l'espace libéré en temps réel.
          if (onToggleSidebar != null) ...[
            Tooltip(
              message: collapsed ? 'Ouvrir le menu' : 'Réduire le menu',
              waitDuration: const Duration(milliseconds: 350),
              child: InkWell(
                onTap: onToggleSidebar,
                borderRadius: BorderRadius.circular(10),
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Icon(
                      collapsed
                          ? Icons.chevron_right_rounded
                          : Icons.chevron_left_rounded,
                      size: 26,
                      color: _gold),
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
          // Identité PHARMA+ (logo officiel) à gauche du header.
          const PharmaPlusLogo(size: 34),
          const SizedBox(width: 12),
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: GlobalSearchField(onScan: onScan),
            ),
          ),
          const SizedBox(width: 16),
          if (narrow)
            Tooltip(
                message: '$userName · $roleLabel',
                child: Container(
                    width: 36,
                    height: 36,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppColors.primaryLight,
                      shape: BoxShape.circle,
                      border: Border.all(color: AppColors.goldBorderStrong),
                    ),
                    child: Text(
                        userName.isEmpty
                            ? '?'
                            : userName.characters.first.toUpperCase(),
                        style: TextStyle(
                          color: MarbleBackground.of(context)?.textColor ??
                              Colors.white,
                          fontWeight: FontWeight.w900,
                        ))))
          else
            Flexible(
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                decoration: BoxDecoration(
                    color: dashDarkUi(context)
                        ? Colors.white.withValues(alpha: 0.03)
                        : AppColors.sageGreen.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                        color: dashDarkUi(context)
                            ? Colors.white.withValues(alpha: 0.10)
                            : AppColors.sageGreenDark.withValues(alpha: 0.35))),
                child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        Flexible(
                          child: Text(pharmacyName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  color: textColor,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800)),
                        ),
                        const SizedBox(width: 4),
                        Icon(Icons.keyboard_arrow_down,
                            size: 18, color: textColor),
                      ]),
                      Text('$userName · $roleLabel',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: isDark
                                  ? AppColors.emeraldLight
                                  : AppColors.sageGreenInk,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700)),
                    ]),
              ),
            ),
          const SizedBox(width: 14),
          // Actions utilisateur : responsive — sur très petit écran, on regroupe
          // dans un PopupMenu pour éviter tout débordement.
          // La largeur est lue sur MediaQuery : dans une Row, un LayoutBuilder
          // reçoit une contrainte NON BORNÉE (infini) et ne détectait donc
          // jamais l'écran étroit.
          Builder(
            builder: (context) {
              final isVeryNarrow = MediaQuery.sizeOf(context).width < 420;
              final actions = <Widget>[
                _TopIcon(
                    icon: Icons.notifications_outlined,
                    badge: notificationCount > 0 ? '$notificationCount' : null,
                    onTap: onNotifications),
                // Synchronisation : à droite de la cloche, intégrée à la
                // barre du haut (pastille icône seule, jamais débordante).
                const ConnectionStatusIndicator(
                  key: ValueKey('sync-indicator-topbar'),
                  position: ConnectionStatusIndicatorPosition.topBar,
                  showDetails: false,
                  showLabel: false,
                  iconSize: 13,
                ),
                const SizedBox(width: 8),
                _TopIcon(icon: Icons.settings_outlined, onTap: onSettings),
                const SizedBox(width: 8),
                _TopIcon(icon: Icons.lock_open_outlined, onTap: onLock),
              ];
              if (isVeryNarrow) {
                return Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Synchronisation : première icône de la rangée étroite,
                    // à droite de la cloche repliée dans le menu « plus ».
                    const ConnectionStatusIndicator(
                      key: ValueKey('sync-indicator-topbar'),
                      position: ConnectionStatusIndicatorPosition.topBar,
                      showDetails: false,
                      showLabel: false,
                      iconSize: 13,
                    ),
                    const SizedBox(width: 8),
                    _TopIcon(icon: Icons.lock_open_outlined, onTap: onLock),
                    const SizedBox(width: 8),
                    PopupMenuButton<String>(
                      tooltip: 'Plus d\'actions',
                      icon: const Icon(Icons.more_vert, size: 22, color: _gold),
                      itemBuilder: (context) => [
                        PopupMenuItem(
                          value: 'notifications',
                          onTap: onNotifications,
                          child: Row(children: [
                            const Icon(Icons.notifications_outlined,
                                size: 18, color: _gold),
                            const SizedBox(width: 10),
                            const Text('Notifications',
                                style: TextStyle(fontSize: 14)),
                            if (notificationCount > 0) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 1),
                                decoration: const BoxDecoration(
                                  color: AppColors.danger,
                                  borderRadius:
                                      BorderRadius.all(Radius.circular(9)),
                                ),
                                child: Text('$notificationCount',
                                    style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 10,
                                        fontWeight: FontWeight.w900)),
                              ),
                            ],
                          ]),
                        ),
                        PopupMenuItem(
                          value: 'settings',
                          onTap: onSettings,
                          // ignore: prefer_const_constructors, prefer_const_literals_to_create_immutables
                          child: Row(children: [
                            const Icon(Icons.settings_outlined,
                                size: 18, color: _gold),
                            const SizedBox(width: 10),
                            const Text('Paramètres',
                                style: TextStyle(fontSize: 14)),
                          ]),
                        ),
                      ],
                    ),
                  ],
                );
              }
              return Row(mainAxisSize: MainAxisSize.min, children: actions);
            },
          ),
        ]),
      ),
    );
  }
}

class _TopIcon extends StatelessWidget {
  final IconData icon;
  final String? badge;
  final VoidCallback? onTap;
  const _TopIcon({required this.icon, this.badge, this.onTap});
  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.all(7),
        child: Stack(clipBehavior: Clip.none, children: [
          Icon(icon, size: 22, color: _gold),
          if (badge != null)
            Positioned(
              right: -5,
              top: -4,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 4.5, vertical: 1.5),
                decoration: BoxDecoration(
                    color: AppColors.danger,
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(
                        color: dashDarkUi(context)
                            ? AppColors.surfaceDark
                            : AppColors.silver,
                        width: 1.5)),
                child: Text(badge!,
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 9,
                        fontWeight: FontWeight.w900)),
              ),
            ),
        ]),
      ),
    );
  }
}

/// ============================================================
/// PANNEAU SOMBRE (cadre or, titre) + ALERTES STOCK
/// ============================================================
class _DarkPanel extends StatelessWidget {
  final String title;
  final IconData icon;
  final Color iconColor;
  final Widget child;
  const _DarkPanel({
    required this.title,
    required this.icon,
    required this.iconColor,
    required this.child,
  });
  @override
  Widget build(BuildContext context) {
    final isDark = dashDarkUi(context);
    final textColor = MarbleBackground.of(context)?.textColor ?? Colors.white;
    return MarbleBackground(
      dark: dashDark(context),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: dashDark(context)
                ? AppColors.graphite.withValues(alpha: 0.72)
                : Colors.black.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
                color: dashDark(context)
                    ? AppColors.goldBorder
                    : AppColors.goldBorder.withValues(alpha: 0.55)),
            boxShadow: [
              BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.30 : 0.08),
                  blurRadius: 8,
                  offset: const Offset(0, 4)),
            ]),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(children: [
                Icon(icon, size: 17, color: iconColor),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                        color: textColor,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.6),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ]),
              const SizedBox(height: 10),
              child,
            ]),
      ),
    );
  }
}

class _AlertsStockPanel extends StatelessWidget {
  final int lowStock;
  final int expiring;
  final List<Map<String, dynamic>> lowStockRows;
  final List<Map<String, dynamic>> expiringRows;
  final List<Map<String, dynamic>> expiredRows;
  final VoidCallback onViewAll;
  final bool compact;
  const _AlertsStockPanel(
      {required this.lowStock,
      required this.expiring,
      required this.lowStockRows,
      required this.expiringRows,
      required this.expiredRows,
      required this.onViewAll,
      this.compact = false});

  /// Construit les lignes RÉELLES à partir de /stock/alerts :
  /// produits en stock faible, péremptions proches, produits expirés.
  /// Chaque ligne transporte les champs photo bruts (normalisés ensuite par
  /// [MedicationImage] : photo exacte vérifiée ou visuel neutre).
  List<_AlertItem> _buildRows() {
    String d(dynamic v) => '$v';
    final rows = <_AlertItem>[
      for (final m in lowStockRows.take(3))
        _AlertItem(
          name: d(m['name']),
          detail:
              'Stock faible (${_fmtQty(m['available'] ?? m['current_stock'])} / seuil ${_fmtQty(m['reorder_level'])})',
          color: AppColors.champagne,
          icon: Icons.priority_high_rounded,
          photoUrl: m['photo_url'],
          imageStatus: m['image_status'],
        ),
      for (final m in expiringRows.take(2))
        _AlertItem(
          name: d(m['name']),
          detail: 'Expire le ${_fmtDate(m['expiry_date'])}',
          color: AppColors.champagne,
          icon: Icons.hourglass_bottom_rounded,
          photoUrl: m['photo_url'],
          imageStatus: m['image_status'],
        ),
      for (final m in expiredRows.take(2))
        _AlertItem(
          name: d(m['name']),
          detail: 'Produit expiré',
          color: AppColors.danger,
          icon: Icons.close_rounded,
          photoUrl: m['photo_url'],
          imageStatus: m['image_status'],
        ),
    ];
    return rows.take(5).toList();
  }

  static String _fmtQty(dynamic v) {
    final n = num.tryParse('$v') ?? 0;
    return n == n.roundToDouble() ? '${n.round()}' : n.toStringAsFixed(1);
  }

  static String _fmtDate(dynamic v) {
    final dt = DateTime.tryParse('$v');
    if (dt == null) return '?';
    return '${dt.day.toString().padLeft(2, '0')}/${dt.month.toString().padLeft(2, '0')}/${dt.year}';
  }

  @override
  Widget build(BuildContext context) {
    final rows = _buildRows();
    return _DarkPanel(
      title: 'ALERTES STOCK',
      icon: Icons.notifications_active_outlined,
      iconColor: AppColors.champagne,
      child: Column(children: [
        if (rows.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(vertical: compact ? 14 : 22),
            child: Column(children: [
              Icon(Icons.verified_rounded,
                  size: 26,
                  color: dashDarkUi(context)
                      ? AppColors.sageGreen
                      : AppColors.sageGreenInk),
              const SizedBox(height: 6),
              Text('Aucune alerte — stock et péremptions sains',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: dashDarkUi(context)
                          ? Colors.white.withValues(alpha: 0.45)
                          : AppColors.inkDarkLight,
                      fontSize: 11)),
            ]),
          )
        else
          for (var i = 0; i < rows.length; i++) ...[
            _AlertRow(
                name: rows[i].name,
                detail: rows[i].detail,
                color: rows[i].color,
                icon: rows[i].icon,
                photoUrl: rows[i].photoUrl,
                imageStatus: rows[i].imageStatus,
                compact: compact),
            if (i < rows.length - 1) SizedBox(height: compact ? 5 : 7),
          ],
        SizedBox(height: compact ? 9 : 12),
        SizedBox(
          width: double.infinity,
          height: 44,
          child: OutlinedButton(
            onPressed: onViewAll,
            style: OutlinedButton.styleFrom(
              foregroundColor:
                  dashDarkUi(context) ? Colors.white : AppColors.sageGreenInk,
              backgroundColor: dashDarkUi(context)
                  ? AppColors.graphiteDark
                  : AppColors.sageGreen.withValues(alpha: 0.45),
              side: BorderSide(
                  color: dashDarkUi(context)
                      ? AppColors.goldBorderStrong
                      : AppColors.sageGreenDark.withValues(alpha: 0.55)),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            child: Text('Voir toutes',
                style: TextStyle(
                    color: dashDarkUi(context)
                        ? Colors.white
                        : AppColors.sageGreenInk,
                    fontWeight: FontWeight.w700)),
          ),
        ),
      ]),
    );
  }
}

/// Ligne d'alerte réelle avec sa source (photo + statut bruts d'API).
class _AlertItem {
  final String name;
  final String detail;
  final Color color;
  final IconData icon;
  final Object? photoUrl;
  final Object? imageStatus;
  const _AlertItem({
    required this.name,
    required this.detail,
    required this.color,
    required this.icon,
    this.photoUrl,
    this.imageStatus,
  });
}

class _AlertRow extends StatelessWidget {
  final String name;
  final String detail;
  final Color color;
  final IconData icon;
  final Object? photoUrl;
  final Object? imageStatus;
  final bool compact;
  const _AlertRow(
      {required this.name,
      required this.detail,
      required this.color,
      required this.icon,
      this.photoUrl,
      this.imageStatus,
      this.compact = false});
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 10, vertical: compact ? 4 : 5),
      decoration: BoxDecoration(
          color: dashPanel(context),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
              color: dashDarkUi(context)
                  ? Colors.white.withValues(alpha: 0.07)
                  : AppColors.sageGreenDark.withValues(alpha: 0.25))),
      child: Row(children: [
        // Vignette KPI compacte 40 x 40 : photo exacte vérifiée ou visuel
        // neutre « Photo non disponible » (règle photo exacte respectée).
        MedicationImage(
          variant: MedicationImageVariant.kpi,
          photoUrl: photoUrl,
          imageStatus: imageStatus,
          semanticLabel: name,
          name: name,
          dosage: detail,
        ),
        const SizedBox(width: 10),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    color:
                        MarbleBackground.of(context)?.textColor ?? Colors.white,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700)),
            const SizedBox(height: 1),
            Row(children: [
              Container(
                width: 15,
                height: 15,
                decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: color, width: 1.2)),
                child: Icon(icon, size: 9, color: color),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: dashDarkUi(context)
                            ? color
                            : Color.lerp(color, Colors.black, 0.35)!,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600)),
              ),
            ]),
          ]),
        ),
      ]),
    );
  }
}

/// ============================================================
/// PLAN 3D DE LA PHARMACIE — scène isométrique (maquette) :
/// murs sombres, rayonnages bois, gondoles, caisse liseré or,
/// plantes, étiquettes de rayons, contrôles et légende A-E.
/// Boutons RÉELS : rotation et zoom s'appliquent à la scène
/// affichée ; « Vue 3D » / plein écran ouvrent la page complète.
/// ============================================================
class _Plan3DPanel extends StatefulWidget {
  final VoidCallback onOpen;
  final bool compact;

  /// Smartphones (< 600 dp shortestSide) : scène un peu plus haute pour
  /// rester lisible ; la page Plan 3D complète reste accessible (Vue 3D /
  /// Plein écran) pour la consultation agrandie.
  final bool phone;
  const _Plan3DPanel(
      {required this.onOpen, this.compact = false, this.phone = false});
  @override
  State<_Plan3DPanel> createState() => _Plan3DPanelState();
}

class _Plan3DPanelState extends State<_Plan3DPanel> {
  static const _legend = <(String, String)>[
    ('M', 'Médicaments'),
    ('O', 'Ordonnances'),
    ('S', 'Stock'),
    ('C', 'Caisse'),
  ];
  bool _auto = false;
  double _zoom = 1.0;

  void _zoomBy(double f) => setState(() => _zoom = (_zoom * f).clamp(0.5, 3.0));

  @override
  Widget build(BuildContext context) {
    final compact = widget.compact;
    return _DarkPanel(
      title: 'PLAN 3D DE LA PHARMACIE',
      icon: Icons.view_in_ar_outlined,
      iconColor: AppColors.emerald,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SizedBox(
          // Hauteur adaptative : écrans bas => scène réduite mais complète
          // (le bas du dashboard reste entièrement visible, rien n'est masqué).
          // Smartphone : 176 px - la scène reste entière (aucun recadrage
          // coupant l'information) et l'agrandissement reste disponible.
          height: widget.phone ? 176.0 : (compact ? 152.0 : 236.0),
          child: Row(children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  decoration: BoxDecoration(
                      gradient: dashDarkUi(context)
                          ? const LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [Color(0xFF0D1713), Color(0xFF080E0C)])
                          : const LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [Color(0xFFF6F7F8), Color(0xFFE7EAEC)]),
                      border: Border.all(
                          color: dashDarkUi(context)
                              ? AppColors.dividerDark.withValues(alpha: 0.9)
                              : AppColors.inkDark.withValues(alpha: 0.10))),
                  // MÊME modèle 3D que la page "Plan 3D" (PlanPainter +
                  // mêmes zones) : aperçu du plan complet, pas un modèle
                  // différent. Tap = ouverture de la page Plan 3D.
                  child: Plan3DPreview(
                    onZoneTap: (_) => widget.onOpen(),
                    zoom: _zoom,
                    autoRotate: _auto,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 7),
            // Colonne de boutons de la maquette : Vue 3D · Tourner ·
            // + · − · plein écran (le plein écran réutilise la page).
            // La hauteur réellement disponible décide du mode : sur un
            // panneau bas (smartphone paysage, écran 915 px), cinq boutons
            // de 40 px ne tiennent pas → mode compact 24 px.
            LayoutBuilder(builder: (context, rail) {
              final tight = !rail.maxHeight.isFinite || rail.maxHeight < 220;
              final compactRail = compact || tight;
              return Column(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  _planBtn(Icons.view_in_ar_rounded, 'Vue 3D', widget.onOpen,
                      compact: compactRail, labeled: !compactRail),
                  _planBtn(Icons.rotate_right_rounded, 'Tourner',
                      () => setState(() => _auto = !_auto),
                      compact: compactRail,
                      labeled: !compactRail,
                      active: _auto),
                  _planBtn(Icons.add_rounded, 'Zoom +', () => _zoomBy(1.15),
                      compact: compactRail),
                  _planBtn(
                      Icons.remove_rounded, 'Zoom -', () => _zoomBy(1 / 1.15),
                      compact: compactRail),
                  _planBtn(Icons.open_in_full_rounded, 'Plein écran',
                      () => openPlanFullScreen(context, zoom: _zoom),
                      compact: compactRail),
                ],
              );
            }),
          ]),
        ),
        const SizedBox(height: 9),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            for (final (letter, name) in _legend) _LegendItem(letter, name),
          ]),
        ),
      ]),
    );
  }

  /// Bouton du rail droite : icône blanche ( + libellé sur écran normal ),
  /// verrou vert actif pour « Tourner », clic immédiat.
  Widget _planBtn(IconData icon, String tip, VoidCallback onTap,
      {required bool compact, bool labeled = false, bool active = false}) {
    return Tooltip(
      message: tip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          // Container (et non AnimatedContainer) : animer la hauteur entre le
          // mode compact (24 px) et le mode libellé (40 px) provoquait un
          // débordement transitoire du libellé pendant les 150 ms de
          // transition (rotation / redimensionnement). La taille est donc
          // appliquée immédiatement.
          child: Container(
            width: compact ? 24 : 40,
            height: compact ? 24 : 40,
            decoration: BoxDecoration(
              color: active
                  ? (dashDarkUi(context)
                      ? AppColors.pharmaGreen.withValues(alpha: 0.20)
                      : AppColors.sageGreen.withValues(alpha: 0.45))
                  : dashPanel(context),
              borderRadius: BorderRadius.circular(compact ? 8 : 10),
              border: Border.all(
                  color: active
                      ? (dashDarkUi(context)
                          ? AppColors.pharmaGreen.withValues(alpha: 0.75)
                          : AppColors.sageGreenDark.withValues(alpha: 0.75))
                      : (dashDarkUi(context)
                          ? Colors.white.withValues(alpha: 0.16)
                          : AppColors.sageGreenDark.withValues(alpha: 0.30))),
            ),
            child: labeled
                ? Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(icon,
                          size: 15,
                          color: active
                              ? (dashDarkUi(context)
                                  ? AppColors.pharmaGreen
                                  : AppColors.sageGreenInk)
                              : dashText(context)),
                      const SizedBox(height: 1),
                      Text(tip,
                          style: TextStyle(
                              color: active
                                  ? (dashDarkUi(context)
                                      ? AppColors.pharmaGreen
                                      : AppColors.sageGreenInk)
                                  : dashTextSoft(context),
                              fontSize: 8,
                              fontWeight: FontWeight.w700)),
                    ],
                  )
                : Icon(icon,
                    size: compact ? 14 : 17,
                    color: active
                        ? (dashDarkUi(context)
                            ? AppColors.pharmaGreen
                            : AppColors.sageGreenInk)
                        : dashText(context)),
          ),
        ),
      ),
    );
  }
}

class _LegendItem extends StatelessWidget {
  final String letter;
  final String name;
  const _LegendItem(this.letter, this.name);
  @override
  Widget build(BuildContext context) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
            width: 16,
            height: 16,
            decoration: const BoxDecoration(
                color: AppColors.pharmaGreen, shape: BoxShape.circle),
            child: Center(
                child: Text(letter,
                    style: const TextStyle(
                        color: Colors.black,
                        fontSize: 8.5,
                        fontWeight: FontWeight.w900)))),
        const SizedBox(width: 4),
        Text(name,
            style:
                const TextStyle(color: AppColors.textSecondary, fontSize: 10)),
      ]);
}

/// ============================================================
/// ANALYTIQUE - graphiques compacts, 3D et alimentés uniquement par l'API.
/// ============================================================

/// Disposition des 2 graphiques :
/// - [scroll] : ligne horizontale défilable (desktop étroit, inchangé) ;
/// - [stacked] : empilés pleine largeur (smartphone, pas de scroll H) ;
/// - [sideBySide] : côte à côte extensibles (tablette).
enum _AnalyticsLayout { scroll, stacked, sideBySide }

class _AnalyticsSection extends StatelessWidget {
  final double revenueToday;
  final double revenueMonth;
  final double profitMonth;
  final int expiring;
  final int expired;
  final int lowStock;
  final bool compact;
  final _AnalyticsLayout layout;
  const _AnalyticsSection({
    required this.revenueToday,
    required this.revenueMonth,
    required this.profitMonth,
    required this.expiring,
    required this.expired,
    required this.lowStock,
    this.compact = false,
    this.layout = _AnalyticsLayout.scroll,
  });

  @override
  Widget build(BuildContext context) {
    return _DarkPanel(
      title: 'ANALYTIQUE',
      icon: Icons.bar_chart_rounded,
      iconColor: AppColors.chart,
      child: _AnalyticsTiles(
        revenueToday: revenueToday,
        revenueMonth: revenueMonth,
        profitMonth: profitMonth,
        expiring: expiring,
        expired: expired,
        lowStock: lowStock,
        compact: compact,
        layout: layout,
      ),
    );
  }
}

class _AnalyticsTiles extends StatelessWidget {
  final double revenueToday;
  final double revenueMonth;
  final double profitMonth;
  final int expiring;
  final int expired;
  final int lowStock;
  final bool compact;
  final _AnalyticsLayout layout;
  const _AnalyticsTiles({
    required this.revenueToday,
    required this.revenueMonth,
    required this.profitMonth,
    required this.expiring,
    required this.expired,
    required this.lowStock,
    this.compact = false,
    this.layout = _AnalyticsLayout.scroll,
  });

  @override
  Widget build(BuildContext context) {
    final charts = [
      _AnalyticsChartCard(
        title: 'Ventes & bénéfice',
        legend: 'Valeurs réelles',
        painter: _AnalyticsBarsPainter(
          values: [revenueToday, revenueMonth, profitMonth],
          colors: dashDarkUi(context)
              ? const [AppColors.emerald, AppColors.chart, AppColors.gold]
              : const [
                  AppColors.sageGreenInk,
                  Color(0xFF2E7EA6),
                  Color(0xFF9A7A30)
                ],
          labels: const ['Jour', 'Mois', 'Bénéfice'],
          valueColor: dashText(context),
          valueLabels: [
            Fmt.money(revenueToday),
            Fmt.money(revenueMonth),
            Fmt.money(profitMonth),
          ],
        ),
      ),
      _AnalyticsChartCard(
        title: 'Alertes stock',
        legend: 'Chaque valeur est réelle',
        painter: _AnalyticsDonutPainter(
          values: [
            lowStock.toDouble(),
            expiring.toDouble(),
            expired.toDouble()
          ],
          colors: const [AppColors.gold, AppColors.warning, AppColors.danger],
          labelColor:
              dashDarkUi(context) ? Colors.white70 : AppColors.inkDarkLight,
          valueColor: dashText(context),
        ),
      ),
    ];
    // Smartphones : graphiques EMPILÉS pleine largeur - chaque graphique
    // reste entier, lisible, sans défilement horizontal.
    if (layout == _AnalyticsLayout.stacked) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(height: 192, child: charts[0]),
          const SizedBox(height: 10),
          SizedBox(height: 192, child: charts[1]),
        ],
      );
    }
    // Tablettes : côte à côte extensible, graphiques jamais écrasés.
    if (layout == _AnalyticsLayout.sideBySide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: SizedBox(height: 200, child: charts[0])),
          const SizedBox(width: 10),
          Expanded(child: SizedBox(height: 200, child: charts[1])),
        ],
      );
    }
    // Desktop (inchangé) : une seule ligne défilable horizontalement afin
    // de ne jamais écraser les graphiques.
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      physics: const ClampingScrollPhysics(),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < charts.length; i++) ...[
            SizedBox(width: compact ? 286 : 350, child: charts[i]),
            if (i != charts.length - 1) const SizedBox(width: 10),
          ],
        ],
      ),
    );
  }
}

class _AnalyticsChartCard extends StatelessWidget {
  final String title;
  final String legend;
  final CustomPainter painter;

  const _AnalyticsChartCard({
    required this.title,
    required this.legend,
    required this.painter,
  });

  @override
  Widget build(BuildContext context) => Tooltip(
        message: legend,
        child: Semantics(
          label: '$title — $legend',
          child: Container(
            // Hauteur portée à 192 : les valeurs passent de 8-9 px à
            // 11-13 px pour rester lisibles sans microscope.
            height: 192,
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
            decoration: BoxDecoration(
              color: dashPanel(context),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                  color: dashDarkUi(context)
                      ? Colors.white.withValues(alpha: 0.07)
                      : AppColors.sageGreenDark.withValues(alpha: 0.25)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: TextStyle(
                        color: MarbleBackground.of(context)?.textColor ??
                            Colors.white,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800)),
                const SizedBox(height: 2),
                Text(legend,
                    style: TextStyle(
                        color: dashDarkUi(context)
                            ? AppColors.textTertiary
                            : AppColors.inkDarkLight,
                        fontSize: 10.5)),
                const SizedBox(height: 4),
                Expanded(
                    child: CustomPaint(
                        painter: painter, child: const SizedBox.expand())),
              ],
            ),
          ),
        ),
      );
}

class _AnalyticsBarsPainter extends CustomPainter {
  final List<double> values;
  final List<Color> colors;
  final List<String> labels;
  final List<String> valueLabels;
  final Color valueColor;

  const _AnalyticsBarsPainter({
    required this.values,
    required this.colors,
    required this.labels,
    required this.valueLabels,
    this.valueColor = Colors.white,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final maxValue = values.fold<double>(0, (m, v) => v > m ? v : m);
    final usable = maxValue <= 0 ? 1.0 : maxValue;
    // Profondeur 3D : face latérale + face supérieure en perspective.
    final depth = math.min(9.0, size.width * .03);
    final base = size.height - 20;
    final slot = size.width / values.length;
    for (var i = 0; i < values.length; i++) {
      // 6 px minimum : une valeur à 0 garde un volume 3D visible.
      final height =
          ((values[i] / usable) * (size.height - 44)).clamp(6.0, 999.0);
      final left = i * slot + slot * .20;
      final width = slot * .44;
      final top = base - height;
      final color = colors[i];
      final side = Color.lerp(color, Colors.black, .40)!;
      final topFace = Color.lerp(color, Colors.white, .34)!;
      // Ombre flottante sous la tour (socle 3D).
      canvas.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromLTWH(left + 4, top + 5, width, height),
              const Radius.circular(4)),
          Paint()..color = color.withValues(alpha: .16));
      // Face latérale (droite, sombre) — perspective oblique.
      final sidePath = Path()
        ..moveTo(left + width, top)
        ..lineTo(left + width + depth, top - depth)
        ..lineTo(left + width + depth, base - depth)
        ..lineTo(left + width, base)
        ..close();
      canvas.drawPath(sidePath, Paint()..color = side);
      // Face supérieure (claire) — sommet éclairé.
      final topPath = Path()
        ..moveTo(left, top)
        ..lineTo(left + depth, top - depth)
        ..lineTo(left + width + depth, top - depth)
        ..lineTo(left + width, top)
        ..close();
      canvas.drawPath(topPath, Paint()..color = topFace);
      // Face avant : dégradé vertical de la couleur principale.
      canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(left, top, width, height),
              const Radius.circular(3)),
          Paint()
            ..shader = ui.Gradient.linear(
                Offset(left, top),
                Offset(left + width, top + height),
                [color, color.withValues(alpha: .74)]));
      // Valeur au-dessus : police adaptative (13 → 9) pour rester lisible
      // sans dépasser l'emplacement.
      var fontSize = 13.0;
      TextPainter value;
      do {
        value = TextPainter(
          text: TextSpan(
              text: valueLabels[i],
              style: TextStyle(
                  color: valueColor,
                  fontSize: fontSize,
                  fontWeight: FontWeight.w800)),
          textDirection: TextDirection.ltr,
          maxLines: 2,
        )..layout(maxWidth: slot * .94);
        if (value.width <= slot * .94) break;
        fontSize -= 1;
      } while (fontSize > 9);
      value.paint(
          canvas,
          Offset(i * slot + (slot - value.width) / 2,
              math.max(0, top - depth - value.height - 2)));
      final text = TextPainter(
        text: TextSpan(
            text: labels[i],
            style:
                const TextStyle(color: AppColors.textTertiary, fontSize: 11)),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: slot);
      text.paint(canvas, Offset(i * slot + (slot - text.width) / 2, base + 4));
    }
  }

  @override
  bool shouldRepaint(covariant _AnalyticsBarsPainter oldDelegate) =>
      oldDelegate.values != values;
}

class _AnalyticsDonutPainter extends CustomPainter {
  final List<double> values;
  final List<Color> colors;
  final Color labelColor;
  final Color valueColor;

  const _AnalyticsDonutPainter({
    required this.values,
    required this.colors,
    this.labelColor = Colors.white70,
    this.valueColor = Colors.white,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final total = values.fold<double>(0, (sum, value) => sum + value);
    // Anneau incliné en perspective (écrasé verticalement) avec épaisseur :
    // 7 couches sombres empilées sous la face supérieure = effet 3D.
    final cx = size.width * .27;
    final cy = size.height * .46;
    final radius = size.height * .36;
    const tilt = .60;
    const layers = 7;
    for (var l = layers; l >= 0; l--) {
      canvas.save();
      canvas.translate(cx, cy + l * 1.5);
      canvas.scale(1, tilt);
      final circle = Rect.fromCircle(center: Offset.zero, radius: radius);
      // Fond de l'anneau (piste).
      canvas.drawArc(
          circle,
          0,
          math.pi * 2,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 13
            ..color = Colors.white.withValues(alpha: .07 - l * .008));
      if (total > 0) {
        var start = -1.5708;
        for (var i = 0; i < values.length; i++) {
          final sweep = (values[i] / total * math.pi * 2) - .06;
          if (sweep <= 0) {
            start += values[i] / total * math.pi * 2;
            continue;
          }
          canvas.drawArc(
              circle,
              start,
              sweep,
              false,
              Paint()
                ..style = PaintingStyle.stroke
                ..strokeWidth = 13
                ..color =
                    Color.lerp(colors[i], Colors.black, (l / layers) * .55)!);
          start += sweep + .06;
        }
      }
      canvas.restore();
    }
    // Légende : libellé 11 px + valeur en GRAS 12.5 px (lisible).
    const labels = ['Faible', 'Bientôt', 'Périmés'];
    for (var i = 0; i < labels.length; i++) {
      final y = 14.0 + i * 25;
      canvas.drawCircle(
          Offset(size.width * .56, y + 7), 4.5, Paint()..color = colors[i]);
      final text = TextPainter(
        text: TextSpan(children: [
          TextSpan(
              text: '${labels[i]} ',
              style: TextStyle(color: labelColor, fontSize: 11)),
          TextSpan(
              text: '${values[i].round()}',
              style: TextStyle(
                  color: valueColor,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800)),
        ]),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: size.width * .40);
      text.paint(canvas, Offset(size.width * .56 + 10, y));
    }
  }

  @override
  bool shouldRepaint(covariant _AnalyticsDonutPainter oldDelegate) =>
      oldDelegate.values != values;
}

/// ============================================================
/// POINT DE VENTE (colonne droite) — délègue au VRAI mini-POS
/// (`pos_panel.dart`) : recherche API réelle, panier, remise,
/// totaux centralisés, suspendre/reprendre, paiement → POS.
/// ============================================================
class _PosPanel extends StatelessWidget {
  final VoidCallback onCheckout;

  /// Panier encaissé transféré au POS complet : la vente y est réellement
  /// enregistrée avec [payment] (aucune seconde saisie).
  final void Function(List<CartLine> lines, double discount, bool isPercent,
      PaymentResult payment, String? customerId)? onPrefilled;
  final bool compact;
  const _PosPanel(
      {required this.onCheckout, this.onPrefilled, this.compact = false});

  @override
  Widget build(BuildContext context) => PosPanel(
        onCheckout: onCheckout,
        onPrefilled: onPrefilled,
        compact: compact,
      );
}
