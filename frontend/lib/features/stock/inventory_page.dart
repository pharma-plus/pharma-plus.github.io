// PHARMA+ — INVENTAIRE PHYSIQUE (phases 14-16).
// STOCK SYSTÈME + COMPTAGE PHYSIQUE : ÉCART = PHYSIQUE − SYSTÈME.
// Le comptage ne modifie PAS le stock système : seule la validation
// pharmacien (POST close) génère les mouvements de correction.
// Scan smartphone/tablette supporté (moteur ZXing / mobile_scanner).
library;

import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../core/services/api_client.dart';
import '../../core/theme/colors.dart';
import '../../core/theme/design_tokens.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/glass_card.dart';
import '../../core/widgets/shared.dart';
import '../../core/widgets/barcode_scanner.dart' as scanner;
import '../shell/shell_nav.dart';

class InventoryPage extends StatefulWidget {
  const InventoryPage({super.key});

  @override
  State<InventoryPage> createState() => _InventoryPageState();
}

class _InventoryPageState extends State<InventoryPage> {
  bool _loading = true;
  List<Map<String, dynamic>> _sessions = [];
  Map<String, dynamic>? _detail;
  bool _loadingDetail = false;
  bool _validating = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  static double _asDouble(dynamic v) {
    if (v is num) return v.toDouble();
    return double.tryParse('${v ?? ''}'.replaceAll(',', '.')) ?? 0;
  }

  static String _fmtNum(dynamic v) {
    final n = _asDouble(v);
    if (n == n.roundToDouble()) return n.round().toString();
    return n.toStringAsFixed(2);
  }

  static String _fmtDate(dynamic raw) {
    if (raw == null) return '—';
    final dt = DateTime.tryParse('$raw');
    if (dt == null) return '$raw';
    return '${Fmt.shortDate(dt)} ${Fmt.time(dt)}';
  }

  static String _statusLabel(dynamic raw) {
    switch ('${raw ?? ''}') {
      case 'open':
        return 'Ouverte';
      case 'closed':
        return 'Clôturée';
      case 'cancelled':
        return 'Annulée';
      default:
        return '${raw ?? '—'}';
    }
  }

  static List<Map<String, dynamic>> _asMaps(dynamic raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList(growable: false);
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final r = await ApiClient.instance.get('/inventory/sessions');
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (r.success) {
        _sessions = _asMaps(r.data);
      } else {
        _error = r.error?.readableMessage ?? 'Erreur de chargement';
      }
    });
  }

  Future<void> _newSession() async {
    // Choix de la succursale (l'inventaire est par succursale).
    final br = await ApiClient.instance.get('/branches');
    if (!mounted) return;
    final branches = br.success ? _asMaps(br.data) : <Map<String, dynamic>>[];
    if (branches.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Aucune succursale disponible pour créer un inventaire.'),
      ));
      return;
    }
    String? branchId;
    if (branches.length == 1) {
      branchId = '${branches.first['id']}';
    } else {
      branchId = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Choisir la succursale'),
          content: SizedBox(
            width: 380,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final b in branches)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.storefront_outlined),
                      title: Text('${b['name'] ?? b['code'] ?? 'Succursale'}',
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                      onTap: () => Navigator.pop(dialogContext, '${b['id']}'),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Annuler'),
            ),
          ],
        ),
      );
    }
    if (branchId == null || branchId.isEmpty || !mounted) return;
    final r = await ApiClient.instance.post('/inventory/sessions', body: {
      'branchId': branchId,
      'withItems': true,
    });
    if (!mounted) return;
    if (r.success && r.data is Map) {
      final id = r.data['id'] as String?;
      if (id != null && id.isNotEmpty) {
        await _openDetail(id);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Réponse invalide : session sans identifiant.'),
        ));
      }
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(r.error?.readableMessage ?? 'Échec de création'),
          backgroundColor: AppColors.danger));
    }
  }

  Future<void> _openDetail(String id) async {
    setState(() {
      _loadingDetail = true;
      _detail = null;
    });
    final r = await ApiClient.instance.get('/inventory/sessions/$id');
    if (!mounted) return;
    setState(() {
      _loadingDetail = false;
      if (r.success && r.data is Map) {
        _detail = Map<String, dynamic>.from(r.data as Map);
      } else {
        _detail = null;
      }
    });
    if (!(r.success && r.data is Map)) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(r.error?.readableMessage ?? 'Erreur de chargement'),
          backgroundColor: AppColors.danger));
    }
  }

  Future<void> _setCount(Map<String, dynamic> item, double qty) async {
    final sessionId = _detail?['id'];
    if (sessionId == null) return;
    final r = await ApiClient.instance
        .post('/inventory/sessions/$sessionId/count', body: {
      'itemId': item['id'],
      'countedQty': qty,
    });
    if (!mounted) return;
    if (!r.success) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(r.error?.readableMessage ?? 'Échec du comptage'),
        backgroundColor: AppColors.danger,
      ));
      return;
    }
    setState(() {
      final items = _asMaps(_detail!['items'])
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      for (final it in items) {
        if (it['id'] == item['id']) {
          it['counted_qty'] = qty;
          it['gap'] = qty - _asDouble(it['system_qty']);
        }
      }
      _detail = {..._detail!, 'items': items};
    });
  }

  Future<void> _scanCount() async {
    if (_detail == null) return;
    final r = await scanner.BarcodeScannerSheet.show(
      context,
      title: 'Scanner un médicament à compter',
    );
    if (r == null || _detail == null || !mounted) return;
    final code = r.lookupCode;
    final items = _asMaps(_detail!['items']).where((i) {
      final meds = i['medications'];
      final nested = meds is Map ? meds['barcode_ean13'] : null;
      final direct = i['barcode_ean13'];
      return '${nested ?? direct ?? ''}' == code;
    }).toList();
    if (!mounted) return;
    if (items.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Produit non référencé dans cet inventaire : $code'),
          backgroundColor: AppColors.warning));
      return;
    }
    await _countDialog(items.first);
  }

  Future<void> _countDialog(Map<String, dynamic> item) async {
    final meds = item['medications'];
    final name = '${item['medication_name'] ?? (meds is Map ? meds['name'] : null) ?? 'Produit'}';
    final systemQty = _asDouble(item['system_qty']);
    final counted = (item['counted_qty'] as num?)?.toDouble() ?? systemQty;
    final raw = await showDialog<String>(
      context: context,
      builder: (_) => _InventoryCountDialog(
        name: name,
        systemQty: systemQty,
        initialQty: counted,
      ),
    );
    if (raw == null || !mounted) return;
    final parsed = double.tryParse(raw.trim().replaceAll(',', '.'));
    if (parsed == null || parsed.isNaN || parsed < 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Quantité invalide : saisissez un nombre positif.'),
      ));
      return;
    }
    await _setCount(item, parsed);
  }

  /// Validation (clôture) : montre d'abord les écarts constatés et
  /// demande une confirmation EXPLICITE — aucune correction n'est
  /// appliquée au stock sans cet accord (le serveur exige en plus la
  /// permission inventory:approve).
  Future<void> _validate() async {
    if (_detail == null || _validating) return;
    final tokens = context.tokens;
    final items = _asMaps(_detail!['items']);
    final gaps = items.where((it) => _asDouble(it['gap']) != 0).toList();
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: const Text('Valider l\'inventaire ?'),
        content: SizedBox(
          width: 420,
          child: gaps.isEmpty
              ? Text(
                  'Aucun écart constaté : la session sera clôturée sans '
                  'correction de stock.',
                  style: tokens.bodyMedium
                      .copyWith(color: tokens.textSecondary),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${gaps.length} article(s) présentent un écart. '
                      'Les corrections suivantes seront appliquées au stock '
                      '(mouvements inventaire +/−) :',
                      style: tokens.bodyMedium
                          .copyWith(color: tokens.textSecondary),
                    ),
                    const SizedBox(height: 10),
                    for (final it in gaps.take(50))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(
                          '${it['medication_name'] ?? 'Produit'} — '
                          'système ${_fmtNum(it['system_qty'])} → physique '
                          '${_fmtNum(it['counted_qty'])} '
                          '(${_asDouble(it['gap']) > 0 ? '+' : ''}${_fmtNum(it['gap'])})',
                          style: tokens.bodySmall
                              .copyWith(color: tokens.textPrimary),
                        ),
                      ),
                    if (gaps.length > 50)
                      Text('… et ${gaps.length - 50} autre(s)',
                          style: tokens.bodySmall
                              .copyWith(color: tokens.textSecondary)),
                  ],
                ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Annuler')),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.emerald),
              onPressed: () => Navigator.pop(dialogContext, true),
              child:
                  Text(gaps.isEmpty ? 'Clôturer' : 'Confirmer et appliquer')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final sessionId = _detail!['id'] as String;
    setState(() => _validating = true);
    final r = await ApiClient.instance
        .post('/inventory/sessions/$sessionId/close', body: {});
    if (!mounted) return;
    setState(() => _validating = false);
    final data = r.data;
    final corrections = data is Map ? data['corrections'] : null;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(r.success
          ? 'Inventaire validé · corrections : ${corrections ?? 0}'
          : (r.error?.readableMessage ?? 'Échec de validation')),
      backgroundColor: r.success ? AppColors.success : AppColors.danger,
    ));
    if (r.success) {
      setState(() => _detail = null);
      await _load();
    }
  }

  Future<void> _exportPdf() async {
    final d = _detail;
    if (d == null) return;
    final items = _asMaps(d['items']);
    final pdf = pw.Document();
    pdf.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      build: (context) => [
        pw.Text('INVENTAIRE PHYSIQUE — ${d['branch_name'] ?? ''}',
            style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold)),
        pw.Text('Session ${d['id']} · ${d['started_at']} · ${d['status']}',
            style: const pw.TextStyle(fontSize: 10)),
        pw.SizedBox(height: 10),
        pw.TableHelper.fromTextArray(
          headers: ['Médicament', 'Lot', 'Système', 'Physique', 'Écart'],
          data: items
              .map((i) => [
                    '${i['medication_name'] ?? ''}',
                    '${i['lot_number'] ?? '-'}',
                    '${i['system_qty'] ?? 0}',
                    '${i['counted_qty'] ?? 0}',
                    (_asDouble(i['gap']) > 0)
                        ? '+${i['gap']}'
                        : '${i['gap'] ?? 0}',
                  ])
              .toList(),
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold),
          cellAlignment: pw.Alignment.centerLeft,
        ),
      ],
    ));
    try {
      await Printing.layoutPdf(onLayout: (_) => pdf.save());
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Export PDF impossible sur cet appareil.'),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    if (_loadingDetail) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Retour',
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: () => setState(() {
              _loadingDetail = false;
              _detail = null;
            }),
          ),
          title: const Text('Inventaire'),
        ),
        body: const AppLoadingState(message: 'Chargement de l\'inventaire…'),
      );
    }
    if (_detail != null) return _buildDetail(tokens);
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        leading: const ShellBackButton(),
        title: const Text('Inventaire physique'),
        actions: [
          IconButton(
              tooltip: 'Nouvelle session',
              icon: Icon(Icons.add_circle_outline_rounded,
                  color: tokens.goldText),
              onPressed: _newSession),
          IconButton(
              tooltip: 'Actualiser',
              icon: Icon(Icons.refresh_rounded, color: tokens.goldText),
              onPressed: _loading ? null : _load),
        ],
      ),
      body: _loading
          ? const AppLoadingState(message: 'Chargement des inventaires…')
          : _error != null
              ? AppEmptyState(
                  title: 'Impossible de charger les inventaires',
                  message: _error,
                  icon: Icons.cloud_off_rounded,
                  action: _load,
                  actionText: 'Réessayer',
                )
              : _sessions.isEmpty
                  ? AppEmptyState(
                      title: 'Aucun inventaire',
                      message: 'Démarrez une première session de comptage.',
                      icon: Icons.fact_check_outlined,
                      action: _newSession,
                      actionText: 'Nouvelle session',
                    )
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: ListView.builder(
                        padding: const EdgeInsets.all(12),
                        itemCount: _sessions.length,
                        itemBuilder: (context, i) {
                          final s = _sessions[i];
                          final branches = s['branches'];
                          final branchName = branches is Map
                              ? '${branches['name'] ?? 'Succursale'}'
                              : '${s['branch_name'] ?? 'Succursale'}';
                          final status = '${s['status'] ?? ''}';
                          final isOpen = status == 'open';
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: GlassCard(
                              padding: const EdgeInsets.all(14),
                              onTap: () => _openDetail('${s['id']}'),
                              child: Row(
                                children: [
                                  Container(
                                    width: 40,
                                    height: 40,
                                    decoration: BoxDecoration(
                                      color: (isOpen
                                              ? tokens.goldText
                                              : tokens.successText)
                                          .withValues(alpha: 0.12),
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Icon(
                                      Icons.fact_check_outlined,
                                      color: isOpen
                                          ? tokens.goldText
                                          : tokens.successText,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          branchName,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: tokens.titleSmall.copyWith(
                                              color: tokens.textPrimary),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          _fmtDate(s['started_at']),
                                          style: tokens.bodySmall.copyWith(
                                              color: tokens.textSecondary),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  _StatusChip(
                                    label: _statusLabel(s['status']),
                                    color: isOpen
                                        ? tokens.goldText
                                        : tokens.successText,
                                  ),
                                  const SizedBox(width: 4),
                                  Icon(Icons.chevron_right_rounded,
                                      color: tokens.goldText),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
    );
  }

  Widget _buildDetail(PharmaTokensHelper tokens) {
    final detail = _detail!;
    final items = _asMaps(detail['items']);
    final open = detail['status'] == 'open';
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        leading: IconButton(
            tooltip: 'Retour à la liste',
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: () => setState(() => _detail = null)),
        title: Text(
          'Inventaire · ${detail['branch_name'] ?? ''}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
              tooltip: 'Scanner pour compter',
              icon: Icon(Icons.qr_code_scanner_rounded,
                  color: tokens.goldText),
              onPressed: open ? _scanCount : null),
          IconButton(
              tooltip: 'Export PDF',
              icon: const Icon(Icons.picture_as_pdf_rounded),
              onPressed: items.isEmpty ? null : _exportPdf),
          if (open)
            IconButton(
              tooltip: 'Valider les ajustements',
              icon: Icon(Icons.check_circle_outline_rounded,
                  color: tokens.successText),
              onPressed: _validating ? null : _validate,
            ),
        ],
      ),
      body: items.isEmpty
          ? const AppEmptyState(
              title: 'Aucun article',
              message: 'Le stock de cette succursale est vide.',
              icon: Icons.inventory_2_outlined,
            )
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                  child: _buildGapSummary(items),
                ),
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: () => _openDetail('${detail['id']}'),
                    child: ListView.builder(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                      itemCount: items.length,
                      itemBuilder: (context, i) => _buildItemCard(
                        items[i],
                        open: open,
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildGapSummary(List<Map<String, dynamic>> items) {
    final tokens = context.tokens;
    var systemTotal = 0.0;
    var countedTotal = 0.0;
    var gapCount = 0;
    for (final it in items) {
      systemTotal += _asDouble(it['system_qty']);
      countedTotal += _asDouble(it['counted_qty']);
      if (_asDouble(it['gap']) != 0) gapCount++;
    }
    final gap = countedTotal - systemTotal;
    final pills = <(String, String, Color)>[
      ('Articles', '${items.length}', tokens.textPrimary),
      ('Stock système', _fmtNum(systemTotal), tokens.textPrimary),
      ('Stock physique', _fmtNum(countedTotal), tokens.textPrimary),
      ('Écart total', '${gap > 0 ? '+' : ''}${_fmtNum(gap)}',
          gap == 0 ? tokens.textSecondary : (gap > 0 ? tokens.successText : tokens.dangerText)),
      ('Lignes en écart', '$gapCount', tokens.textPrimary),
    ];
    return GlassCard(
      padding: const EdgeInsets.all(12),
      child: Wrap(
        spacing: 16,
        runSpacing: 8,
        children: [
          for (final (label, value, color) in pills)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(label,
                    style: tokens.bodySmall
                        .copyWith(color: tokens.textSecondary)),
                Text(value,
                    style: tokens.titleSmall
                        .copyWith(color: color, fontWeight: FontWeight.w800)),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildItemCard(Map<String, dynamic> it, {required bool open}) {
    final tokens = context.tokens;
    final gap = _asDouble(it['gap']);
    final gapColor = gap == 0
        ? tokens.textSecondary
        : gap > 0
            ? tokens.successText
            : tokens.dangerText;
    final name = '${it['medication_name'] ?? 'Produit'}';
    final lot = it['lot_number'];
    final expiry = it['expiry_date'];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: GlassCard(
        padding: const EdgeInsets.all(12),
        onTap: open ? () => _countDialog(it) : null,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: tokens.bodyMedium.copyWith(
                      color: tokens.textPrimary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Système : ${_fmtNum(it['system_qty'])} · Physique : ${_fmtNum(it['counted_qty'])}',
                    style:
                        tokens.bodySmall.copyWith(color: tokens.textSecondary),
                  ),
                  if (lot != null || expiry != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      'Lot ${lot ?? '—'} · Péremption ${expiry == null ? '—' : _fmtDate(expiry)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tokens.bodySmall
                          .copyWith(color: tokens.textSecondary),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: gapColor.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: gapColor.withValues(alpha: 0.5)),
              ),
              child: Text(
                gap > 0 ? '+${_fmtNum(gap)}' : _fmtNum(gap),
                style: TextStyle(
                    color: gapColor,
                    fontWeight: FontWeight.w800,
                    fontSize: 14),
              ),
            ),
            if (open) ...[
              const SizedBox(width: 4),
              Icon(Icons.edit_outlined, size: 18, color: tokens.goldText),
            ],
          ],
        ),
      ),
    );
  }
}

class _InventoryCountDialog extends StatefulWidget {
  const _InventoryCountDialog({
    required this.name,
    required this.systemQty,
    required this.initialQty,
  });

  final String name;
  final double systemQty;
  final double initialQty;

  @override
  State<_InventoryCountDialog> createState() => _InventoryCountDialogState();
}

class _InventoryCountDialogState extends State<_InventoryCountDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(
      text: _InventoryPageState._fmtNum(widget.initialQty),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AlertDialog(
      title: Text(
        widget.name,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Stock système : ${_InventoryPageState._fmtNum(widget.systemQty)}',
                style: tokens.bodyMedium.copyWith(color: tokens.textSecondary),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _controller,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Quantité physique',
                ),
                onSubmitted: (_) => Navigator.pop(context, _controller.text),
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
          onPressed: () => Navigator.pop(context, _controller.text),
          child: const Text('Enregistrer'),
        ),
      ],
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(label,
          style: TextStyle(
              color: color, fontSize: 12, fontWeight: FontWeight.w700)),
    );
  }
}
