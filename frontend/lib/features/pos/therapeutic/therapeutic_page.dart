// MR-POS-01 — Maquette 3 : recherche thérapeutique, page plein écran.
//
// Cette page ne modifie JAMAIS le panier ni les totaux : elle retourne une
// liste de médicaments au POS, qui les ajoute un par un via son propre
// contrôle de stock. Ainsi il n'existe qu'un seul moteur commercial.
import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/models/medication.dart';
import '../../../core/utils/format.dart';
import '../widgets/pos_theme.dart';
import 'therapeutic_service.dart';

class TherapeuticPage extends StatefulWidget {
  /// Validation : la page rend la sélection au POS (retour automatique).
  final ValueChanged<List<Medication>>? onValidate;

  /// Retour à l'hôte sans sélection (bouton « Retour » / fermeture).
  final VoidCallback? onCancel;

  /// `true` quand la page est intégrée à un hôte (tests / shell).
  final bool embedded;

  const TherapeuticPage({
    super.key,
    this.onValidate,
    this.onCancel,
    this.embedded = false,
  });

  @override
  State<TherapeuticPage> createState() => _TherapeuticPageState();
}

class _TherapeuticPageState extends State<TherapeuticPage> {
  final _queryCtrl = TextEditingController();
  final Map<String, Medication> _selected = <String, Medication>{};
  Timer? _debounce;

  List<TherapeuticDomain> _domains = const [];
  List<Medication> _results = const [];
  Map<String, double> _stock = const {};
  String? _domain;
  bool _multi = true;
  bool _loading = true;
  bool _searching = false;
  String? _error;
  String? _domainsError;

  @override
  void initState() {
    super.initState();
    _loadDomains();
    _runSearch();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _queryCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadDomains() async {
    try {
      final list = await TherapeuticService.instance.loadDomains();
      if (mounted) setState(() => _domains = list);
    } on TherapeuticException catch (e) {
      if (mounted) setState(() => _domainsError = e.message);
    } catch (e) {
      if (mounted) setState(() => _domainsError = '$e');
    }
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 320), _runSearch);
  }

  Future<void> _runSearch() async {
    setState(() {
      _searching = true;
      _error = null;
    });
    try {
      final meds = await TherapeuticService.instance.search(
        domain: _domain,
        query: _queryCtrl.text,
      );
      final stocks = await TherapeuticService.instance
          .loadStock(meds.map((m) => m.id).toList());
      if (!mounted) return;
      setState(() {
        _results = meds;
        _stock = stocks;
        _loading = false;
        _searching = false;
      });
    } on TherapeuticException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
        _searching = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
        _searching = false;
      });
    }
  }

  void _toggle(Medication med) {
    setState(() {
      if (!_multi) {
        _selected
          ..clear()
          ..[med.id] = med;
        return;
      }
      if (_selected.containsKey(med.id)) {
        _selected.remove(med.id);
      } else {
        _selected[med.id] = med;
      }
    });
  }

  List<Medication> get _selection => _selected.values.toList();

  double get _indicativeTotal => _selection.fold<double>(
        0,
        (sum, m) => sum + m.priceSale,
      );

  void _validate() {
    final picked = _selection;
    final handler = widget.onValidate;
    if (handler != null) handler(picked);
    if (widget.embedded) {
      if (Navigator.of(context).canPop()) Navigator.of(context).pop(picked);
      return;
    }
    Navigator.of(context).pop<dynamic>(picked);
  }

  void _back() {
    if (widget.embedded) {
      final cancel = widget.onCancel;
      if (cancel != null) {
        cancel();
        return;
      }
      if (Navigator.of(context).canPop()) {
        Navigator.of(context).pop<List<Medication>>(const []);
      }
      return;
    }
    Navigator.of(context).pop<List<Medication>>(const []);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Container(
        decoration: const BoxDecoration(gradient: PosPalette.pageGradient),
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _header(),
              const SizedBox(height: 12),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, c) {
                    final wide = c.maxWidth >= 900;
                    if (wide) {
                      return Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(width: 322, child: _filters()),
                            const SizedBox(width: 14),
                            Expanded(child: _resultsPanel()),
                          ],
                        ),
                      );
                    }
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _filters(compact: true),
                          const SizedBox(height: 10),
                          Expanded(child: _resultsPanel()),
                        ],
                      ),
                    );
                  },
                ),
              ),
              _footer(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header() {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
      decoration: BoxDecoration(
        gradient: PosPalette.headerGradient,
        border: Border(
          bottom: BorderSide(color: PosPalette.borderGold, width: 1.2),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              gradient: PosPalette.goldGradient,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(Icons.medical_information_rounded,
                color: PosPalette.panel, size: 24),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Assistant Thérapeutique',
                    style: TextStyle(
                      color: PosPalette.text,
                      fontSize: 20,
                      fontWeight: FontWeight.w900,
                      height: 1.1,
                    ),
                  ),
                ),
                Text(
                  'Domaine + indication → produits du catalogue réel',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: PosPalette.muted,
                      fontSize: 11,
                      fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Tooltip(
            message: 'Retour à la caisse',
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                key: const ValueKey('therapeutic-back'),
                onTap: _back,
                borderRadius: BorderRadius.circular(10),
                child: Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: PosPalette.surface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: PosPalette.borderGold),
                  ),
                  child: const Icon(Icons.arrow_back_rounded,
                      color: PosPalette.goldLight, size: 22),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _filters({bool compact = false}) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: PosPalette.panelDecoration(radius: 16),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('DOMAINE THÉRAPEUTIQUE', style: PosPalette.label),
            const SizedBox(height: 6),
            _domainCombo(),
            const SizedBox(height: 14),
            const Text('RECHERCHE D’INDICATION', style: PosPalette.label),
            const SizedBox(height: 6),
            TextField(
              key: const ValueKey('therapeutic-query'),
              controller: _queryCtrl,
              onChanged: _onQueryChanged,
              onSubmitted: (_) => _runSearch(),
              style: const TextStyle(color: PosPalette.text, fontSize: 13),
              decoration: InputDecoration(
                hintText: 'Mot-clé (ex. asthme, douleur…)',
                hintStyle: TextStyle(
                    color: PosPalette.mutedSoft.withValues(alpha: 0.8),
                    fontSize: 12),
                prefixIcon: const Icon(Icons.search_rounded,
                    size: 19, color: PosPalette.gold),
                suffixIcon: _searching
                    ? const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: PosPalette.gold),
                        ),
                      )
                    : null,
                filled: true,
                fillColor: PosPalette.background.withValues(alpha: 0.5),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: const BorderSide(color: PosPalette.border)),
                enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: const BorderSide(color: PosPalette.border)),
                focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide:
                        const BorderSide(color: PosPalette.gold, width: 1.4)),
              ),
            ),
            const SizedBox(height: 14),
            const Text('SÉLECTION', style: PosPalette.label),
            const SizedBox(height: 6),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment<bool>(
                    value: false,
                    label: Text('Unique',
                        style: TextStyle(fontSize: 11, color: PosPalette.text)),
                    icon: Icon(Icons.radio_button_checked_rounded, size: 16)),
                ButtonSegment<bool>(
                    value: true,
                    label: Text('Multiple',
                        style: TextStyle(fontSize: 11, color: PosPalette.text)),
                    icon: Icon(Icons.checklist_rounded, size: 16)),
              ],
              selected: {_multi},
              onSelectionChanged: (v) =>
                  setState(() => _multi = v.firstOrNull ?? true),
              style: SegmentedButton.styleFrom(
                backgroundColor: PosPalette.surface,
                selectedBackgroundColor: PosPalette.gold.withValues(alpha: 0.25),
                foregroundColor: PosPalette.muted,
                selectedForegroundColor: PosPalette.goldLight,
                side: const BorderSide(color: PosPalette.border),
              ),
            ),
            const SizedBox(height: 12),
            if (_domainsError != null)
              _note('Domaines indisponibles : $_domainsError',
                  PosPalette.orange)
            else if (_domains.isEmpty && !_loading)
              _note(
                  'Aucun domaine enregistré : seules les valeurs réelles de '
                  '`pathologie` (medicine_indications) sont proposées.',
                  PosPalette.muted)
            else
              _note(
                  'Domaines = pathologies réellement enregistrées dans le '
                  'catalogue. Aucune correspondance médicale n’est inventée.',
                  PosPalette.mutedSoft),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              height: 46,
              child: OutlinedButton.icon(
                key: const ValueKey('therapeutic-refresh'),
                onPressed: _runSearch,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Actualiser les résultats',
                    style: TextStyle(fontSize: 12)),
                style: OutlinedButton.styleFrom(
                  foregroundColor: PosPalette.goldLight,
                  side: const BorderSide(color: PosPalette.borderGold),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _note(String text, Color color) => Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: PosPalette.background.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: PosPalette.border),
        ),
        child: Text(
          text.replaceAll('`', ''),
          style: TextStyle(color: color, fontSize: 10.5, height: 1.45),
        ),
      );

  Widget _domainCombo() {
    return DropdownButtonFormField<String?>(
      key: const ValueKey('therapeutic-domain'),
      value: _domain,
      isExpanded: true,
      hint: const Text('Tous les domaines',
          style: TextStyle(color: PosPalette.muted, fontSize: 13)),
      dropdownColor: PosPalette.panel2,
      iconEnabledColor: PosPalette.gold,
      style: const TextStyle(color: PosPalette.text, fontSize: 13),
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: PosPalette.background.withValues(alpha: 0.5),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: PosPalette.border)),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: PosPalette.border)),
      ),
      items: [
        const DropdownMenuItem<String?>(
          value: null,
          child: Text('Tous les domaines',
              style: TextStyle(color: PosPalette.text, fontSize: 13)),
        ),
        for (final d in _domains)
          DropdownMenuItem<String?>(
            value: d.label,
            child: Text(
              '${d.label} (${d.count})',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: PosPalette.text, fontSize: 13),
            ),
          ),
      ],
      onChanged: (value) {
        setState(() => _domain = value);
        _runSearch();
      },
    );
  }

  Widget _resultsPanel() {
    return Container(
      decoration: PosPalette.panelDecoration(radius: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            height: 48,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              gradient: PosPalette.goldGradient,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(15)),
            ),
            child: Row(
              children: [
                const Icon(Icons.list_alt_rounded,
                    size: 19, color: PosPalette.panel),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Résultats (${_results.length})'
                    '${_selected.isEmpty ? '' : ' · ${_selected.length} sélectionné(s)'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: PosPalette.panel,
                        fontSize: 14,
                        fontWeight: FontWeight.w900),
                  ),
                ),
                if (_selected.isNotEmpty)
                  Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: () => setState(() => _selected.clear()),
                      child: const Padding(
                        padding: EdgeInsets.all(10),
                        child: Text('Tout désélectionner',
                            style: TextStyle(
                                color: PosPalette.panel,
                                fontSize: 11,
                                fontWeight: FontWeight.w800)),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(child: _resultsBody()),
        ],
      ),
    );
  }

  Widget _resultsBody() {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off_rounded,
                  size: 34, color: PosPalette.orange),
              const SizedBox(height: 8),
              Text(_error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: PosPalette.text, fontSize: 12)),
              const SizedBox(height: 12),
              SizedBox(
                height: 46,
                child: OutlinedButton.icon(
                  onPressed: _runSearch,
                  icon: const Icon(Icons.refresh_rounded, size: 17),
                  label: const Text('Réessayer'),
                  style: OutlinedButton.styleFrom(
                      foregroundColor: PosPalette.goldLight,
                      side: const BorderSide(color: PosPalette.borderGold)),
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (_loading || (_searching && _results.isEmpty)) {
      return const Center(
          child: CircularProgressIndicator(
              strokeWidth: 2.5, color: PosPalette.gold));
    }
    if (_results.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.search_off_rounded,
                  size: 36,
                  color: PosPalette.mutedSoft.withValues(alpha: 0.8)),
              const SizedBox(height: 10),
              const Text('Aucun produit pour ces critères',
                  style: TextStyle(
                      color: PosPalette.text,
                      fontSize: 13,
                      fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              const Text(
                'Les indications sont limitées aux données réellement '
                'enregistrées (medicine_indications). Essayez un autre '
                'domaine ou une recherche par nom.',
                textAlign: TextAlign.center,
                style: TextStyle(
                    color: PosPalette.muted, fontSize: 11, height: 1.5),
              ),
            ],
          ),
        ),
      );
    }
    return ListView.separated(
      key: const ValueKey('therapeutic-results'),
      padding: const EdgeInsets.all(8),
      itemCount: _results.length,
      separatorBuilder: (_, __) => const SizedBox(height: 6),
      itemBuilder: (context, i) {
        final med = _results[i];
        return _ResultTile(
          medication: med,
          selected: _selected.containsKey(med.id),
          stock: _stock[med.id],
          onTap: () => _toggle(med),
        );
      },
    );
  }

  Widget _footer() {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
      decoration: BoxDecoration(
        gradient: PosPalette.headerGradient,
        border: Border(top: BorderSide(color: PosPalette.borderGold)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${_selected.length} produit(s) sélectionné(s)',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: PosPalette.text,
                      fontSize: 12,
                      fontWeight: FontWeight.w800),
                ),
                Text(
                  'Montant indicatif : ${Fmt.money(_indicativeTotal)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: PosPalette.muted, fontSize: 10.5),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            height: 48,
            child: OutlinedButton(
              key: const ValueKey('therapeutic-cancel'),
              onPressed: _back,
              style: OutlinedButton.styleFrom(
                  foregroundColor: PosPalette.muted,
                  side: const BorderSide(color: PosPalette.border)),
              child: const Text('Retour',
                  style: TextStyle(fontSize: 12, color: PosPalette.text)),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            flex: 2,
            child: SizedBox(
              height: 48,
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  key: const ValueKey('therapeutic-validate'),
                onTap: _selected.isEmpty ? null : _validate,
                borderRadius: BorderRadius.circular(10),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    gradient: _selected.isEmpty
                        ? null
                        : PosPalette.checkoutGradient,
                    color: _selected.isEmpty ? PosPalette.surfaceAlt : null,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                        color: _selected.isEmpty
                            ? PosPalette.border
                            : PosPalette.goldLight),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    'Ajouter au panier (${_selected.length})',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: _selected.isEmpty
                            ? PosPalette.mutedSoft
                            : PosPalette.panel,
                        fontSize: 12,
                        fontWeight: FontWeight.w900),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ResultTile extends StatelessWidget {
  final Medication medication;
  final bool selected;
  final double? stock;
  final VoidCallback onTap;
  const _ResultTile({
    required this.medication,
    required this.selected,
    required this.stock,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final meta = [
      if ((medication.dci ?? '').isNotEmpty) medication.dci!,
      if ((medication.form ?? '').isNotEmpty) medication.form!,
      if ((medication.dosage ?? '').isNotEmpty) medication.dosage!,
      if ((medication.laboratoryName ?? '').isNotEmpty)
        medication.laboratoryName!,
    ].join(' · ');
    final unavailable = stock != null && stock! <= 0;
    return Semantics(
      selected: selected,
      button: true,
      label: '${medication.name} — ${Fmt.money(medication.priceSale)}',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: const EdgeInsets.fromLTRB(8, 6, 10, 6),
            decoration: BoxDecoration(
              color: selected
                  ? PosPalette.gold.withValues(alpha: 0.12)
                  : PosPalette.surface.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: selected ? PosPalette.gold : PosPalette.border,
                width: selected ? 1.4 : 1,
              ),
            ),
            child: Row(
              children: [
                Checkbox(
                  key: ValueKey('therapeutic-check-${medication.id}'),
                  value: selected,
                  onChanged: (_) => onTap(),
                  activeColor: PosPalette.gold,
                  checkColor: PosPalette.panel,
                  side: const BorderSide(color: PosPalette.borderGold),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        medication.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: PosPalette.text,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800),
                      ),
                      if (meta.isNotEmpty)
                        Text(
                          meta,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: PosPalette.mutedSoft, fontSize: 10),
                        ),
                      Text(
                        stock == null
                            ? 'Stock : non renseigné'
                            : 'Stock : ${stock!.round()}',
                        style: TextStyle(
                            color: unavailable
                                ? PosPalette.danger
                                : PosPalette.green,
                            fontSize: 10,
                            fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  Fmt.money(medication.priceSale),
                  style: const TextStyle(
                      color: PosPalette.goldLight,
                      fontSize: 13,
                      fontWeight: FontWeight.w900),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
