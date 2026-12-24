/// ============================================================
/// SUPER ADMIN — GESTION DES RÔLES ET PERMISSIONS
/// ============================================================

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'dart:async';

import '../../core/l10n/strings.dart';
import '../../core/services/api_client.dart';
import '../../core/services/api_list.dart';
import '../../core/services/auth_store.dart';
import '../../core/theme/colors.dart';
import '../../core/widgets/glass_card.dart';
import '../../core/widgets/gradient_button.dart';
import '../../core/widgets/shared/app_search_field.dart';
import '../../core/permissions/permissions.dart';
import '../../core/widgets/status_chip.dart';
import '../shell/shell_nav.dart';

/// Page de gestion des rôles et permissions (Super Admin)
class RoleManagementPage extends StatefulWidget {
  final bool embedded;
  const RoleManagementPage({super.key, this.embedded = false});

  @override
  State<RoleManagementPage> createState() => _RoleManagementPageState();
}

class _RoleManagementPageState extends State<RoleManagementPage> {
  final _bodyKey = GlobalKey<RoleManagementBodyState>();

  @override
  Widget build(BuildContext context) {
    final locale = context.watch<AuthStore>().locale;
    if (widget.embedded) {
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    S.t('roleManagement', locale),
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Actualiser',
                  onPressed: () => _bodyKey.currentState?.reload(),
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
          ),
          Expanded(child: RoleManagementBody(key: _bodyKey)),
        ],
      );
    }
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        leading: const ShellBackButton(),
        title: Text(S.t('roleManagement', locale)),
        actions: [
          // Unique bouton Créer (Partie D : pas de doublon FAB + barre,
          // largeur compacte, aligné à droite de la barre de recherche).
          IconButton(
            onPressed: () => _bodyKey.currentState?.reload(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: RoleManagementBody(key: _bodyKey),
    );
  }
}

/// Corps de la gestion des rôles : recherche, liste, création, édition,
/// permissions et suppression. Réutilisable :
///  - page autonome (RoleManagementPage) ;
///  - onglet « Rôles » du portail Super Admin (super_admin_crm_page).
class RoleManagementBody extends StatefulWidget {
  const RoleManagementBody({super.key});

  @override
  State<RoleManagementBody> createState() => RoleManagementBodyState();
}

class RoleManagementBodyState extends State<RoleManagementBody> {
  List<Map<String, dynamic>> _roles = [];
  bool _loading = true;
  String? _error;
  String? _searchQuery;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  /// Rechargement public : action « refresh » de la page autonome.
  void reload() => _load(reset: true);

  Future<void> _load({bool reset = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final r = await ApiClient.instance.get('/superadmin/roles', query: {
      'limit': 50,
      if (_searchQuery != null && _searchQuery!.isNotEmpty) 'q': _searchQuery!,
    });
    if (!mounted) return;
    if (!r.success) {
      setState(() {
        _loading = false;
        _error = r.error?.readableMessage ?? 'Erreur';
      });
      return;
    }
    setState(() {
      _roles = ApiList.of(r.data);
      _loading = false;
    });
  }

  void _onSearchChanged(String q) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      _searchQuery = q.trim();
      _load(reset: true);
    });
  }

  Future<void> _createRole() async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: RoleForm(role: null),
        ),
      ),
    );
    if (saved == true) {
      _load(reset: true);
    }
  }

  Future<void> _editRole(Map<String, dynamic> role) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 700),
          child: RoleForm(role: role),
        ),
      ),
    );
    if (saved == true) _load(reset: true);
  }

  Future<void> _deleteRole(Map<String, dynamic> role) async {
    final locale = context.read<AuthStore>().locale;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(S.t('deleteRole', locale)),
        content: Text('Supprimer le rôle "${role['name']}" ?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(S.t('cancel', locale))),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(S.t('delete', locale),
                  style: TextStyle(color: AppColors.danger))),
        ],
      ),
    );
    if (confirm != true) return;
    final r =
        await ApiClient.instance.delete('/superadmin/roles/${role['id']}');
    if (mounted) {
      if (r.success) {
        _load(reset: true);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(S.t('roleDeleted', locale))));
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(r.error?.readableMessage ?? 'Erreur')));
      }
    }
  }

  void _managePermissions(Map<String, dynamic> role) {
    showDialog(
      context: context,
      builder: (_) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900, maxHeight: 600),
          child: PermissionMatrixDialog(
              role: role, onSaved: () => _load(reset: true)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final locale = context.watch<AuthStore>().locale;
    // Partie D — un seul bouton de création : compact, aligné à droite,
    // intégré à la barre de recherche (plus de FAB étroitement doublé par
    // un autre bouton « Créer », plus de bouton surdimensionné).
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            Expanded(
              child: AppSearchField(
                hint: S.t('search', locale),
                onChanged: _onSearchChanged,
              ),
            ),
            const SizedBox(width: 12),
            FilledButton.icon(
              onPressed: _createRole,
              icon: const Icon(Icons.add, size: 18),
              label: Text(S.t('newRole', locale)),
              style: FilledButton.styleFrom(
                // Hauteur ≥44 px (le thème applique 48 px par défaut) : pas de
                // densité compacte qui réduirait la cible tactile.
                minimumSize: const Size(double.infinity, 48),
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
            ),
          ]),
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? Center(child: Text(_error!))
                  : _roles.isEmpty
                      ? RefreshIndicator(
                          onRefresh: () => _load(reset: true),
                          child: ListView(
                            physics: const AlwaysScrollableScrollPhysics(),
                            children: [
                              Padding(
                                padding: const EdgeInsets.all(32),
                                child:
                                    Center(child: Text(S.t('noRoles', locale))),
                              ),
                            ],
                          ),
                        )
                      : RefreshIndicator(
                          onRefresh: () => _load(reset: true),
                          child: ListView.builder(
                            padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                            itemCount: _roles.length,
                            itemBuilder: (context, i) {
                              final r = _roles[i];
                              return _RoleCard(
                                role: r,
                                onEdit: () => _editRole(r),
                                onPermissions: () => _managePermissions(r),
                                onDelete: () => _deleteRole(r),
                              );
                            },
                          ),
                        ),
        ),
      ],
    );
  }
}

/// Carte de rôle
class _RoleCard extends StatelessWidget {
  final Map<String, dynamic> role;
  final VoidCallback onEdit;
  final VoidCallback onPermissions;
  final VoidCallback onDelete;

  const _RoleCard({
    required this.role,
    required this.onEdit,
    required this.onPermissions,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final isSystem = role['is_system'] == true;
    final roleName = role['name']?.toString() ?? '';
    final roleDesc = role['description']?.toString() ?? '';
    final permissions = role['permissions'];
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: GlassCard(
        padding: const EdgeInsets.all(14),
        onTap: null,
        child: Row(children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              gradient: AppColors.goldGradient,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(Icons.admin_panel_settings,
                color: Color(0xFF3E2A00)),
          ),
          const SizedBox(width: 12),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Row(children: [
                  Expanded(
                      child: Text(roleName,
                          style: const TextStyle(
                              fontWeight: FontWeight.w800, fontSize: 15))),
                  if (isSystem)
                    StatusChip(label: 'Système', color: AppColors.info),
                ]),
                const SizedBox(height: 2),
                Text(roleDesc,
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.textMuted)),
                const SizedBox(height: 4),
                Wrap(spacing: 6, children: [
                  if (permissions is Map)
                    for (final m in permissions.keys.take(3))
                      StatusChip(label: m.toString(), color: AppColors.info),
                ]),
              ])),
          PopupMenuButton(
            icon: const Icon(Icons.more_vert, color: AppColors.textMuted),
            itemBuilder: (_) => [
              PopupMenuItem(
                  onTap: () {
                    Navigator.pop(context);
                    onEdit();
                  },
                  child: Row(children: [
                    const Icon(Icons.edit,
                        size: 18, color: AppColors.pharmaGold),
                    const SizedBox(width: 10),
                    Text('Modifier')
                  ])),
              PopupMenuItem(
                  onTap: () {
                    Navigator.pop(context);
                    onPermissions();
                  },
                  child: Row(children: [
                    const Icon(Icons.security, size: 18, color: AppColors.info),
                    const SizedBox(width: 10),
                    Text('Permissions')
                  ])),
              PopupMenuItem(
                  onTap: () {
                    Navigator.pop(context);
                    onDelete();
                  },
                  child: Row(children: [
                    const Icon(Icons.delete, size: 18, color: AppColors.danger),
                    const SizedBox(width: 10),
                    Text('Supprimer', style: TextStyle(color: AppColors.danger))
                  ])),
            ],
          ),
        ]),
      ),
    );
  }
}

/// Formulaire de rôle
class RoleForm extends StatefulWidget {
  final Map<String, dynamic>? role;
  const RoleForm({this.role});
  @override
  State<RoleForm> createState() => _RoleFormState();
}

class _RoleFormState extends State<RoleForm> {
  final _formKey = GlobalKey<FormState>();
  late final _name =
      TextEditingController(text: (widget.role?['name'] as String?) ?? '');
  late final _code =
      TextEditingController(text: (widget.role?['code'] as String?) ?? '');
  bool _saving = false;

  @override
  void initState() {
    super.initState();
  }

  @override
  void dispose() {
    _name.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() => _saving = true);
    // Partie D — pas de champ description : la table roles n'a pas cette
    // colonne (aucune donnée saisie ne serait enregistrée = fausse info).
    final body = {
      'name': _name.text.trim(),
      'code': _code.text.trim().toLowerCase(),
      'is_system': false,
    };
    final result = widget.role == null
        ? await ApiClient.instance.post('/superadmin/roles', body: body)
        : await ApiClient.instance.put(
            '/superadmin/roles/${(widget.role!['id'] as String?)}',
            body: body);
    if (!mounted) return;
    if (result.success) {
      Navigator.pop(context, true);
    } else {
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(result.error?.readableMessage ?? 'Erreur')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final locale = context.read<AuthStore>().locale;
    return Padding(
        padding:
            EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: SafeArea(
            child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Form(
                    key: _formKey,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(
                          widget.role == null
                              ? 'Nouveau rôle'
                              : 'Modifier rôle',
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.w800)),
                      const SizedBox(height: 16),
                      TextFormField(
                          controller: _code,
                          autovalidateMode: AutovalidateMode.onUserInteraction,
                          validator: (v) =>
                              v?.isEmpty == true ? 'Code requis' : null,
                          decoration:
                              InputDecoration(labelText: 'Code (unique)'),
                          enabled: widget.role == null),
                      const SizedBox(height: 12),
                      TextFormField(
                          controller: _name,
                          autovalidateMode: AutovalidateMode.onUserInteraction,
                          validator: (v) =>
                              v?.isEmpty == true ? 'Nom requis' : null,
                          decoration:
                              InputDecoration(labelText: S.t('name', locale))),
                      const SizedBox(height: 20),
                      Row(children: [
                        Expanded(
                            child: OutlinedButton.icon(
                                onPressed: () => Navigator.pop(context),
                                icon: const Icon(Icons.close),
                                label: Text(S.t('cancel', locale)))),
                        const SizedBox(width: 12),
                        Expanded(
                            child: GradientButton(
                                label: S.t('save', locale),
                                icon: Icons.check,
                                loading: _saving,
                                onPressed: _save)),
                      ]),
                    ])))));
  }
}

/// Dialogue de gestion des permissions (matrice)
class PermissionMatrixDialog extends StatefulWidget {
  final Map<String, dynamic> role;
  final VoidCallback onSaved;
  const PermissionMatrixDialog({required this.role, required this.onSaved});
  @override
  State<PermissionMatrixDialog> createState() => _PermissionMatrixDialogState();
}

class _PermissionMatrixDialogState extends State<PermissionMatrixDialog> {
  late Map<String, Set<PermissionAction>> _permissions;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _permissions = {};
    final perms = widget.role['permissions'] as Map?;
    if (perms != null) {
      perms.forEach((k, v) {
        _permissions[k as String] = (v as List<dynamic>)
            .map((e) => PermissionAction.values.byName(e as String))
            .toSet();
      });
    }
    // Initialiser avec les permissions par défaut du rôle si aucune
    if (_permissions.isEmpty) {
      final roleStr = (widget.role['code'] as String?) ?? '';
      final role = Role.values
          .firstWhere((r) => r.name == roleStr, orElse: () => Role.viewer);
      for (final m in Module.values) {
        _permissions[m.name] = PermissionChecker.getPermissions(
            role, Module.values.byName(m.name));
      }
    }
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final permsJson =
        _permissions.map((k, v) => MapEntry(k, v.map((e) => e.name).toList()));
    final roleId = (widget.role['id'] as String?);
    if (roleId == null) return;
    final r = await ApiClient.instance
        .put('/superadmin/roles/$roleId', body: {'permissions': permsJson});
    if (!mounted) return;
    if (r.success) {
      Navigator.pop(context, true);
    } else {
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(r.error?.readableMessage ?? 'Erreur')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final locale = context.read<AuthStore>().locale;
    final roleName = (widget.role['name'] as String?) ?? '';
    final size = MediaQuery.sizeOf(context);
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final maxH = (size.height - viewInsets.bottom - 32).clamp(280.0, 600.0);
    final maxW = (size.width - 24).clamp(280.0, 900.0);
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxW, maxHeight: maxH),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Expanded(
                child: Text(
                  'Permissions: $roleName',
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.w800),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close)),
            ]),
            const SizedBox(height: 12),
            Expanded(
              child: SingleChildScrollView(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    columns: [
                      DataColumn(
                        label: Text(
                          S.t('module', context.read<AuthStore>().locale),
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                      ),
                      for (final a in PermissionAction.values)
                        DataColumn(
                          label: Text(a.name,
                              style: const TextStyle(fontSize: 10)),
                          numeric: true,
                        ),
                    ],
                    rows: Module.values.map((m) {
                      return DataRow(cells: [
                        DataCell(Text(
                          S.t(m.name, context.read<AuthStore>().locale),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        )),
                        for (final a in PermissionAction.values)
                          DataCell(Checkbox(
                            value: _permissions[m.name]?.contains(a) ?? false,
                            onChanged: (v) => setState(() {
                              final set =
                                  _permissions[m.name] ?? <PermissionAction>{};
                              if (v ?? false) {
                                set.add(a);
                              } else {
                                set.remove(a);
                              }
                              _permissions[m.name] = set;
                            }),
                          )),
                      ]);
                    }).toList(),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 8,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(S.t('cancel', locale)),
                ),
                FilledButton(
                  onPressed: _saving
                      ? null
                      : () {
                          _save();
                          widget.onSaved();
                        },
                  child: Text(S.t('save', locale)),
                ),
              ],
            ),
          ]),
        ),
      ),
    );
  }
}
