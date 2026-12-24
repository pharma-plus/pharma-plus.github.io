/// ========================================================================
/// PHARMA+ — SUPER ADMIN : ABONNEMENTS & LICENCES
/// Routes Edge réelles : GET/POST /licenses, POST /licenses/:id/status,
/// POST /licenses/:id/renew, GET /superadmin/pharmacies.
/// ========================================================================
import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/services/api_client.dart';
import '../../core/services/api_list.dart';
import 'sa_theme.dart';

class SubscriptionManagementPage extends StatefulWidget {
  const SubscriptionManagementPage({super.key});

  @override
  State<SubscriptionManagementPage> createState() =>
      _SubscriptionManagementPageState();
}

class _SubscriptionManagementPageState
    extends State<SubscriptionManagementPage> {
  List<Map<String, dynamic>> _licenses = [];
  List<Map<String, dynamic>> _pharmacies = [];
  bool _loading = true;
  String? _error;
  String _filterStatus = 'all';
  String _filterType = 'all';
  String _query = '';
  Timer? _debounce;

  static const _types = [
    'trial',
    'standard',
    'silver',
    'gold',
    'professional',
    'enterprise',
  ];

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _loadAll() async {
    setState(() {
      _loading = _licenses.isEmpty;
      _error = null;
    });
    final results = await Future.wait([
      ApiClient.instance.get('/licenses'),
      ApiClient.instance.get('/superadmin/pharmacies'),
    ]);
    if (!mounted) return;
    if (!results[0].success) {
      setState(() {
        _loading = false;
        _error = results[0].error?.readableMessage ?? 'Erreur de chargement';
      });
      return;
    }
    final pharmacies = results[1].success
        ? ApiList.of(results[1].data)
        : <Map<String, dynamic>>[];
    final nameById = {
      for (final p in pharmacies) '${p['id']}': '${p['name'] ?? p['slug'] ?? p['id']}',
    };
    final licenses = ApiList.of(results[0].data).map<Map<String, dynamic>>((l) {
      final copy = Map<String, dynamic>.from(l);
      copy['pharmacy_name'] ??= nameById['${l['pharmacy_id']}'] ?? 'Pharmacie';
      return copy;
    }).toList();
    setState(() {
      _licenses = licenses;
      _pharmacies = pharmacies;
      _loading = false;
      _error = null;
    });
  }

  Future<void> _createLicense() async {
    if (_pharmacies.isEmpty) {
      _snack('Créez d’abord une pharmacie.');
      return;
    }
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => LicenseFormDialog(pharmacies: _pharmacies),
    );
    if (saved == true && mounted) _loadAll();
  }

  Future<void> _toggleStatus(Map<String, dynamic> license, String next) async {
    final name = '${license['pharmacy_name'] ?? 'cette pharmacie'}';
    final ok = await saConfirm(
      context,
      title: next == 'suspended' ? 'Suspendre la licence ?' : 'Réactiver la licence ?',
      message: next == 'suspended'
          ? 'La licence de $name passera en statut suspendu.'
          : 'La licence de $name repassera en statut actif.',
    );
    if (!ok) return;
    final result = await ApiClient.instance
        .post('/licenses/${license['id']}/status', body: {'status': next});
    if (!mounted) return;
    if (result.success) {
      _snack('Statut de la licence mis à jour');
      _loadAll();
    } else {
      _snack(result.error?.readableMessage ?? 'Action impossible');
    }
  }

  Future<void> _renewLicense(Map<String, dynamic> license) async {
    final days = await showDialog<int>(
      context: context,
      builder: (_) => const RenewDialog(),
    );
    if (days == null || !mounted) return;
    final result = await ApiClient.instance
        .post('/licenses/${license['id']}/renew', body: {'days': days});
    if (!mounted) return;
    if (result.success) {
      final d = result.data;
      final expiry = d is Map ? d['expiry_date'] : null;
      _snack(
        expiry != null
            ? 'Licence renouvelée · nouvelle échéance ${'$expiry'.substring(0, 10)}'
            : 'Licence renouvelée',
      );
      _loadAll();
    } else {
      _snack(result.error?.readableMessage ?? 'Renouvellement impossible');
    }
  }

  void _snack(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  String _typeLabel(String? type) {
    if (type == null || type.isEmpty) return '—';
    return type.toUpperCase();
  }

  Color _statusColor(String? s) {
    switch (s) {
      case 'active':
        return SaColors.emerald;
      case 'suspended':
        return SaColors.warning;
      case 'expired':
        return SaColors.danger;
      case 'cancelled':
        return SaColors.textMuted;
      default:
        return SaColors.textSoft;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _licenses.isEmpty && _error == null) {
      return const SaLoading(label: 'Chargement des licences…');
    }
    final filtered = _licenses.where((l) {
      final q = _query.toLowerCase();
      final matchesStatus =
          _filterStatus == 'all' || l['status'] == _filterStatus;
      final matchesType = _filterType == 'all' || l['type'] == _filterType;
      final matchesQuery = q.isEmpty ||
          '${l['pharmacy_name'] ?? ''}'.toLowerCase().contains(q) ||
          '${l['type'] ?? ''}'.toLowerCase().contains(q);
      return matchesStatus && matchesType && matchesQuery;
    }).toList();

    return RefreshIndicator(
      color: SaColors.emerald,
      backgroundColor: SaColors.surface,
      onRefresh: _loadAll,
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
                      'Abonnements & licences',
                      style: TextStyle(
                        color: SaColors.text,
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    SizedBox(height: 3),
                    Text(
                      'Attribution, suspension et renouvellement réel des licences',
                      style: TextStyle(color: SaColors.textMuted, fontSize: 12),
                    ),
                  ],
                ),
                SaPrimaryButton(
                  label: 'Nouvelle licence',
                  icon: Icons.add_circle_outline,
                  onPressed: _createLicense,
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: SaPill(
                  label: _error!,
                  color: SaColors.danger,
                  icon: Icons.error_outline,
                ),
              ),
            _kpiRow(),
            const SizedBox(height: 14),
            TextField(
              onChanged: (v) {
                _debounce?.cancel();
                _debounce = Timer(const Duration(milliseconds: 250), () {
                  if (mounted) setState(() => _query = v.trim());
                });
              },
              decoration: const InputDecoration(
                hintText: 'Rechercher une pharmacie ou un type de licence',
                prefixIcon: Icon(Icons.search, color: SaColors.textMuted),
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _FilterButton(
                  label: 'Tous statuts',
                  active: _filterStatus == 'all',
                  color: SaColors.gold,
                  onTap: () => setState(() => _filterStatus = 'all'),
                ),
                for (final s in const ['active', 'suspended', 'expired', 'cancelled'])
                  _FilterButton(
                    label: s,
                    active: _filterStatus == s,
                    color: _statusColor(s),
                    onTap: () => setState(() => _filterStatus = s),
                  ),
                _FilterButton(
                  label: 'Tous types',
                  active: _filterType == 'all',
                  color: SaColors.gold,
                  onTap: () => setState(() => _filterType = 'all'),
                ),
                for (final t in _types)
                  _FilterButton(
                    label: t,
                    active: _filterType == t,
                    color: SaColors.info,
                    onTap: () => setState(() => _filterType = t),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            if (filtered.isEmpty)
              SaCard(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: SaEmptyState(
                  icon: Icons.workspace_premium_outlined,
                  title: _licenses.isEmpty
                      ? 'Aucune licence enregistrée'
                      : 'Aucun résultat',
                  message: _licenses.isEmpty
                      ? 'Attribuez une première licence à une pharmacie.'
                      : 'Ajustez la recherche ou les filtres.',
                  action: _licenses.isEmpty
                      ? SaPrimaryButton(
                          label: 'Nouvelle licence',
                          icon: Icons.add_circle_outline,
                          onPressed: _createLicense,
                        )
                      : null,
                ),
              )
            else
              ...filtered.map(_licenseCard),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  Widget _kpiRow() {
    final active = _licenses.where((l) => l['status'] == 'active').length;
    final suspended = _licenses.where((l) => l['status'] == 'suspended').length;
    final expired = _licenses.where((l) => l['status'] == 'expired').length;
    final gold = _licenses.where((l) => l['type'] == 'gold').length;
    final standard = _licenses.where((l) => l['type'] == 'standard').length;
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        _kpi('Total', saNumber(_licenses.length), SaColors.textSoft),
        _kpi('Actives', saNumber(active), SaColors.emerald),
        _kpi('Suspendues', saNumber(suspended), SaColors.warning),
        _kpi('Expirées', saNumber(expired), SaColors.danger),
        _kpi('STANDARD', saNumber(standard), SaColors.gold),
        _kpi('GOLD', saNumber(gold), SaColors.goldSoft),
      ],
    );
  }

  Widget _kpi(String label, String value, Color color) {
    return SizedBox(
      width: 130,
      child: SaCard(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: const TextStyle(color: SaColors.textMuted, fontSize: 10.5),
            ),
            const SizedBox(height: 3),
            Text(
              value,
              style: TextStyle(
                color: color,
                fontSize: 18,
                fontWeight: FontWeight.w900,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _licenseCard(Map<String, dynamic> license) {
    final status = '${license['status'] ?? 'active'}';
    final type = '${license['type'] ?? 'trial'}';
    final color = _statusColor(status);
    final expiry = license['expiry_date']?.toString();
    final isGold = type == 'gold';
    return SaCard(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      highlight: isGold,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SaIconBadge(
                icon: isGold
                    ? Icons.workspace_premium_outlined
                    : Icons.card_membership_outlined,
                color: isGold ? SaColors.gold : SaColors.info,
                size: 38,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${license['pharmacy_name'] ?? 'Pharmacie'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: SaColors.text,
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${_typeLabel(type)} · ${license['billing_cycle'] ?? '—'} · '
                      'échéance ${expiry != null && expiry.length >= 10 ? expiry.substring(0, 10) : '—'} · '
                      '${license['max_users'] ?? '—'} util. / ${license['max_branches'] ?? '—'} agence(s)',
                      style: const TextStyle(
                        color: SaColors.textMuted,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              SaPill(label: status, color: color, dense: true),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (status == 'active')
                SaSecondaryButton(
                  label: 'Suspendre',
                  icon: Icons.block_outlined,
                  color: SaColors.warning,
                  dense: true,
                  onPressed: () => _toggleStatus(license, 'suspended'),
                ),
              if (status == 'suspended')
                SaSecondaryButton(
                  label: 'Réactiver',
                  icon: Icons.check_circle_outline,
                  color: SaColors.emerald,
                  dense: true,
                  onPressed: () => _toggleStatus(license, 'active'),
                ),
              if (status != 'cancelled')
                SaSecondaryButton(
                  label: 'Renouveler',
                  icon: Icons.refresh,
                  color: SaColors.gold,
                  dense: true,
                  onPressed: () => _renewLicense(license),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _FilterButton extends StatelessWidget {
  final String label;
  final bool active;
  final Color color;
  final VoidCallback onTap;
  const _FilterButton({
    required this.label,
    required this.active,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(9),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: active ? color.withValues(alpha: 0.16) : SaColors.surface,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: active ? color.withValues(alpha: 0.45) : SaColors.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active ? color : SaColors.textSoft,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class LicenseFormDialog extends StatefulWidget {
  final List<Map<String, dynamic>> pharmacies;
  const LicenseFormDialog({required this.pharmacies});

  @override
  State<LicenseFormDialog> createState() => _LicenseFormDialogState();
}

class _LicenseFormDialogState extends State<LicenseFormDialog> {
  final _formKey = GlobalKey<FormState>();
  String? _pharmacyId;
  String _type = 'standard';
  String _billingCycle = 'monthly';
  late int _durationDays = 30;
  int _maxUsers = 3;
  int _maxBranches = 1;
  bool _saving = false;

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    if (_pharmacyId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Sélectionnez une pharmacie')),
      );
      return;
    }
    setState(() => _saving = true);
    final result = await ApiClient.instance.post('/licenses', body: {
      'pharmacy_id': _pharmacyId,
      'type': _type,
      'billing_cycle': _billingCycle,
      'duration_days': _durationDays,
      'max_users': _maxUsers,
      'max_branches': _maxBranches,
      'status': 'active',
      'modules': {},
    });
    if (!mounted) return;
    setState(() => _saving = false);
    if (result.success) {
      Navigator.pop(context, true);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(result.error?.readableMessage ?? 'Erreur')),
      );
    }
  }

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
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Nouvelle licence',
                  style: TextStyle(
                    color: SaColors.text,
                    fontSize: 17,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 14),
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
                DropdownButtonFormField<String>(
                  initialValue: _type,
                  decoration:
                      const InputDecoration(labelText: 'Type de licence'),
                  items: const [
                    DropdownMenuItem(value: 'trial', child: Text('ESSAI (trial)')),
                    DropdownMenuItem(
                        value: 'standard', child: Text('STANDARD')),
                    DropdownMenuItem(value: 'silver', child: Text('SILVER')),
                    DropdownMenuItem(value: 'gold', child: Text('GOLD')),
                    DropdownMenuItem(
                        value: 'professional', child: Text('PROFESSIONAL')),
                    DropdownMenuItem(
                        value: 'enterprise', child: Text('ENTERPRISE')),
                  ],
                  onChanged: (v) => setState(() => _type = v ?? 'standard'),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _billingCycle,
                  decoration:
                      const InputDecoration(labelText: 'Cycle de facturation'),
                  items: const [
                    DropdownMenuItem(value: 'monthly', child: Text('Mensuel')),
                    DropdownMenuItem(value: 'annual', child: Text('Annuel')),
                  ],
                  onChanged: (v) {
                    final cycle = v ?? 'monthly';
                    setState(() {
                      _billingCycle = cycle;
                      _durationDays = cycle == 'annual' ? 365 : 30;
                    });
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  key: ValueKey('duration-$_durationDays'),
                  initialValue: _durationDays.toString(),
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Durée (jours)',
                    helperText: 'Entre 1 et 3660 jours',
                  ),
                  validator: (v) {
                    final n = int.tryParse((v ?? '').trim());
                    if (n == null || n <= 0 || n > 3660) {
                      return 'Durée invalide';
                    }
                    return null;
                  },
                  onChanged: (v) => _durationDays = int.tryParse(v) ?? _durationDays,
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        initialValue: _maxUsers.toString(),
                        keyboardType: TextInputType.number,
                        decoration:
                            const InputDecoration(labelText: 'Utilisateurs max'),
                        onChanged: (v) =>
                            _maxUsers = int.tryParse(v) ?? _maxUsers,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextFormField(
                        initialValue: _maxBranches.toString(),
                        keyboardType: TextInputType.number,
                        decoration:
                            const InputDecoration(labelText: 'Agences max'),
                        onChanged: (v) =>
                            _maxBranches = int.tryParse(v) ?? _maxBranches,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: SaSecondaryButton(
                        label: 'Annuler',
                        icon: Icons.close,
                        onPressed:
                            _saving ? null : () => Navigator.pop(context, false),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: SaPrimaryButton(
                        label: 'Créer',
                        icon: Icons.add,
                        loading: _saving,
                        onPressed: _save,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class RenewDialog extends StatefulWidget {
  const RenewDialog();

  @override
  State<RenewDialog> createState() => _RenewDialogState();
}

class _RenewDialogState extends State<RenewDialog> {
  final _controller = TextEditingController(text: '30');
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final n = int.tryParse(_controller.text.trim());
    if (n == null || n <= 0 || n > 3660) {
      setState(() => _error = 'Entier entre 1 et 3660 requis');
      return;
    }
    Navigator.pop(context, n);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: SaColors.surface,
      title: const Text(
        'Renouveler la licence',
        style: TextStyle(
          color: SaColors.text,
          fontSize: 17,
          fontWeight: FontWeight.w900,
        ),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'La nouvelle échéance part de la date d’expiration actuelle si elle '
            'est future, sinon d’aujourd’hui.',
            style: TextStyle(color: SaColors.textMuted, fontSize: 12),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: 'Nombre de jours',
              errorText: _error,
            ),
            onSubmitted: (_) => _submit(),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            children: [
              for (final preset in const [30, 90, 365])
                SaSecondaryButton(
                  label: '$preset j',
                  dense: true,
                  onPressed: () => setState(() {
                    _controller.text = '$preset';
                    _error = null;
                  }),
                ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Annuler', style: TextStyle(color: SaColors.textSoft)),
        ),
        SaPrimaryButton(
          label: 'Renouveler',
          icon: Icons.refresh,
          onPressed: _submit,
        ),
      ],
    );
  }
}
