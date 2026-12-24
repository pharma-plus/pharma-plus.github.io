/// ========================================================================
/// PHARMA+ — SUPER ADMIN : CRM & SUPPORT
/// Prospects, tickets support et factures — routes Edge réelles :
/// /superadmin/prospects, /superadmin/tickets, /superadmin/invoices.
/// Lecture + création uniquement (aucune route de modification/suppression
/// n'existe côté Edge : aucun bouton inerte n'est affiché).
/// ========================================================================
import 'package:flutter/material.dart';

import '../../core/services/api_client.dart';
import '../../core/services/api_list.dart';
import 'sa_theme.dart';

class CRMSupportPage extends StatefulWidget {
  const CRMSupportPage({super.key});

  @override
  State<CRMSupportPage> createState() => _CRMSupportPageState();
}

class _CRMSupportPageState extends State<CRMSupportPage> {
  String _tab = 'prospects';
  bool _loading = true;
  String? _error;
  String _query = '';
  Map<String, dynamic>? _stats;
  List<Map<String, dynamic>> _prospects = [];
  List<Map<String, dynamic>> _tickets = [];
  List<Map<String, dynamic>> _invoices = [];
  List<Map<String, dynamic>> _pharmacies = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = _prospects.isEmpty && _tickets.isEmpty && _invoices.isEmpty;
      _error = null;
    });
    final results = await Future.wait([
      ApiClient.instance.get('/superadmin/dashboard-stats'),
      ApiClient.instance.get('/superadmin/prospects'),
      ApiClient.instance.get('/superadmin/tickets'),
      ApiClient.instance.get('/superadmin/invoices'),
      ApiClient.instance.get('/superadmin/pharmacies'),
    ]);
    if (!mounted) return;
    final failed = [results[1], results[2], results[3]]
        .where((r) => !r.success)
        .toList();
    setState(() {
      if (results[0].success && results[0].data is Map) {
        _stats = Map<String, dynamic>.from(results[0].data as Map);
      }
      _prospects = ApiList.of(results[1].data);
      _tickets = ApiList.of(results[2].data);
      _invoices = ApiList.of(results[3].data);
      _pharmacies = ApiList.of(results[4].data);
      _loading = false;
      _error = failed.isEmpty
          ? null
          : (failed.first.error?.readableMessage ?? 'Erreur de chargement');
    });
  }

  List<Map<String, dynamic>> _filter(List<Map<String, dynamic>> rows) {
    final q = _query.toLowerCase();
    if (q.isEmpty) return rows;
    return rows.where((r) {
      return r.values.any((v) => '$v'.toLowerCase().contains(q));
    }).toList();
  }

  Future<void> _create(String kind) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => switch (kind) {
        'prospect' => const _ProspectDialog(),
        'ticket' => _TicketDialog(pharmacies: _pharmacies),
        _ => _InvoiceDialog(pharmacies: _pharmacies),
      },
    );
    if (saved == true && mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    final stats = _stats ?? const {};
    final kpis = [
      ('Pharmacies', saNumber((stats['pharmacies'] as Map?)?['total'] ?? 0),
          Icons.local_pharmacy_outlined, SaColors.gold),
      ('Prospects', saNumber(stats['prospects'] ?? 0),
          Icons.person_search_outlined, SaColors.info),
      ('Tickets', saNumber(stats['tickets'] ?? 0),
          Icons.support_agent_outlined, SaColors.warning),
      ('Licences actives', saNumber(stats['activeLicenses'] ?? 0),
          Icons.workspace_premium_outlined, SaColors.emerald),
    ];
    final rows = _filter(switch (_tab) {
      'prospects' => _prospects,
      'tickets' => _tickets,
      _ => _invoices,
    });
    final createLabel = switch (_tab) {
      'prospects' => 'Nouveau prospect',
      'tickets' => 'Nouveau ticket',
      _ => 'Nouvelle facture',
    };

    return Column(
      children: [
        Expanded(
          child: RefreshIndicator(
            color: SaColors.emerald,
            backgroundColor: SaColors.surface,
            onRefresh: _load,
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 12,
                    runSpacing: 10,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      const Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Relation client',
                            style: TextStyle(
                              color: SaColors.text,
                              fontSize: 20,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          SizedBox(height: 3),
                          Text(
                            'Prospects, tickets support et factures consolidés',
                            style: TextStyle(
                              color: SaColors.textMuted,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                      SaPrimaryButton(
                        label: createLabel,
                        icon: Icons.add,
                        onPressed: () => _create(_tab == 'prospects'
                            ? 'prospect'
                            : _tab == 'tickets'
                                ? 'ticket'
                                : 'invoice'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      for (final k in kpis)
                        SizedBox(
                          width: 170,
                          child: SaKpiCard(
                            label: k.$1,
                            value: k.$2,
                            icon: k.$3,
                            accent: k.$4,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _TabChip(
                        label: 'Prospects (${_prospects.length})',
                        icon: Icons.person_search_outlined,
                        active: _tab == 'prospects',
                        onTap: () => setState(() => _tab = 'prospects'),
                      ),
                      _TabChip(
                        label: 'Tickets (${_tickets.length})',
                        icon: Icons.support_agent_outlined,
                        active: _tab == 'tickets',
                        onTap: () => setState(() => _tab = 'tickets'),
                      ),
                      _TabChip(
                        label: 'Factures (${_invoices.length})',
                        icon: Icons.receipt_long_outlined,
                        active: _tab == 'invoices',
                        onTap: () => setState(() => _tab = 'invoices'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    onChanged: (v) => setState(() => _query = v.trim()),
                    decoration: const InputDecoration(
                      hintText: 'Rechercher dans la liste',
                      prefixIcon: Icon(Icons.search, color: SaColors.textMuted),
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: SaPill(
                        label: _error!,
                        color: SaColors.danger,
                        icon: Icons.error_outline,
                      ),
                    ),
                  if (_loading)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 40),
                      child: SaLoading(label: 'Chargement du CRM…'),
                    )
                  else if (rows.isEmpty)
                    SaCard(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: SaEmptyState(
                        icon: Icons.inbox_outlined,
                        title: 'Aucun élément',
                        message: _query.isEmpty
                            ? 'Créez un premier enregistrement avec le bouton ci-dessus.'
                            : 'Aucun résultat pour cette recherche.',
                      ),
                    )
                  else
                    ...rows.map(_rowForTab),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _rowForTab(Map<String, dynamic> r) {
    if (_tab == 'prospects') {
      return _CrmRow(
        icon: Icons.person_outline,
        color: SaColors.info,
        title: '${r['name'] ?? 'Prospect'}',
        subtitle: [
          if (r['company'] != null && '${r['company']}'.isNotEmpty)
            '${r['company']}',
          if (r['email'] != null && '${r['email']}'.isNotEmpty) '${r['email']}',
          if (r['phone'] != null && '${r['phone']}'.isNotEmpty) '${r['phone']}',
        ].join(' · '),
        trailing: saMoney(r['estimated_value'] ?? 0),
        pillLabel: '${r['status'] ?? 'new'}',
        pillColor: SaColors.info,
        onTap: () => _showDetail('Prospect', r),
      );
    }
    if (_tab == 'tickets') {
      final status = '${r['status'] ?? 'open'}';
      final color = status == 'open'
          ? SaColors.warning
          : (status == 'resolved' || status == 'closed')
              ? SaColors.emerald
              : SaColors.info;
      return _CrmRow(
        icon: Icons.support_agent_outlined,
        color: color,
        title: '${r['subject'] ?? 'Ticket'}',
        subtitle:
            '${r['pharmacy_name'] ?? 'Pharmacie inconnue'} · priorité ${r['priority'] ?? '—'} · ${saDate(r['created_at'])}',
        trailing: '',
        pillLabel: status,
        pillColor: color,
        onTap: () => _showDetail('Ticket', r),
      );
    }
    final status = '${r['status'] ?? 'unpaid'}';
    final color = status == 'paid' ? SaColors.emerald : SaColors.warning;
    return _CrmRow(
      icon: Icons.receipt_long_outlined,
      color: SaColors.gold,
      title: 'Facture ${r['number'] ?? '—'}',
      subtitle:
          '${r['pharmacy_name'] ?? 'Pharmacie inconnue'} · ${saDate(r['created_at'])}',
      trailing: saMoney(r['total'] ?? r['amount'] ?? 0),
      pillLabel: status,
      pillColor: color,
      onTap: () => _showDetail('Facture', r),
    );
  }

  void _showDetail(String title, Map<String, dynamic> r) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.8,
        ),
        decoration: const BoxDecoration(
          color: SaColors.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
          border: Border.fromBorderSide(BorderSide(color: SaColors.border)),
        ),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: const TextStyle(
                          color: SaColors.text,
                          fontSize: 18,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close, color: SaColors.textMuted),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ...r.entries.map(
                  (e) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 130,
                          child: Text(
                            e.key,
                            style: const TextStyle(
                              color: SaColors.textMuted,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            '${e.value}',
                            style: const TextStyle(
                              color: SaColors.textSoft,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                      ],
                    ),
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

class _CrmRow extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final String trailing;
  final String pillLabel;
  final Color pillColor;
  final VoidCallback onTap;
  const _CrmRow({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.trailing,
    required this.pillLabel,
    required this.pillColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return SaCard(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(13),
      onTap: onTap,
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
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: SaColors.text,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: SaColors.textMuted,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              SaPill(label: pillLabel, color: pillColor, dense: true),
              if (trailing.isNotEmpty) ...[
                const SizedBox(height: 5),
                Text(
                  trailing,
                  style: const TextStyle(
                    color: SaColors.text,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _TabChip extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;
  const _TabChip({
    required this.label,
    required this.icon,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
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
            Icon(icon,
                size: 15, color: active ? SaColors.emerald : SaColors.textMuted),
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

class _ProspectDialog extends StatefulWidget {
  const _ProspectDialog();

  @override
  State<_ProspectDialog> createState() => _ProspectDialogState();
}

class _ProspectDialogState extends State<_ProspectDialog> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _company = TextEditingController();
  final _email = TextEditingController();
  final _phone = TextEditingController();
  final _value = TextEditingController();
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    _company.dispose();
    _email.dispose();
    _phone.dispose();
    _value.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() => _saving = true);
    final r = await ApiClient.instance.post('/superadmin/prospects', body: {
      'name': _name.text.trim(),
      'company': _company.text.trim().isEmpty ? null : _company.text.trim(),
      'email': _email.text.trim().isEmpty ? null : _email.text.trim(),
      'phone': _phone.text.trim().isEmpty ? null : _phone.text.trim(),
      'estimated_value':
          double.tryParse(_value.text.trim().replaceAll(',', '.')) ?? 0,
    });
    if (!mounted) return;
    setState(() => _saving = false);
    if (r.success) {
      Navigator.pop(context, true);
    } else {
      _snack(context, r.error?.readableMessage ?? 'Création impossible');
    }
  }

  @override
  Widget build(BuildContext context) {
    return _DialogShell(
      title: 'Nouveau prospect',
      saving: _saving,
      onSave: _save,
      child: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _name,
              validator: (v) =>
                  (v == null || v.trim().isEmpty) ? 'Nom requis' : null,
              decoration: const InputDecoration(labelText: 'Nom *'),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _company,
              decoration: const InputDecoration(labelText: 'Société'),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(labelText: 'Email'),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _phone,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(labelText: 'Téléphone'),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _value,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration:
                  const InputDecoration(labelText: 'Valeur estimée (MAD)'),
            ),
          ],
        ),
      ),
    );
  }
}

class _TicketDialog extends StatefulWidget {
  final List<Map<String, dynamic>> pharmacies;
  const _TicketDialog({required this.pharmacies});

  @override
  State<_TicketDialog> createState() => _TicketDialogState();
}

class _TicketDialogState extends State<_TicketDialog> {
  final _formKey = GlobalKey<FormState>();
  final _subject = TextEditingController();
  final _description = TextEditingController();
  String? _pharmacyId;
  String _priority = 'medium';
  bool _saving = false;

  @override
  void dispose() {
    _subject.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    if (_pharmacyId == null) {
      _snack(context, 'Sélectionnez une pharmacie');
      return;
    }
    setState(() => _saving = true);
    final r = await ApiClient.instance.post('/superadmin/tickets', body: {
      'subject': _subject.text.trim(),
      'description': _description.text.trim().isEmpty
          ? null
          : _description.text.trim(),
      'pharmacy_id': _pharmacyId,
      'priority': _priority,
    });
    if (!mounted) return;
    setState(() => _saving = false);
    if (r.success) {
      Navigator.pop(context, true);
    } else {
      _snack(context, r.error?.readableMessage ?? 'Création impossible');
    }
  }

  @override
  Widget build(BuildContext context) {
    return _DialogShell(
      title: 'Nouveau ticket support',
      saving: _saving,
      onSave: _save,
      child: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.pharmacies.isEmpty)
              const Padding(
                padding: EdgeInsets.only(bottom: 10),
                child: SaPill(
                  label: 'Aucune pharmacie disponible',
                  color: SaColors.warning,
                ),
              ),
            DropdownButtonFormField<String>(
              initialValue: _pharmacyId,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Pharmacie *'),
              items: widget.pharmacies
                  .map((p) => DropdownMenuItem<String>(
                        value: '${p['id']}',
                        child: Text(
                          '${p['name']} (${p['slug']})',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ))
                  .toList(),
              onChanged: (v) => setState(() => _pharmacyId = v),
              validator: (v) => v == null ? 'Pharmacie requise' : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _subject,
              validator: (v) =>
                  (v == null || v.trim().isEmpty) ? 'Sujet requis' : null,
              decoration: const InputDecoration(labelText: 'Sujet *'),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _description,
              maxLines: 3,
              decoration: const InputDecoration(labelText: 'Description'),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _priority,
              decoration: const InputDecoration(labelText: 'Priorité'),
              items: const [
                DropdownMenuItem(value: 'low', child: Text('Basse')),
                DropdownMenuItem(value: 'medium', child: Text('Moyenne')),
                DropdownMenuItem(value: 'high', child: Text('Haute')),
                DropdownMenuItem(value: 'urgent', child: Text('Urgente')),
              ],
              onChanged: (v) => setState(() => _priority = v ?? 'medium'),
            ),
          ],
        ),
      ),
    );
  }
}

class _InvoiceDialog extends StatefulWidget {
  final List<Map<String, dynamic>> pharmacies;
  const _InvoiceDialog({required this.pharmacies});

  @override
  State<_InvoiceDialog> createState() => _InvoiceDialogState();
}

class _InvoiceDialogState extends State<_InvoiceDialog> {
  final _formKey = GlobalKey<FormState>();
  final _number = TextEditingController();
  final _amount = TextEditingController();
  String? _pharmacyId;
  String _status = 'unpaid';
  bool _saving = false;

  @override
  void dispose() {
    _number.dispose();
    _amount.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    if (_pharmacyId == null) {
      _snack(context, 'Sélectionnez une pharmacie');
      return;
    }
    setState(() => _saving = true);
    final r = await ApiClient.instance.post('/superadmin/invoices', body: {
      'number': _number.text.trim(),
      'pharmacy_id': _pharmacyId,
      'amount': double.tryParse(_amount.text.trim().replaceAll(',', '.')) ?? 0,
      'status': _status,
    });
    if (!mounted) return;
    setState(() => _saving = false);
    if (r.success) {
      Navigator.pop(context, true);
    } else {
      _snack(context, r.error?.readableMessage ?? 'Création impossible');
    }
  }

  @override
  Widget build(BuildContext context) {
    return _DialogShell(
      title: 'Nouvelle facture',
      saving: _saving,
      onSave: _save,
      child: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<String>(
              initialValue: _pharmacyId,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Pharmacie *'),
              items: widget.pharmacies
                  .map((p) => DropdownMenuItem<String>(
                        value: '${p['id']}',
                        child: Text(
                          '${p['name']} (${p['slug']})',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ))
                  .toList(),
              onChanged: (v) => setState(() => _pharmacyId = v),
              validator: (v) => v == null ? 'Pharmacie requise' : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _number,
              validator: (v) =>
                  (v == null || v.trim().isEmpty) ? 'Numéro requis' : null,
              decoration: const InputDecoration(labelText: 'Numéro *'),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _amount,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              validator: (v) {
                final n = double.tryParse((v ?? '').trim().replaceAll(',', '.'));
                if (n == null || n <= 0) return 'Montant valide requis';
                return null;
              },
              decoration: const InputDecoration(labelText: 'Montant (MAD) *'),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _status,
              decoration: const InputDecoration(labelText: 'Statut'),
              items: const [
                DropdownMenuItem(value: 'unpaid', child: Text('Impayée')),
                DropdownMenuItem(value: 'paid', child: Text('Payée')),
                DropdownMenuItem(value: 'cancelled', child: Text('Annulée')),
              ],
              onChanged: (v) => setState(() => _status = v ?? 'unpaid'),
            ),
          ],
        ),
      ),
    );
  }
}

class _DialogShell extends StatelessWidget {
  final String title;
  final Widget child;
  final bool saving;
  final VoidCallback onSave;
  const _DialogShell({
    required this.title,
    required this.child,
    required this.saving,
    required this.onSave,
  });

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: SaColors.surface,
      insetPadding: const EdgeInsets.all(16),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: SaColors.border),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  color: SaColors.text,
                  fontSize: 17,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 14),
              child,
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: SaSecondaryButton(
                      label: 'Annuler',
                      icon: Icons.close,
                      onPressed:
                          saving ? null : () => Navigator.pop(context, false),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SaPrimaryButton(
                      label: 'Créer',
                      icon: Icons.check,
                      loading: saving,
                      onPressed: onSave,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

void _snack(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(message)),
  );
}
