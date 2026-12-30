/// ============================================================
/// RÉAPPROVISIONNEMENT INTELLIGENT — Moteur IA déterministe
/// Basé sur les algorithmes du backend (ai_reorder_plan, ai_insights)
/// ============================================================
library;


import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/l10n/strings.dart';
import '../../core/services/api_client.dart';
import '../../core/services/api_list.dart';
import '../../core/services/auth_store.dart';
import '../../core/theme/design_tokens.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/glass_card.dart';
import '../../core/widgets/shared.dart';
import '../purchases/reorder_draft_dialog.dart';
import '../shell/shell_nav.dart';

/// Filtres appliqués au plan de réapprovisionnement.
class _PlanFilters {
  const _PlanFilters({this.supplier, this.priority, this.costRange});

  final String? supplier;
  final String? priority;
  final RangeValues? costRange;

  bool get isActive =>
      (supplier != null && supplier!.isNotEmpty) ||
      (priority != null && priority!.isNotEmpty) ||
      costRange != null;

  int get activeCount =>
      ((supplier != null && supplier!.isNotEmpty) ? 1 : 0) +
      ((priority != null && priority!.isNotEmpty) ? 1 : 0) +
      (costRange != null ? 1 : 0);
}

/// Page de réapprovisionnement intelligent
class ReorderPage extends StatefulWidget {
  const ReorderPage({super.key});

  @override
  State<ReorderPage> createState() => _ReorderPageState();
}

class _ReorderPageState extends State<ReorderPage> {
  Map<String, dynamic>? _plan;
  Map<String, dynamic>? _insights;
  List<Map<String, dynamic>> _orders = const [];
  bool _loading = true;
  String? _error;
  String _activeTab = 'plan';

  _PlanFilters _filters = const _PlanFilters();
  final Set<String> _ignored = <String>{};
  final Map<String, double> _qtyOverrides = <String, double>{};

  static const _tabs = [
    ('plan', Icons.local_shipping_outlined, 'reorderPlan'),
    ('insights', Icons.lightbulb_outline, 'insights'),
    ('history', Icons.history_outlined, 'reorderHistory'),
  ];

  static const _priorities = ['rupture', 'critique', 'haute', 'normale'];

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
    final results = await Future.wait([
      ApiClient.instance.get('/ai/reorder-plan'),
      ApiClient.instance.get('/ai/insights'),
      ApiClient.instance.get('/purchases/orders', query: {'limit': 50}),
    ]);
    if (!mounted) return;
    final planRes = results[0];
    final insightsRes = results[1];
    final ordersRes = results[2];
    setState(() {
      if (!planRes.success) {
        _error = planRes.error?.readableMessage ?? 'Erreur';
      } else {
        final pd = planRes.data;
        _plan = pd is Map ? Map<String, dynamic>.from(pd) : null;
      }
      if (insightsRes.success) {
        final id = insightsRes.data;
        _insights = id is Map ? Map<String, dynamic>.from(id) : null;
      }
      _orders = ordersRes.success ? ApiList.of(ordersRes.data) : const [];
      _loading = false;
    });
  }

  static String _rowKey(Map<String, dynamic> item, int index) {
    final id = item['medication_id'];
    if (id != null && '$id'.isNotEmpty) return '$id';
    final name = item['name'];
    if (name != null && '$name'.isNotEmpty) return '$name';
    return 'row-$index';
  }

  static double _asDouble(dynamic v) {
    if (v is num) return v.toDouble();
    return double.tryParse('${v ?? ''}'.replaceAll(',', '.')) ?? 0;
  }

  /// Lignes du plan après application des ignorés et quantités ajustées.
  List<Map<String, dynamic>> _effectiveItems() {
    final raw = _plan?['items'];
    if (raw is! List) return const [];
    final out = <Map<String, dynamic>>[];
    for (var i = 0; i < raw.length; i++) {
      final entry = raw[i];
      if (entry is! Map) continue;
      final item = Map<String, dynamic>.from(entry);
      final key = _rowKey(item, i);
      if (_ignored.contains(key)) continue;
      final baseQty = _asDouble(item['suggested_qty']);
      final qty = _qtyOverrides[key] ?? baseQty;
      item['suggested_qty'] = qty;
      final unitCost = item['unit_cost'];
      if (unitCost != null) {
        item['estimated_cost'] =
            ((_asDouble(unitCost) * qty) * 100).round() / 100;
      } else if (baseQty > 0 && qty != baseQty) {
        item['estimated_cost'] =
            ((_asDouble(item['estimated_cost']) * qty / baseQty) * 100)
                    .round() /
                100;
      }
      out.add(item);
    }
    return out;
  }

  Map<String, dynamic> _summary(List<Map<String, dynamic>> items) {
    var totalCost = 0.0;
    var totalQty = 0.0;
    final suppliers = <String, Map<String, dynamic>>{};
    for (final item in items) {
      final qty = _asDouble(item['suggested_qty']);
      final cost = _asDouble(item['estimated_cost']);
      totalQty += qty;
      totalCost += cost;
      final name = '${item['supplier_name'] ?? ''}'.trim();
      final supplier = name.isEmpty ? 'Autres' : name;
      final bucket = suppliers.putIfAbsent(
        supplier,
        () => {
          'supplier_name': supplier,
          'items_count': 0,
          'total_qty': 0.0,
          'total_cost': 0.0,
        },
      );
      bucket['items_count'] = (bucket['items_count'] as int) + 1;
      bucket['total_qty'] = (bucket['total_qty'] as double) + qty;
      bucket['total_cost'] = (bucket['total_cost'] as double) + cost;
    }
    final bySupplier = suppliers.values.toList()
      ..sort((a, b) =>
          (b['total_cost'] as double).compareTo(a['total_cost'] as double));
    return {
      'total_estimated_cost': (totalCost * 100).round() / 100,
      'total_suggested_qty': (totalQty * 100).round() / 100,
      'by_supplier': bySupplier,
    };
  }

  List<Map<String, dynamic>> _filtered(List<Map<String, dynamic>> items) {
    var out = items;
    final supplier = _filters.supplier;
    if (supplier != null && supplier.isNotEmpty) {
      out = out.where((i) => '${i['supplier_name'] ?? ''}' == supplier).toList();
    }
    final priority = _filters.priority;
    if (priority != null && priority.isNotEmpty) {
      out = out.where((i) => '${i['priority'] ?? ''}' == priority).toList();
    }
    final range = _filters.costRange;
    if (range != null) {
      out = out
          .where((i) =>
              _asDouble(i['estimated_cost']) >= range.start &&
              _asDouble(i['estimated_cost']) <= range.end)
          .toList();
    }
    return out;
  }

  Future<void> _showFilterDialog() async {
    final all = _effectiveItems();
    if (all.isEmpty) return;
    final supplierSet = <String>{
      for (final item in all)
        if ('${item['supplier_name'] ?? ''}'.trim().isNotEmpty &&
            '${item['supplier_name'] ?? ''}'.trim() != 'null')
          '${item['supplier_name']}'.trim(),
    };
    final suppliers = supplierSet.toList()..sort();
    final costs = all.map((i) => _asDouble(i['estimated_cost'])).toList();
    var maxCost = costs.isEmpty ? 0.0 : costs.reduce((a, b) => a > b ? a : b);
    if (maxCost <= 0) maxCost = 100;
    final maxBound = (maxCost / 10).ceil() * 10.0;
    const minBound = 0.0;

    var tempSupplier = _filters.supplier;
    var tempPriority = _filters.priority;
    var tempRange = _filters.costRange ??
        RangeValues(minBound, maxBound.clamp(1, double.infinity).toDouble());

    final result = await showDialog<_PlanFilters>(
      context: context,
      builder: (dialogContext) {
        final tokens = dialogContext.tokens;
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('Filtrer le plan'),
              content: SizedBox(
                width: 420,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      InputDecorator(
                        decoration: const InputDecoration(
                          labelText: 'Fournisseur',
                          isDense: true,
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String?>(
                            value: tempSupplier,
                            isExpanded: true,
                            items: [
                              const DropdownMenuItem<String?>(
                                value: null,
                                child: Text('Tous les fournisseurs'),
                              ),
                              for (final s in suppliers)
                                DropdownMenuItem<String?>(
                                  value: s,
                                  child: Text(s,
                                      overflow: TextOverflow.ellipsis),
                                ),
                            ],
                            onChanged: (v) =>
                                setDialogState(() => tempSupplier = v),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      InputDecorator(
                        decoration: const InputDecoration(
                          labelText: 'Priorité',
                          isDense: true,
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String?>(
                            value: tempPriority,
                            isExpanded: true,
                            items: [
                              const DropdownMenuItem<String?>(
                                value: null,
                                child: Text('Toutes les priorités'),
                              ),
                              for (final p in _priorities)
                                DropdownMenuItem<String?>(
                                  value: p,
                                  child: Text(_priorityLabel(p)),
                                ),
                            ],
                            onChanged: (v) =>
                                setDialogState(() => tempPriority = v),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text('Coût estimé',
                          style: tokens.labelLarge
                              .copyWith(color: tokens.textPrimary)),
                      const SizedBox(height: 4),
                      Text(
                        '${Fmt.money(tempRange.start)} – ${Fmt.money(tempRange.end)}',
                        style: tokens.bodySmall
                            .copyWith(color: tokens.textSecondary),
                      ),
                      RangeSlider(
                        values: RangeValues(
                          tempRange.start
                              .clamp(minBound, maxBound)
                              .toDouble(),
                          tempRange.end.clamp(minBound, maxBound).toDouble(),
                        ),
                        min: minBound,
                        max: maxBound,
                        divisions: maxBound > 10
                            ? (maxBound / 10).round().clamp(1, 200).toInt()
                            : 10,
                        labels: RangeLabels(
                          Fmt.money(tempRange.start),
                          Fmt.money(tempRange.end),
                        ),
                        onChanged: (v) => setDialogState(() => tempRange = v),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(
                    dialogContext,
                    const _PlanFilters(),
                  ),
                  child: const Text('Réinitialiser'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Annuler'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(
                    dialogContext,
                    _PlanFilters(
                      supplier: tempSupplier,
                      priority: tempPriority,
                      costRange: (tempRange.start <= minBound &&
                              tempRange.end >= maxBound)
                          ? null
                          : tempRange,
                    ),
                  ),
                  child: const Text('Appliquer'),
                ),
              ],
            );
          },
        );
      },
    );
    if (result == null || !mounted) return;
    setState(() => _filters = result);
  }

  Future<void> _showDetail(Map<String, dynamic> item) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final dTokens = dialogContext.tokens;
        final rows = <(String, String)>[
          ('DCI', '${item['dci'] ?? '—'}'),
          ('Code-barres', '${item['barcode'] ?? '—'}'),
          ('Fournisseur', '${item['supplier_name'] ?? '—'}'),
          ('Priorité', _priorityLabel('${item['priority'] ?? ''}')),
          ('Stock actuel', _trimNum(_asDouble(item['stock']))),
          ('Seuil de réappro', _trimNum(_asDouble(item['reorder_level']))),
          ('Ventes 30 j', _trimNum(_asDouble(item['sold_30d']))),
          ('Vélocité / jour', _trimNum(_asDouble(item['daily_velocity']))),
          ('Couverture (j)',
              item['days_of_cover'] == null
                  ? '—'
                  : _trimNum(_asDouble(item['days_of_cover']))),
          ('En commande', _trimNum(_asDouble(item['on_order']))),
          ('Quantité suggérée', _trimNum(_asDouble(item['suggested_qty']))),
          ('Coût unitaire',
              item['unit_cost'] == null
                  ? '—'
                  : Fmt.money(_asDouble(item['unit_cost']))),
          ('Coût estimé', Fmt.money(_asDouble(item['estimated_cost']))),
        ];
        return AlertDialog(
          title: Text(
            '${item['name'] ?? 'Produit'}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final (label, value) in rows)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            flex: 3,
                            child: Text(label,
                                style: dTokens.bodySmall.copyWith(
                                    color: dTokens.textSecondary)),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 4,
                            child: Text(
                              value,
                              textAlign: TextAlign.end,
                              style: dTokens.bodyMedium.copyWith(
                                color: dTokens.textPrimary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Fermer'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _editQty(Map<String, dynamic> item) async {
    final key = _rowKey(item, 0);
    final initial = _asDouble(item['suggested_qty']);
    final value = await showDialog<double>(
      context: context,
      builder: (dialogContext) => _QtyEditDialog(
        productName: '${item['name'] ?? 'Produit'}',
        initialQty: initial,
      ),
    );
    if (value == null || !mounted) return;
    if (value.isNaN || value < 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Quantité invalide : valeur positive attendue.'),
      ));
      return;
    }
    setState(() {
      _qtyOverrides[key] = value;
    });
  }

  void _ignoreItem(Map<String, dynamic> item) {
    final key = _rowKey(item, 0);
    setState(() => _ignored.add(key));
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text('${item['name'] ?? 'Produit'} ignoré du plan'),
        action: SnackBarAction(
          label: 'Annuler',
          onPressed: () {
            if (!mounted) return;
            setState(() => _ignored.remove(key));
          },
        ),
      ));
  }

  Future<void> _prepareDraft(List<Map<String, dynamic>> items) async {
    final ready = items
        .where((i) => _asDouble(i['suggested_qty']) > 0)
        .toList(growable: false);
    if (ready.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Aucune quantité positive à commander.'),
      ));
      return;
    }
    final created =
        await ReorderDraftDialog.show(context, items: ready);
    if (created == true && mounted) {
      await _load();
    }
  }

  static String _trimNum(double v) {
    if (v == v.roundToDouble()) return v.round().toString();
    return v.toStringAsFixed(2);
  }

  static String _priorityLabel(String p) {
    switch (p) {
      case 'rupture':
        return 'Rupture';
      case 'critique':
        return 'Critique';
      case 'haute':
        return 'Haute';
      case 'normale':
        return 'Normale';
      default:
        return p.isEmpty ? '—' : p;
    }
  }

  static String _statusLabel(String s) {
    switch (s) {
      case 'draft':
        return 'Brouillon';
      case 'sent':
        return 'Envoyée';
      case 'partial':
        return 'Partielle';
      case 'received':
        return 'Reçue';
      case 'cancelled':
        return 'Annulée';
      default:
        return s.isEmpty ? '—' : s;
    }
  }

  static String _formatDate(dynamic raw, String locale) {
    if (raw == null) return '—';
    final dt = DateTime.tryParse('$raw');
    if (dt == null) return '$raw';
    return Fmt.dateTime(dt, locale: locale);
  }

  @override
  Widget build(BuildContext context) {
    final locale = context.watch<AuthStore>().locale;
    final tokens = context.tokens;

    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        leading: const ShellBackButton(),
        title: Text(S.t('reorderPlan', locale)),
        actions: [
          IconButton(
            tooltip: 'Filtrer le plan',
            icon: Badge(
              isLabelVisible: _filters.activeCount > 0,
              label: Text('${_filters.activeCount}'),
              child: Icon(Icons.filter_list, color: tokens.goldText),
            ),
            onPressed: _loading || _error != null ? null : _showFilterDialog,
          ),
          IconButton(
            tooltip: 'Actualiser',
            icon: Icon(Icons.refresh, color: tokens.goldText),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: _loading
          ? const AppLoadingState(message: 'Chargement du plan de réappro…')
          : _error != null
              ? AppEmptyState(
                  title: 'Impossible de charger le plan',
                  message: _error,
                  icon: Icons.cloud_off_rounded,
                  action: _load,
                  actionText: 'Réessayer',
                )
              : Column(children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final (key, icon, label) in _tabs)
                            ChoiceChip(
                              avatar: Icon(icon, size: 18),
                              label: Text(S.t(label, locale)),
                              selected: _activeTab == key,
                              onSelected: (_) =>
                                  setState(() => _activeTab = key),
                            ),
                        ],
                      ),
                    ),
                  ),
                  Expanded(
                    child: _activeTab == 'plan'
                        ? _buildPlanTab(locale)
                        : _activeTab == 'insights'
                            ? _buildInsights(locale)
                            : _buildHistory(locale),
                  ),
                ]),
    );
  }

  Widget _buildPlanTab(String locale) {
    final all = _effectiveItems();
    final filtered = _filtered(all);
    final summary = _summary(filtered);

    return LayoutBuilder(builder: (context, constraints) {
      final mobile = constraints.maxWidth < 600;
      if (mobile) {
        return ListView(
          padding: const EdgeInsets.all(12),
          children: [
            if (_plan != null) _buildSummary(locale, summary),
            _buildFiltersBar(filtered),
            const SizedBox(height: 8),
            if (filtered.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 32),
                child: _filters.isActive
                    ? AppEmptyState(
                        title: S.t('noDataFiltered', locale),
                        icon: Icons.filter_list_off_rounded,
                        action: () => setState(
                            () => _filters = const _PlanFilters()),
                        actionText: 'Effacer les filtres',
                      )
                    : AppEmptyState(
                        title: S.t('noData', locale),
                        message: 'Aucun produit à réapprovisionner.',
                        icon: Icons.inventory_2_outlined,
                        action: _load,
                        actionText: 'Actualiser',
                      ),
              )
            else
              ...filtered.map((item) => _buildMobileCard(item)),
          ],
        );
      }
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: _buildSummary(locale, summary),
          ),
          _buildFiltersBar(filtered),
          Expanded(
            child: filtered.isEmpty
                ? (_filters.isActive
                    ? AppEmptyState(
                        title: S.t('noDataFiltered', locale),
                        icon: Icons.filter_list_off_rounded,
                        action: () =>
                            setState(() => _filters = const _PlanFilters()),
                        actionText: 'Effacer les filtres',
                      )
                    : AppEmptyState(
                        title: S.t('noData', locale),
                        message: 'Aucun produit à réapprovisionner.',
                        icon: Icons.inventory_2_outlined,
                        action: _load,
                        actionText: 'Actualiser',
                      ))
                : Padding(
                    padding: const EdgeInsets.all(12),
                    child: _buildPlanTable(locale, filtered),
                  ),
          ),
        ],
      );
    });
  }

  Widget _buildFiltersBar(List<Map<String, dynamic>> filtered) {
    final chips = <Widget>[];
    if (_filters.supplier != null && _filters.supplier!.isNotEmpty) {
      chips.add(InputChip(
        label: Text('Fournisseur : ${_filters.supplier}'),
        onDeleted: () => setState(() => _filters = _PlanFilters(
              priority: _filters.priority,
              costRange: _filters.costRange,
            )),
      ));
    }
    if (_filters.priority != null && _filters.priority!.isNotEmpty) {
      chips.add(InputChip(
        label: Text('Priorité : ${_priorityLabel(_filters.priority!)}'),
        onDeleted: () => setState(() => _filters = _PlanFilters(
              supplier: _filters.supplier,
              costRange: _filters.costRange,
            )),
      ));
    }
    if (_filters.costRange != null) {
      final r = _filters.costRange!;
      chips.add(InputChip(
        label: Text('Coût : ${Fmt.money(r.start)} – ${Fmt.money(r.end)}'),
        onDeleted: () => setState(() => _filters = _PlanFilters(
              supplier: _filters.supplier,
              priority: _filters.priority,
            )),
      ));
    }
    final canDraft = filtered.any((i) => _asDouble(i['suggested_qty']) > 0);
    if (chips.isEmpty && !canDraft) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          ...chips,
          if (_filters.isActive)
            TextButton(
              onPressed: () => setState(() => _filters = const _PlanFilters()),
              child: const Text('Effacer les filtres'),
            ),
          if (canDraft)
            FilledButton.icon(
              onPressed: () => _prepareDraft(filtered),
              icon: const Icon(Icons.playlist_add_check_rounded, size: 18),
              label: const Text('Préparer commande'),
              style: FilledButton.styleFrom(
                minimumSize: const Size(44, 44),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSummary(String locale, Map<String, dynamic> summary) {
    final items = summary['by_supplier'] as List? ?? const [];
    final totalCost = _asDouble(summary['total_estimated_cost']);
    final count = _effectiveItems().length;
    final filteredCount =
        _filtered(_effectiveItems()).length;
    final displayCount =
        _filters.isActive ? '$filteredCount / $count' : '$count';
    final tokens = context.tokens;

    return LayoutBuilder(builder: (context, constraints) {
      final compact = constraints.maxWidth < 520;
      final tiles = <Widget>[
        _KpiTile(
          S.t('productsToOrder', locale),
          displayCount,
          Icons.local_shipping_outlined,
          tokens.successText,
        ),
        _KpiTile(
          S.t('totalEstCost', locale),
          Fmt.money(totalCost),
          Icons.attach_money_outlined,
          tokens.goldText,
        ),
        _KpiTile(
          S.t('suppliers', locale),
          '${(summary['by_supplier'] as List?)?.length ?? 0}',
          Icons.storefront_outlined,
          tokens.infoText,
        ),
      ];
      return GlassCard(
        padding: const EdgeInsets.all(16),
        child: Column(children: [
          if (compact)
            Column(
              children: [
                for (var i = 0; i < tiles.length; i++) ...[
                  if (i > 0) const SizedBox(height: 8),
                  tiles[i],
                ],
              ],
            )
          else
            Row(children: [
              for (var i = 0; i < tiles.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                Expanded(child: tiles[i]),
              ],
            ]),
          if (items.isNotEmpty) ...[
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(S.t('bySupplier', locale),
                  style: tokens.titleSmall
                      .copyWith(color: tokens.textPrimary)),
            ),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final s in items)
                _SupplierCostChip(
                  name: '${(s as Map)['supplier_name'] ?? '—'}',
                  count: '${s['items_count'] ?? '0'}',
                  qty: _trimNum(_asDouble(s['total_qty'])),
                  cost: Fmt.money(_asDouble(s['total_cost'])),
                ),
            ]),
          ],
        ]),
      );
    });
  }

  Widget _buildPlanTable(
      String locale, List<Map<String, dynamic>> items) {
    final tokens = context.tokens;
    return AppDataTable<Map<String, dynamic>>(
      columns: [
        TableColumnWidths.column(
            key: 'name',
            label: S.t('product', locale),
            type: TableColumnType.name),
        TableColumnWidths.column(
            key: 'supplier_name',
            label: S.t('supplier', locale),
            type: TableColumnType.description),
        TableColumnWidths.column(
            key: 'priority',
            label: S.t('priority', locale),
            type: TableColumnType.status,
            cellBuilder: (ctx, item, idx) =>
                _PriorityChip('${item['priority'] ?? ''}')),
        TableColumnWidths.column(
            key: 'suggested_qty',
            label: S.t('suggestedQty', locale),
            type: TableColumnType.quantity),
        TableColumnWidths.column(
            key: 'stock',
            label: S.t('stock', locale),
            type: TableColumnType.quantity),
        TableColumnWidths.column(
            key: 'days_of_cover',
            label: S.t('daysCover', locale),
            type: TableColumnType.code,
            cellBuilder: (ctx, item, idx) {
              final v = item['days_of_cover'];
              return Text(v == null ? '—' : _trimNum(_asDouble(v)),
                  textAlign: TextAlign.center,
                  style: tokens.tableCell);
            }),
        TableColumnWidths.column(
            key: 'estimated_cost',
            label: S.t('estimatedCost', locale),
            type: TableColumnType.money,
            cellBuilder: (ctx, item, idx) {
              final c = _asDouble(item['estimated_cost']);
              return Text(Fmt.money(c),
                  textAlign: TextAlign.end,
                  style: tokens.tableCellNumeric.copyWith(
                      fontWeight: FontWeight.w700,
                      color: tokens.goldText));
            }),
        AppDataColumn<Map<String, dynamic>>(
          key: 'actions',
          label: S.t('actions', locale),
          width: 156,
          alignment: TextAlign.center,
          sortable: false,
          cellBuilder: (ctx, item, idx) => _ActionButtons(
            item: item,
            onDetail: () => _showDetail(item),
            onEdit: () => _editQty(item),
            onIgnore: () => _ignoreItem(item),
          ),
        ),
      ],
      data: items,
      fixedHeader: true,
      config: const AppDataTableConfig(columnSpacing: 16),
      onRowTap: _showDetail,
    );
  }

  Widget _buildMobileCard(Map<String, dynamic> item) {
    final tokens = context.tokens;
    final name = '${item['name'] ?? 'Produit'}';
    final supplier = '${item['supplier_name'] ?? '—'}';
    final qty = _asDouble(item['suggested_qty']);
    final stock = _asDouble(item['stock']);
    final cover = item['days_of_cover'];
    final cost = _asDouble(item['estimated_cost']);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: GlassCard(
        padding: const EdgeInsets.all(12),
        onTap: () => _showDetail(item),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: tokens.titleSmall
                            .copyWith(color: tokens.textPrimary),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        supplier,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tokens.bodySmall
                            .copyWith(color: tokens.textSecondary),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                _PriorityChip('${item['priority'] ?? ''}'),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 12,
              runSpacing: 6,
              children: [
                _MetricPill(
                    label: S.t('suggestedQty', 'fr'),
                    value: _trimNum(qty)),
                _MetricPill(label: S.t('stock', 'fr'), value: _trimNum(stock)),
                _MetricPill(
                    label: 'Couverture',
                    value: cover == null ? '—' : '${_trimNum(_asDouble(cover))} j'),
                _MetricPill(
                    label: 'Coût',
                    value: Fmt.money(cost),
                    valueColor: tokens.goldText),
              ],
            ),
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerRight,
              child: _ActionButtons(
                item: item,
                onDetail: () => _showDetail(item),
                onEdit: () => _editQty(item),
                onIgnore: () => _ignoreItem(item),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInsights(String locale) {
    final tokens = context.tokens;
    final insights = _insights;
    if (insights == null) {
      return AppEmptyState(
        title: S.t('noData', locale),
        message: 'Insights indisponibles pour le moment.',
        icon: Icons.lightbulb_outline,
        action: _load,
        actionText: 'Réessayer',
      );
    }
    final sections = <(String, IconData, Color, List<Map<String, dynamic>>)>[
      (
        'Ruptures / à réapprovisionner',
        Icons.warning_amber_rounded,
        tokens.warningText,
        _asMapList(insights['reorder_soon'])
      ),
      (
        'Péremption < 60 jours',
        Icons.event_busy_outlined,
        tokens.dangerText,
        _asMapList(insights['expiring_within_60d'])
      ),
      (
        'Sans vente 30 jours',
        Icons.trending_down,
        tokens.textSecondary,
        _asMapList(insights['no_sales_30d'])
      ),
      (
        'Meilleures ventes 30 jours',
        Icons.trending_up,
        tokens.successText,
        _asMapList(insights['top_sellers_30d'])
      ),
      (
        'Faibles marges 30 jours',
        Icons.money_off_outlined,
        tokens.goldText,
        _asMapList(insights['low_margin_30d'])
      ),
    ];
    final expiredUnits = _asDouble(insights['expired_units']);
    if (sections.every((s) => s.$4.isEmpty) && expiredUnits <= 0) {
      return AppEmptyState(
        title: S.t('noData', locale),
        message: 'Aucune alerte sur la période analysée.',
        icon: Icons.lightbulb_outline,
        action: _load,
        actionText: 'Actualiser',
      );
    }
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        if (expiredUnits > 0)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: GlassCard(
              padding: const EdgeInsets.all(12),
              child: Row(children: [
                Icon(Icons.report_problem_outlined, color: tokens.dangerText),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '${_trimNum(expiredUnits)} unité(s) périmée(s) à isoler',
                    style: tokens.bodyMedium.copyWith(
                        color: tokens.dangerText,
                        fontWeight: FontWeight.w700),
                  ),
                ),
              ]),
            ),
          ),
        for (final (title, icon, color, rows) in sections)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: GlassCard(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Icon(icon, size: 20, color: color),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(title,
                          style: tokens.titleSmall
                              .copyWith(color: tokens.textPrimary)),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: color.withValues(alpha: 0.4)),
                      ),
                      child: Text('${rows.length}',
                          style: TextStyle(
                              color: color, fontWeight: FontWeight.w700)),
                    ),
                  ]),
                  const SizedBox(height: 8),
                  if (rows.isEmpty)
                    Text('Aucun élément',
                        style: tokens.bodySmall
                            .copyWith(color: tokens.textSecondary))
                  else
                    for (final row in rows.take(20))
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Text(
                                _insightRowLabel(row),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: tokens.bodyMedium.copyWith(
                                    color: tokens.textPrimary,
                                    fontWeight: FontWeight.w500),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              _insightRowValue(row),
                              style: tokens.bodySmall.copyWith(
                                  color: tokens.textSecondary,
                                  fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                      ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  static List<Map<String, dynamic>> _asMapList(dynamic raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList(growable: false);
  }

  static String _insightRowLabel(Map<String, dynamic> row) {
    for (final key in const [
      'name',
      'medication_name',
      'product_name',
      'label',
      'supplier_name',
    ]) {
      final v = row[key];
      if (v != null && '$v'.trim().isNotEmpty) return '$v';
    }
    for (final e in row.entries) {
      if (e.value is String && '${e.value}'.trim().isNotEmpty) {
        return '${e.value}';
      }
    }
    return 'Élément';
  }

  static String _insightRowValue(Map<String, dynamic> row) {
    for (final key in const [
      'quantity',
      'qty',
      'stock',
      'stock_value',
      'days_left',
      'days_remaining',
      'margin_pct',
      'margin',
      'sold_30d',
      'sold',
      'revenue',
    ]) {
      final v = row[key];
      if (v is num) {
        if (key == 'revenue' || key == 'stock_value') return Fmt.money(v);
        if (key == 'margin_pct') return '${_trimNum(v.toDouble())} %';
        return _trimNum(v.toDouble());
      }
    }
    return '';
  }

  Widget _buildHistory(String locale) {
    final tokens = context.tokens;
    if (_orders.isEmpty) {
      return AppEmptyState(
        title: S.t('reorderHistory', locale),
        message: 'Aucune commande de réapprovisionnement enregistrée.',
        icon: Icons.history_outlined,
        action: _load,
        actionText: 'Actualiser',
      );
    }
    String statusLabel(Map<String, dynamic> o) {
      final s = o['status'];
      if (s is String && s.isNotEmpty) return _statusLabel(s);
      return '—';
    }

    String totalLabel(Map<String, dynamic> o) {
      final t = o['total'];
      if (t is num) return Fmt.money(t);
      if (t != null) return Fmt.money(_asDouble(t));
      final subtotal = _asDouble(o['subtotal']);
      final tax = _asDouble(o['tax_total']);
      if (subtotal != 0 || tax != 0) return Fmt.money(subtotal + tax);
      return '—';
    }

    String supplierLabel(Map<String, dynamic> o) {
      final s = o['supplier_name'] ?? o['suppliers'];
      if (s is Map) return '${s['name'] ?? '—'}';
      if (s != null && '$s'.trim().isNotEmpty) return '$s';
      return '—';
    }

    return ListView.separated(
      padding: const EdgeInsets.all(12),
      itemCount: _orders.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final order = _orders[index];
        final status = statusLabel(order);
        return GlassCard(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.receipt_long_outlined, color: tokens.goldText),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${order['number'] ?? 'Commande'} · $status',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tokens.titleSmall
                          .copyWith(color: tokens.textPrimary),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      supplierLabel(order),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tokens.bodySmall
                          .copyWith(color: tokens.textSecondary),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _formatDate(order['created_at'], locale),
                      style: tokens.bodySmall
                          .copyWith(color: tokens.textSecondary),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                totalLabel(order),
                style: tokens.bodyMedium.copyWith(
                    color: tokens.goldText, fontWeight: FontWeight.w700),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _QtyEditDialog extends StatefulWidget {
  const _QtyEditDialog({
    required this.productName,
    required this.initialQty,
  });

  final String productName;
  final double initialQty;

  @override
  State<_QtyEditDialog> createState() => _QtyEditDialogState();
}

class _QtyEditDialogState extends State<_QtyEditDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialQty;
    _controller = TextEditingController(
      text: initial == initial.roundToDouble()
          ? initial.round().toString()
          : initial.toStringAsFixed(2),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  double? _parsed() =>
      double.tryParse(_controller.text.trim().replaceAll(',', '.'));

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AlertDialog(
      title: const Text('Modifier la quantité'),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.productName,
                style: tokens.titleMedium.copyWith(color: tokens.textPrimary),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _controller,
                autofocus: true,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Quantité à commander',
                ),
                onSubmitted: (_) => Navigator.pop(context, _parsed()),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Annuler'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _parsed()),
          child: const Text('Appliquer'),
        ),
      ],
    );
  }
}

class _MetricPill extends StatelessWidget {
  const _MetricPill({
    required this.label,
    required this.value,
    this.valueColor,
  });

  final String label;
  final String value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return RichText(
      text: TextSpan(
        style: tokens.bodySmall.copyWith(color: tokens.textSecondary),
        children: [
          TextSpan(text: '$label : '),
          TextSpan(
            text: value,
            style: TextStyle(
              color: valueColor ?? tokens.textPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _KpiTile extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final Color color;

  const _KpiTile(this.label, this.value, this.icon, this.color);

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return GlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          Icon(icon, color: color, size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tokens.titleMedium.copyWith(
                      color: color, fontWeight: FontWeight.w800),
                ),
                Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: tokens.bodySmall
                      .copyWith(color: tokens.textSecondary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SupplierCostChip extends StatelessWidget {
  final String name;
  final String count;
  final String qty;
  final String cost;

  const _SupplierCostChip({
    required this.name,
    required this.count,
    required this.qty,
    required this.cost,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 240),
      child: GlassCard(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: tokens.labelLarge
                  .copyWith(color: tokens.textPrimary)),
          Text('$count art. · $qty u. · $cost',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: tokens.bodySmall
                  .copyWith(color: tokens.textSecondary)),
        ]),
      ),
    );
  }
}

class _PriorityChip extends StatelessWidget {
  final String priority;
  const _PriorityChip(this.priority);

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final Color color;
    final String label;
    switch (priority) {
      case 'rupture':
        color = tokens.dangerText;
        label = 'Rupture';
        break;
      case 'critique':
        color = tokens.warningText;
        label = 'Critique';
        break;
      case 'haute':
        color = tokens.goldText;
        label = 'Haute';
        break;
      default:
        color = tokens.successText;
        label = 'Normale';
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.6))),
      child: Text(label,
          style: TextStyle(
              color: color, fontSize: 12, fontWeight: FontWeight.w700)),
    );
  }
}

class _ActionButtons extends StatelessWidget {
  final Map<String, dynamic> item;
  final VoidCallback onDetail;
  final VoidCallback onEdit;
  final VoidCallback onIgnore;

  const _ActionButtons({
    required this.item,
    required this.onDetail,
    required this.onEdit,
    required this.onIgnore,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final btnStyle = IconButton.styleFrom(
      minimumSize: const Size(44, 44),
      padding: EdgeInsets.zero,
      visualDensity: const VisualDensity(horizontal: -1, vertical: -1),
      foregroundColor: tokens.textPrimary,
    );
    return Row(mainAxisSize: MainAxisSize.min, children: [
      IconButton(
          tooltip: 'Détail',
          style: btnStyle,
          icon: const Icon(Icons.visibility_outlined, size: 18),
          onPressed: onDetail),
      IconButton(
          tooltip: 'Modifier qté',
          style: btnStyle,
          icon: const Icon(Icons.edit_outlined, size: 18),
          onPressed: onEdit),
      IconButton(
          tooltip: 'Ignorer',
          style: btnStyle,
          icon: const Icon(Icons.skip_next_outlined, size: 18),
          onPressed: onIgnore),
    ]);
  }
}
