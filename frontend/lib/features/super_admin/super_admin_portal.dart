/// ========================================================================
/// PHARMA+ — SUPER ADMIN : PHARMACIES (cycle de vie complet)
/// Liste réelle (/superadmin/pharmacies), création (/pharmacies),
/// suspension, archivage, restauration, suppression protégée.
/// ========================================================================
import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/services/api_client.dart';
import '../../core/services/api_list.dart';
import 'sa_theme.dart';

class SuperAdminPortal extends StatefulWidget {
  const SuperAdminPortal({super.key});

  @override
  State<SuperAdminPortal> createState() => _SuperAdminPortalState();
}

class _SuperAdminPortalState extends State<SuperAdminPortal> {
  Map<String, dynamic>? _stats;
  List<Map<String, dynamic>> _pharmacies = [];
  bool _loading = true;
  String? _error;
  String _query = '';
  String _status = 'all';
  Timer? _searchDebounce;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = _pharmacies.isEmpty;
        _error = null;
      });
    }
    final results = await Future.wait([
      ApiClient.instance.get('/superadmin/dashboard-stats'),
      ApiClient.instance.get('/superadmin/pharmacies'),
    ]);
    if (!mounted) return;
    final statsRes = results[0];
    final listRes = results[1];
    if (!listRes.success) {
      setState(() {
        _loading = false;
        if (_pharmacies.isEmpty) {
          _error = listRes.error?.readableMessage ?? 'Erreur de chargement';
        }
      });
      return;
    }
    setState(() {
      if (statsRes.success && statsRes.data is Map) {
        _stats = Map<String, dynamic>.from(statsRes.data as Map);
      }
      _pharmacies = ApiList.of(listRes.data);
      _loading = false;
      _error = null;
    });
  }

  List<Map<String, dynamic>> get _filtered {
    final q = _query.toLowerCase();
    return _pharmacies.where((p) {
      final matchStatus = _status == 'all' || '${p['status']}' == _status;
      final matchQuery = q.isEmpty ||
          '${p['name'] ?? ''}'.toLowerCase().contains(q) ||
          '${p['slug'] ?? ''}'.toLowerCase().contains(q) ||
          '${p['city'] ?? ''}'.toLowerCase().contains(q) ||
          '${p['email'] ?? ''}'.toLowerCase().contains(q);
      return matchStatus && matchQuery;
    }).toList();
  }

  Future<void> _create() async {
    final created = await showDialog<dynamic>(
      context: context,
      builder: (_) => Dialog(
        backgroundColor: SaColors.surface,
        insetPadding: const EdgeInsets.all(16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: SaColors.border),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: const PharmacyForm(),
        ),
      ),
    );
    if (created == null || !mounted) return;
    final note = created is Map ? created['admin_note'] : null;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          note != null
              ? 'Pharmacie créée. Note administrateur : $note'
              : 'Pharmacie créée avec succès.',
        ),
      ),
    );
    _load();
  }

  Future<void> _openDetail(Map<String, dynamic> p) async {
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _PharmacyDetail(pharmacy: p),
    );
    if (changed == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const SaLoading(label: 'Chargement des pharmacies…');
    if (_error != null && _pharmacies.isEmpty) {
      return SaErrorView(message: _error!, onRetry: _load);
    }
    final ph = (_stats?['pharmacies'] as Map?) ?? const {};
    final counts = <String, int>{
      'all': _pharmacies.length,
      'active': (ph['active'] as num?)?.toInt() ??
          _pharmacies.where((p) => p['status'] == 'active').length,
      'trial': (ph['trial'] as num?)?.toInt() ??
          _pharmacies.where((p) => p['status'] == 'trial').length,
      'suspended': (ph['suspended'] as num?)?.toInt() ??
          _pharmacies.where((p) => p['status'] == 'suspended').length,
      'archived': (ph['archived'] as num?)?.toInt() ??
          _pharmacies.where((p) => p['status'] == 'archived').length,
    };
    final filtered = _filtered;

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final pad = w < 600 ? 12.0 : 20.0;
        final kpiCols = w >= 1180
            ? 5
            : w >= 860
                ? 3
                : w >= 560
                    ? 2
                    : 1;
        return RefreshIndicator(
          color: SaColors.emerald,
          backgroundColor: SaColors.surface,
          onRefresh: _load,
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.all(pad),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Portefeuille pharmacies',
                          style: TextStyle(
                            color: SaColors.text,
                            fontSize: 20,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${_pharmacies.length} compte${_pharmacies.length > 1 ? 's' : ''} chargé${_pharmacies.length > 1 ? 's' : ''} depuis /superadmin/pharmacies',
                          style: const TextStyle(
                            color: SaColors.textMuted,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                    SaPrimaryButton(
                      label: 'Nouvelle pharmacie',
                      icon: Icons.add_business_outlined,
                      onPressed: _create,
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                GridView.count(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  crossAxisCount: kpiCols,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  childAspectRatio: w < 560 ? 4.0 : (kpiCols == 1 ? 3.4 : 2.0),
                  children: [
                    SaKpiCard(
                      label: 'Total',
                      value: saNumber(counts['all']),
                      icon: Icons.local_pharmacy_outlined,
                      accent: SaColors.gold,
                      caption: 'Tous statuts confondus',
                    ),
                    SaKpiCard(
                      label: 'Actives',
                      value: saNumber(counts['active']),
                      icon: Icons.verified_outlined,
                      accent: SaColors.emerald,
                      caption: 'Accès complet',
                    ),
                    SaKpiCard(
                      label: 'En essai',
                      value: saNumber(counts['trial']),
                      icon: Icons.hourglass_bottom_outlined,
                      accent: SaColors.info,
                      caption: 'Statut trial',
                    ),
                    SaKpiCard(
                      label: 'Suspendues',
                      value: saNumber(counts['suspended']),
                      icon: Icons.block_outlined,
                      accent: SaColors.warning,
                      caption: 'Accès coupé, données conservées',
                    ),
                    SaKpiCard(
                      label: 'Archivées',
                      value: saNumber(counts['archived']),
                      icon: Icons.archive_outlined,
                      accent: SaColors.textMuted,
                      caption: 'Restaurables',
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                TextField(
                  onChanged: (v) {
                    _searchDebounce?.cancel();
                    _searchDebounce = Timer(const Duration(milliseconds: 200), () {
                      if (mounted) setState(() => _query = v.trim());
                    });
                  },
                  decoration: const InputDecoration(
                    hintText: 'Rechercher par nom, slug, ville ou email',
                    prefixIcon: Icon(Icons.search, color: SaColors.textMuted),
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final entry in const [
                      ('all', 'Toutes'),
                      ('active', 'Actives'),
                      ('trial', 'Essai'),
                      ('suspended', 'Suspendues'),
                      ('archived', 'Archivées'),
                    ])
                      _FilterPill(
                        label: entry.$2,
                        count: counts[entry.$1] ?? 0,
                        active: _status == entry.$1,
                        color: entry.$1 == 'all'
                            ? SaColors.gold
                            : saPharmacyStatusColor(entry.$1),
                        onTap: () => setState(() => _status = entry.$1),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                if (filtered.isEmpty)
                  SaCard(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: SaEmptyState(
                      icon: Icons.local_pharmacy_outlined,
                      title: _pharmacies.isEmpty
                          ? 'Aucune pharmacie'
                          : 'Aucun résultat',
                      message: _pharmacies.isEmpty
                          ? 'Créez la première pharmacie pour démarrer.'
                          : 'Ajustez la recherche ou le filtre de statut.',
                      action: _pharmacies.isEmpty
                          ? SaPrimaryButton(
                              label: 'Nouvelle pharmacie',
                              icon: Icons.add_business_outlined,
                              onPressed: _create,
                            )
                          : null,
                    ),
                  )
                else
                  ...filtered.map((p) => _PharmacyRow(
                        pharmacy: p,
                        onTap: () => _openDetail(p),
                      )),
                const SizedBox(height: 12),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _FilterPill extends StatelessWidget {
  final String label;
  final int count;
  final bool active;
  final Color color;
  final VoidCallback onTap;
  const _FilterPill({
    required this.label,
    required this.count,
    required this.active,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: active
              ? color.withValues(alpha: 0.18)
              : SaColors.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: active ? color.withValues(alpha: 0.5) : SaColors.border,
          ),
        ),
        child: Text(
          '$label ($count)',
          style: TextStyle(
            color: active ? color : SaColors.textSoft,
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class _PharmacyRow extends StatelessWidget {
  final Map<String, dynamic> pharmacy;
  final VoidCallback onTap;
  const _PharmacyRow({required this.pharmacy, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = pharmacy;
    final status = p['status']?.toString();
    final color = saPharmacyStatusColor(status);
    final licType = p['license_type']?.toString();
    final licExpiry = p['license_expiry']?.toString();
    return SaCard(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      onTap: onTap,
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [SaColors.goldSoft, SaColors.gold],
              ),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(
              Icons.local_pharmacy_outlined,
              color: Color(0xFF1A1F24),
              size: 22,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${p['name'] ?? 'Pharmacie'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: SaColors.text,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '@${p['slug'] ?? ''} · ${p['city'] ?? 'Ville non renseignée'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: SaColors.textMuted,
                    fontSize: 11.5,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    SaPill(
                      label: saPharmacyStatusLabel(status),
                      color: color,
                      dense: true,
                    ),
                    SaPill(
                      label: licType == null
                          ? 'Aucune licence'
                          : '${licType.toUpperCase()}${licExpiry != null ? ' · ${licExpiry.substring(0, 10)}' : ''}',
                      color: licType == null ? SaColors.textMuted : SaColors.gold,
                      dense: true,
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              _count(Icons.people_outline, '${p['nb_users'] ?? 0}'),
              const SizedBox(height: 4),
              _count(Icons.storefront_outlined, '${p['nb_branches'] ?? 0}'),
            ],
          ),
          const SizedBox(width: 6),
          const Icon(Icons.chevron_right, color: SaColors.textMuted, size: 20),
        ],
      ),
    );
  }

  Widget _count(IconData icon, String value) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: SaColors.textMuted),
        const SizedBox(width: 4),
        Text(
          value,
          style: const TextStyle(
            color: SaColors.textSoft,
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }
}

class PharmacyForm extends StatefulWidget {
  const PharmacyForm({super.key});

  @override
  State<PharmacyForm> createState() => _PharmacyFormState();
}

class _PharmacyFormState extends State<PharmacyForm> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _slug = TextEditingController();
  final _city = TextEditingController();
  final _phone = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _saving = false;
  bool _slugTouched = false;

  @override
  void dispose() {
    _name.dispose();
    _slug.dispose();
    _city.dispose();
    _phone.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  String _slugify(String input) {
    const map = {
      'à': 'a', 'â': 'a', 'ä': 'a', 'é': 'e', 'è': 'e', 'ê': 'e', 'ë': 'e',
      'î': 'i', 'ï': 'i', 'ô': 'o', 'ö': 'o', 'ù': 'u', 'û': 'u', 'ü': 'u',
      'ç': 'c', 'ñ': 'n',
    };
    final buf = StringBuffer();
    for (final ch in input.toLowerCase().trim().split('')) {
      final mapped = map[ch] ?? ch;
      if (RegExp(r'[a-z0-9]').hasMatch(mapped)) {
        buf.write(mapped);
      } else if (RegExp(r'[\s_-]').hasMatch(mapped)) {
        buf.write('-');
      }
    }
    return buf
        .toString()
        .replaceAll(RegExp('-+'), '-')
        .replaceAll(RegExp(r'^-|-$'), '');
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() => _saving = true);
    final body = <String, dynamic>{
      'name': _name.text.trim(),
      'slug': _slug.text.trim().toLowerCase(),
      'city': _city.text.trim().isEmpty ? null : _city.text.trim(),
      'phone': _phone.text.trim().isEmpty ? null : _phone.text.trim(),
    };
    if (_email.text.trim().isNotEmpty) {
      body['admin_email'] = _email.text.trim().toLowerCase();
      if (_password.text.isNotEmpty) body['admin_password'] = _password.text;
    }
    final result = await ApiClient.instance.post('/pharmacies', body: body);
    if (!mounted) return;
    setState(() => _saving = false);
    if (result.success) {
      Navigator.pop(
        context,
        result.data is Map ? Map<String, dynamic>.from(result.data as Map) : true,
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(result.error?.readableMessage ?? 'Création impossible'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Nouvelle pharmacie',
                style: TextStyle(
                  color: SaColors.text,
                  fontSize: 18,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'La licence s’attribue ensuite depuis « Abonnements & licences ».',
                style: TextStyle(color: SaColors.textMuted, fontSize: 11.5),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _name,
                textInputAction: TextInputAction.next,
                onChanged: (v) {
                  if (!_slugTouched) {
                    _slug.text = _slugify(v);
                  }
                },
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'Nom requis' : null,
                decoration: const InputDecoration(labelText: 'Nom'),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _slug,
                textInputAction: TextInputAction.next,
                onChanged: (_) => _slugTouched = true,
                validator: (v) {
                  final s = v?.trim() ?? '';
                  if (s.isEmpty) return 'Slug requis';
                  if (!RegExp(r'^[a-z0-9]+(?:-[a-z0-9]+)*$').hasMatch(s)) {
                    return 'Minuscules, chiffres et tirets uniquement';
                  }
                  return null;
                },
                decoration: const InputDecoration(labelText: 'Slug'),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _city,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(labelText: 'Ville'),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                textInputAction: TextInputAction.next,
                validator: (v) {
                  final s = v?.trim() ?? '';
                  if (s.isNotEmpty && s.replaceAll(RegExp(r'[^0-9+]'), '').length < 8) {
                    return 'Numéro invalide';
                  }
                  return null;
                },
                decoration: const InputDecoration(labelText: 'Téléphone'),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                textInputAction: TextInputAction.next,
                validator: (v) {
                  final s = v?.trim() ?? '';
                  if (s.isEmpty) return null;
                  if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(s)) {
                    return 'Email invalide';
                  }
                  return null;
                },
                decoration: const InputDecoration(
                  labelText: 'Email administrateur (optionnel)',
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _password,
                obscureText: true,
                validator: (v) {
                  final s = v ?? '';
                  if (s.isEmpty) return null;
                  if (_email.text.trim().isEmpty) {
                    return 'Renseignez d’abord l’email administrateur';
                  }
                  if (s.length < 8) return '8 caractères minimum';
                  return null;
                },
                decoration: const InputDecoration(
                  labelText: 'Mot de passe administrateur (optionnel)',
                ),
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  Expanded(
                    child: SaSecondaryButton(
                      label: 'Annuler',
                      icon: Icons.close,
                      onPressed:
                          _saving ? null : () => Navigator.pop(context),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SaPrimaryButton(
                      label: 'Créer',
                      icon: Icons.add_business_outlined,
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
    );
  }
}

class _PharmacyDetail extends StatefulWidget {
  final Map<String, dynamic> pharmacy;
  const _PharmacyDetail({required this.pharmacy});

  @override
  State<_PharmacyDetail> createState() => _PharmacyDetailState();
}

class _PharmacyDetailState extends State<_PharmacyDetail> {
  Map<String, dynamic>? _stats;
  List<Map<String, dynamic>> _activity = [];
  bool _loading = true;
  String? _error;
  bool _actionRunning = false;
  late String _status;

  String get _id => '${widget.pharmacy['id']}';

  @override
  void initState() {
    super.initState();
    _status = '${widget.pharmacy['status']}';
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final results = await Future.wait([
      ApiClient.instance.get('/pharmacies/$_id/stats'),
      ApiClient.instance
          .get('/pharmacies/$_id/activity', query: {'limit': 15}),
    ]);
    if (!mounted) return;
    if (!results[0].success) {
      setState(() {
        _loading = false;
        _error = results[0].error?.readableMessage ?? 'Erreur de chargement';
      });
      return;
    }
    setState(() {
      final d = results[0].data;
      _stats = d is Map ? Map<String, dynamic>.from(d) : null;
      _activity = results[1].success ? ApiList.of(results[1].data) : [];
      _loading = false;
    });
  }

  Future<bool> _confirm(String title, String message, {bool danger = false}) {
    return saConfirm(
      context,
      title: title,
      message: message,
      confirmLabel: danger ? 'Confirmer' : 'Valider',
      danger: danger,
    );
  }

  Future<void> _runAction({
    required String path,
    Map<String, dynamic>? body,
    required String successLabel,
  }) async {
    if (_actionRunning) return;
    setState(() => _actionRunning = true);
    final result =
        await ApiClient.instance.post(path, body: body ?? const {});
    if (!mounted) return;
    setState(() => _actionRunning = false);
    if (result.success) {
      final meta = result.meta;
      final revoked = meta?['revoked_sessions'];
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            revoked != null && (revoked is num) && revoked > 0
                ? '$successLabel · $revoked session(s) révoquée(s)'
                : successLabel,
          ),
        ),
      );
      Navigator.pop(context, true);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(result.error?.readableMessage ?? 'Action impossible'),
        ),
      );
    }
  }

  Future<void> _changeStatus(String next) async {
    final ok = await _confirm(
      next == 'suspended' ? 'Suspendre la pharmacie ?' : 'Activer la pharmacie ?',
      next == 'suspended'
          ? 'L’accès sera coupé et les sessions actives révoquées. Les données sont conservées.'
          : 'La pharmacie et ses utilisateurs retrouveront l’accès.',
    );
    if (!ok) return;
    await _runAction(
      path: '/pharmacies/$_id/status',
      body: {'status': next},
      successLabel: next == 'suspended'
          ? 'Pharmacie suspendue'
          : 'Pharmacie activée',
    );
  }

  Future<void> _archive() async {
    final ok = await _confirm(
      'Archiver la pharmacie ?',
      'Le compte devient inactif mais reste restaurable à tout moment. '
          'Les sessions actives seront révoquées.',
      danger: true,
    );
    if (!ok) return;
    await _runAction(
      path: '/pharmacies/$_id/archive',
      successLabel: 'Pharmacie archivée',
    );
  }

  Future<void> _restore() async {
    final ok = await _confirm(
      'Restaurer la pharmacie ?',
      'Le compte sera réactivé (statut active).',
    );
    if (!ok) return;
    await _runAction(
      path: '/pharmacies/$_id/restore',
      successLabel: 'Pharmacie restaurée',
    );
  }

  Future<void> _delete() async {
    final name = '${widget.pharmacy['name'] ?? ''}';
    final slug = '${widget.pharmacy['slug'] ?? ''}';
    final typed = await saPrompt(
      context,
      title: 'Suppression définitive',
      message:
          'Cette opération est irréversible côté accès : le statut passe à '
          '« deleted » et toutes les sessions sont révoquées. L’historique '
          'comptable est conservé (aucune purge SQL).\n\n'
          'Saisissez exactement le nom « $name » ou le slug « $slug ».',
      label: 'Nom ou slug exact',
      confirmLabel: 'Supprimer définitivement',
      danger: true,
    );
    if (typed == null || !mounted) return;
    final t = typed.trim();
    if (t != name && t != slug) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('La saisie ne correspond ni au nom ni au slug.'),
        ),
      );
      return;
    }
    await _runAction(
      path: '/pharmacies/$_id/delete',
      body: {'confirmText': t},
      successLabel: 'Pharmacie supprimée (historique conservé)',
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.pharmacy;
    final color = saPharmacyStatusColor(_status);
    final deletable = _status == 'trial' ||
        _status == 'suspended' ||
        _status == 'archived';
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.9,
      ),
      decoration: const BoxDecoration(
        color: SaColors.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        border: Border(
          top: BorderSide(color: SaColors.border),
          left: BorderSide(color: SaColors.border),
          right: BorderSide(color: SaColors.border),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              margin: const EdgeInsets.only(top: 10),
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: SaColors.border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              '${p['name'] ?? 'Pharmacie'}',
                              style: const TextStyle(
                                color: SaColors.text,
                                fontSize: 18,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                            SaPill(
                              label: saPharmacyStatusLabel(_status),
                              color: color,
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '@${p['slug'] ?? ''} · ${p['city'] ?? '—'} · ${p['phone'] ?? '—'}',
                          style: const TextStyle(
                            color: SaColors.textMuted,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context, false),
                    icon: const Icon(Icons.close, color: SaColors.textMuted),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: SaColors.border),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_loading)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 28),
                        child: SaLoading(label: 'Chargement des statistiques…'),
                      )
                    else if (_error != null)
                      SaErrorView(message: _error!, onRetry: _load)
                    else ...[
                      _statsGrid(),
                      const SizedBox(height: 16),
                      _actions(deletable),
                      const SizedBox(height: 20),
                      const SaSectionHeader(
                        title: 'Historique administratif',
                        subtitle: 'Dernières actions auditées (audit_logs)',
                      ),
                      const SizedBox(height: 10),
                      if (_activity.isEmpty)
                        const Text(
                          'Aucune action enregistrée pour cette pharmacie.',
                          style: TextStyle(
                            color: SaColors.textMuted,
                            fontSize: 12,
                          ),
                        )
                      else
                        ..._activity.map(_activityRow),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statsGrid() {
    final s = _stats ?? const {};
    final lic = (s['license'] as Map?) ?? const {};
    final tiles = [
      ('Utilisateurs', saNumber(s['users'] ?? 0), Icons.people_outline),
      ('Ventes clôturées', saNumber(s['sales'] ?? 0), Icons.receipt_long_outlined),
      ('Chiffre d’affaires', saMoney(s['revenue'] ?? 0), Icons.trending_up_outlined),
      (
        'Licence',
        lic.isEmpty
            ? 'Non attribuée'
            : '${lic['type'] ?? '—'} · ${lic['status'] ?? '—'}',
        Icons.workspace_premium_outlined,
      ),
      (
        'Expiration licence',
        lic['expiry_date'] != null
            ? saDate(lic['expiry_date'], withTime: false)
            : '—',
        Icons.event_outlined,
      ),
    ];
    return LayoutBuilder(builder: (context, c) {
      final cols = c.maxWidth >= 640 ? 3 : 2;
      return GridView.count(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        crossAxisCount: cols,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: c.maxWidth >= 640 ? 1.9 : 1.7,
        children: [
          for (final t in tiles)
            SaCard(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    children: [
                      SaIconBadge(icon: t.$3, color: SaColors.gold, size: 26),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          t.$1,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: SaColors.textMuted,
                            fontSize: 10.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    t.$2,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: SaColors.text,
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
        ],
      );
    });
  }

  Widget _actions(bool deletable) {
    final buttons = <Widget>[];
    if (_status == 'trial') {
      buttons.add(SaPrimaryButton(
        label: 'Activer',
        icon: Icons.check_circle_outline,
        loading: _actionRunning,
        onPressed: () => _changeStatus('active'),
      ));
      buttons.add(SaSecondaryButton(
        label: 'Suspendre',
        icon: Icons.block_outlined,
        color: SaColors.warning,
        onPressed: _actionRunning ? null : () => _changeStatus('suspended'),
      ));
      buttons.add(SaSecondaryButton(
        label: 'Archiver',
        icon: Icons.archive_outlined,
        onPressed: _actionRunning ? null : _archive,
      ));
    } else if (_status == 'active') {
      buttons.add(SaSecondaryButton(
        label: 'Suspendre',
        icon: Icons.block_outlined,
        color: SaColors.warning,
        onPressed: _actionRunning ? null : () => _changeStatus('suspended'),
      ));
      buttons.add(SaSecondaryButton(
        label: 'Archiver',
        icon: Icons.archive_outlined,
        onPressed: _actionRunning ? null : _archive,
      ));
    } else if (_status == 'suspended') {
      buttons.add(SaPrimaryButton(
        label: 'Réactiver',
        icon: Icons.check_circle_outline,
        loading: _actionRunning,
        onPressed: () => _changeStatus('active'),
      ));
      buttons.add(SaSecondaryButton(
        label: 'Archiver',
        icon: Icons.archive_outlined,
        onPressed: _actionRunning ? null : _archive,
      ));
    } else if (_status == 'archived') {
      buttons.add(SaPrimaryButton(
        label: 'Restaurer',
        icon: Icons.restore,
        loading: _actionRunning,
        onPressed: _restore,
      ));
    }
    if (deletable) {
      buttons.add(SaSecondaryButton(
        label: 'Supprimer',
        icon: Icons.delete_outline,
        color: SaColors.danger,
        onPressed: _actionRunning ? null : _delete,
      ));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(spacing: 10, runSpacing: 10, children: buttons),
        if (_status == 'active')
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              'Suppression définitive indisponible sur une pharmacie active : '
              'la suspendre ou l’archiver au préalable.',
              style: TextStyle(color: SaColors.textMuted, fontSize: 11),
            ),
          ),
        if (_status == 'deleted')
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              'Compte supprimé : accès révoqué, historique conservé.',
              style: TextStyle(color: SaColors.textMuted, fontSize: 11),
            ),
          ),
      ],
    );
  }

  Widget _activityRow(Map<String, dynamic> a) {
    final oldV = a['old_values'];
    final newV = a['new_values'];
    String? transition;
    if (oldV is Map && newV is Map && newV['status'] != null) {
      transition = '${oldV['status'] ?? '—'} → ${newV['status']}';
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SaIconBadge(
            icon: Icons.history,
            color: SaColors.gold,
            size: 30,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${a['action'] ?? 'action'}',
                  style: const TextStyle(
                    color: SaColors.text,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  [
                    if (transition != null) transition,
                    if (a['module'] != null) 'module ${a['module']}',
                    saDate(a['created_at']),
                  ].join(' · '),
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
    );
  }
}
