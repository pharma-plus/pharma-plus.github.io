import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/models/medication.dart';
import '../../core/services/api_client.dart';
import '../../core/services/auth_store.dart';
import '../../core/theme/colors.dart';
import '../../core/widgets/medication_image.dart';
import '../../core/widgets/product_image_status.dart';

/// Sources acceptées pour une photo de présentation (alignées sur la
/// contrainte SQL `medications_image_source_type_check`).
const List<String> kCatalogImageSourceTypes = [
  'ammps_official',
  'manufacturer_official',
  'authorized_distributor',
  'pharmacy_catalog',
  'other_reliable',
];

String catalogImageSourceLabel(String? type) {
  switch (type) {
    case 'ammps_official':
      return 'AMMPS (source officielle)';
    case 'manufacturer_official':
      return 'Laboratoire / fabricant (officiel)';
    case 'authorized_distributor':
      return 'Grossiste / distributeur autorisé';
    case 'pharmacy_catalog':
      return 'Catalogue interne pharmacie';
    case 'other_reliable':
      return 'Autre source fiable documentée';
    default:
      return 'Non renseignée';
  }
}

/// Validation pure de la preuve exigée pour passer une photo en `verified`.
/// Retourne un message d'erreur, ou `null` si la preuve est complète.
String? validateImageVerification({
  required String? photoUrl,
  required String? sourceType,
  required String? sourceUrl,
  bool identityDirty = false,
}) {
  if (photoUrl == null || photoUrl.trim().isEmpty) {
    return 'URL de la photo requise pour vérifier.';
  }
  final lower = photoUrl.trim().toLowerCase();
  if (!lower.startsWith('https://') && !lower.startsWith('http://')) {
    return 'La photo doit provenir d\'une URL http(s) valide.';
  }
  if (sourceType == null ||
      !kCatalogImageSourceTypes.contains(sourceType.trim())) {
    return 'Type de source requis pour vérifier.';
  }
  final src = sourceUrl?.trim() ?? '';
  if (src.isEmpty) {
    return 'URL de la source (preuve) requise pour vérifier.';
  }
  final srcLower = src.toLowerCase();
  if (!srcLower.startsWith('https://') && !srcLower.startsWith('http://')) {
    return 'L\'URL source doit être une URL http(s) valide.';
  }
  if (identityDirty) {
    return 'Enregistrez d\'abord les corrections d\'identité avant de vérifier.';
  }
  return null;
}

String? validateImageRejection(String? note) {
  if (note == null || note.trim().isEmpty) {
    return 'Motif de rejet requis.';
  }
  return null;
}

/// Compteurs du workflow photo, recalculés depuis les statuts réels.
class CatalogImageStats {
  final int total;
  final int found;
  final int verified;
  final int missing;
  final int ambiguous;
  final int rejected;
  final int needsReview;
  final int discovered;

  const CatalogImageStats({
    required this.total,
    required this.found,
    required this.verified,
    required this.missing,
    required this.ambiguous,
    required this.rejected,
    required this.needsReview,
    required this.discovered,
  });

  const CatalogImageStats.empty()
      : total = 0,
        found = 0,
        verified = 0,
        missing = 0,
        ambiguous = 0,
        rejected = 0,
        needsReview = 0,
        discovered = 0;

  factory CatalogImageStats.fromStatuses(Iterable<String?> statuses) {
    var total = 0, verified = 0, missing = 0, ambiguous = 0, rejected = 0;
    var needsReview = 0, discovered = 0, found = 0;
    for (final raw in statuses) {
      total++;
      final s = ProductImageStatus.normalize(raw);
      switch (s) {
        case ProductImageStatus.verified:
          verified++;
          found++;
          break;
        case ProductImageStatus.discovered:
          discovered++;
          found++;
          break;
        case ProductImageStatus.ambiguous:
          ambiguous++;
          found++;
          break;
        case ProductImageStatus.needsReview:
          needsReview++;
          found++;
          break;
        case ProductImageStatus.rejected:
          rejected++;
          break;
        case ProductImageStatus.missing:
        default:
          missing++;
          break;
      }
    }
    return CatalogImageStats(
      total: total,
      found: found,
      verified: verified,
      missing: missing,
      ambiguous: ambiguous,
      rejected: rejected,
      needsReview: needsReview,
      discovered: discovered,
    );
  }

  factory CatalogImageStats.fromMedications(Iterable<Medication> meds) =>
      CatalogImageStats.fromStatuses(meds.map((m) => m.imageStatus));

  double get verifiedRatio => total == 0 ? 0 : verified / total;

  /// Format imposé : TOTAL | PHOTOS TROUVÉES | PHOTOS VÉRIFIÉES |
  /// MANQUANTES | AMBIGUËS | REJETÉES.
  String get counterLine => '$total | $found | $verified | $missing | '
      '$ambiguous | $rejected';
}

/// Actions pures sur le payload PATCH `medications` (aucune écriture ici).
abstract final class CatalogImagePayloads {
  CatalogImagePayloads._();

  static Map<String, dynamic> verify({
    required Medication m,
    required String photoUrl,
    required String sourceType,
    required String sourceUrl,
    required String userId,
    required DateTime now,
  }) {
    final payload = <String, dynamic>{
      'image_status': ProductImageStatus.verified,
      'photo_url': photoUrl.trim(),
      'image_source_type': sourceType,
      'image_source_url': sourceUrl.trim(),
      'image_verified_at': now.toUtc().toIso8601String(),
      'image_verified_by': userId,
      'image_review_note': null,
      'image_updated_by': userId,
      'image_verified_snapshot': {
        'name': m.name,
        'dci': m.dci,
        'dosage': m.dosage,
        'form': m.form,
        'presentation': m.presentation,
        'units_per_box': m.unitsPerBox,
        'packaging_type': m.packagingType,
        'volume_weight': m.volumeWeight,
        'laboratory_name': m.laboratoryName,
        'barcode_ean13': m.barcodeEan13,
        'amm_number': m.ammNumber,
        'verified_at': now.toUtc().toIso8601String(),
        'verified_by': userId,
        'source_type': sourceType,
        'source_url': sourceUrl.trim(),
      },
    };
    payload.removeWhere((_, v) => v == null);
    // Champs explicitement remis à NULL (PATCH partiel) : l'ancienne note de
    // contrôle ne doit pas survivre à une nouvelle vérification.
    payload['image_review_note'] = null;
    // Garde photo_url même si vide pour ne jamais valider sans URL :
    // la contrainte SQL rejettera, et validateImageVerification le bloque.
    payload['photo_url'] = photoUrl.trim();
    return payload;
  }

  static Map<String, dynamic> replacePhoto({
    required String photoUrl,
    required String? sourceType,
    required String? sourceUrl,
    required String userId,
  }) {
    final cleanUrl = photoUrl.trim();
    return {
      'image_status': cleanUrl.isEmpty
          ? ProductImageStatus.missing
          : ProductImageStatus.needsReview,
      'photo_url': cleanUrl.isEmpty ? null : cleanUrl,
      'image_source_type':
          sourceType != null && kCatalogImageSourceTypes.contains(sourceType)
              ? sourceType
              : null,
      'image_source_url': (sourceUrl?.trim().isEmpty ?? true)
          ? null
          : sourceUrl!.trim(),
      'image_verified_at': null,
      'image_verified_by': null,
      'image_verified_snapshot': null,
      'image_review_note': null,
      'image_updated_by': userId,
    };
  }

  static Map<String, dynamic> reject({
    required String note,
    required String userId,
  }) =>
      {
        'image_status': ProductImageStatus.rejected,
        'image_review_note': note.trim(),
        'image_verified_at': null,
        'image_verified_by': null,
        'image_verified_snapshot': null,
        'image_updated_by': userId,
      };

  static Map<String, dynamic> needsReview({
    required String? note,
    required String userId,
  }) =>
      {
        'image_status': ProductImageStatus.needsReview,
        'image_review_note':
            (note?.trim().isEmpty ?? true) ? null : note!.trim(),
        'image_verified_at': null,
        'image_verified_by': null,
        'image_verified_snapshot': null,
        'image_updated_by': userId,
      };

  /// Relance : la présentation repasse en file de recherche (`missing`).
  static Map<String, dynamic> resetForSearch({required String userId}) => {
        'image_status': ProductImageStatus.missing,
        'image_source_type': null,
        'image_source_url': null,
        'image_verified_at': null,
        'image_verified_by': null,
        'image_verified_snapshot': null,
        'image_review_note': null,
        'image_updated_by': userId,
      };
}

/// Accès API réel : PATCH partiel via le proxy catalogue existant.
class CatalogImageService {
  CatalogImageService._();

  static Future<ApiResult<dynamic>> patch(
    String medicationId,
    Map<String, dynamic> body,
  ) =>
      ApiClient.instance.patch('/catalog/medications/$medicationId', body: body);

  /// Statistiques recalculées depuis la base via GET paginé (fallback
  /// documenté : l'API Edge n'expose pas encore la RPC `catalog_image_stats`
  /// ni `catalog_image_history` — fichier pharma-api réservé Session 2).
  static Future<CatalogImageStats> fetchStats({
    int pageSize = 500,
    int maxPages = 60,
    void Function(int loaded, int? total)? onProgress,
  }) async {
    final statuses = <String?>[];
    var page = 1;
    int? total;
    while (page <= maxPages) {
      final r = await ApiClient.instance.get(
        '/catalog/medications',
        query: {
          'select': 'id,image_status',
          'page': page,
          'limit': pageSize,
        },
      );
      if (!r.success || r.data is! List) {
        if (statuses.isEmpty) {
          throw Exception(r.error?.message ?? 'Statistiques indisponibles');
        }
        break;
      }
      final rows = r.data as List;
      for (final row in rows) {
        if (row is Map) statuses.add(row['image_status'] as String?);
      }
      total = r.meta?['total'] as int?;
      onProgress?.call(statuses.length, total);
      if (rows.length < pageSize) break;
      if (total != null && statuses.length >= total) break;
      page++;
    }
    // Liste vide + succès API = catalogue réellement vide (total 0) :
    // ce n'est pas une erreur. Aucun compteur n'est inventé.
    return CatalogImageStats.fromStatuses(statuses);
  }
}

/// Ouvre le panneau d'administration des photos (statistiques + relance).
Future<void> showCatalogImageAdmin(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (_) => const _CatalogImageAdminDialog(),
  );
}

class _CatalogImageAdminDialog extends StatefulWidget {
  const _CatalogImageAdminDialog();

  @override
  State<_CatalogImageAdminDialog> createState() =>
      _CatalogImageAdminDialogState();
}

class _CatalogImageAdminDialogState extends State<_CatalogImageAdminDialog> {
  CatalogImageStats _stats = const CatalogImageStats.empty();
  bool _loading = true;
  String? _error;
  int _loaded = 0;
  int? _total;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final stats = await CatalogImageService.fetchStats(
        onProgress: (loaded, total) {
          if (mounted) {
            setState(() {
              _loaded = loaded;
              _total = total;
            });
          }
        },
      );
      if (!mounted) return;
      setState(() {
        _stats = stats;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Statistiques indisponibles : $e';
        _loading = false;
      });
    }
  }

  Widget _statTile(String label, int value, String status, Color fg) {
    return Container(
      width: 148,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: fg.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: fg.withValues(alpha: 0.30)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(ProductImageStatus.icon(status), size: 16, color: fg),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w700, color: fg),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text('$value',
              style: TextStyle(
                  fontSize: 20, fontWeight: FontWeight.w800, color: fg)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final muted = dark ? Colors.white70 : Colors.black54;
    final surface = dark ? AppColors.pharmaSurface : Colors.white;
    final s = _stats;
    final fgVerified =
        ProductImageStatus.foreground(context, ProductImageStatus.verified);
    return AlertDialog(
      backgroundColor: surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: const Row(
        children: [
          Icon(Icons.photo_library_outlined, color: AppColors.gold, size: 26),
          SizedBox(width: 10),
          Expanded(
            child: Text('Contrôle des photos catalogue',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
          ),
        ],
      ),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Compteurs calculés depuis les statuts réels enregistrés. '
                'Seules les photos « vérifiées » (preuve humaine complète) '
                'sont affichées ; toutes les autres présentations montrent '
                'un visuel neutre « Photo non disponible ».',
                style: TextStyle(fontSize: 13, color: muted),
              ),
              const SizedBox(height: 12),
              if (_loading) ...[
                const LinearProgressIndicator(),
                const SizedBox(height: 8),
                Text(
                  _total != null
                      ? 'Lecture $_loaded / $_total produits…'
                      : 'Lecture des statuts ($_loaded produits)…',
                  style: TextStyle(fontSize: 12, color: muted),
                ),
              ] else if (_error != null) ...[
                Text(_error!,
                    style: const TextStyle(
                        color: AppColors.danger, fontWeight: FontWeight.w600)),
              ] else ...[
                Row(
                  children: [
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: LinearProgressIndicator(
                          value: s.verifiedRatio,
                          minHeight: 10,
                          color: fgVerified,
                          backgroundColor: fgVerified.withValues(alpha: 0.15),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      '${(s.verifiedRatio * 100).toStringAsFixed(1)} % vérifié',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: fgVerified),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'TOTAL | TROUVÉES | VÉRIFIÉES | MANQUANTES | AMBIGUËS | REJETÉES',
                  style: TextStyle(
                      fontSize: 11, fontWeight: FontWeight.w700, color: muted),
                ),
                const SizedBox(height: 2),
                SelectableText(
                  s.counterLine,
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _statTile(
                        'Vérifiées',
                        s.verified,
                        ProductImageStatus.verified,
                        ProductImageStatus.foreground(
                            context, ProductImageStatus.verified)),
                    _statTile(
                        'Trouvées à vérifier',
                        s.discovered,
                        ProductImageStatus.discovered,
                        ProductImageStatus.foreground(
                            context, ProductImageStatus.discovered)),
                    _statTile(
                        'À vérifier',
                        s.needsReview,
                        ProductImageStatus.needsReview,
                        ProductImageStatus.foreground(
                            context, ProductImageStatus.needsReview)),
                    _statTile(
                        'Manquantes',
                        s.missing,
                        ProductImageStatus.missing,
                        ProductImageStatus.foreground(
                            context, ProductImageStatus.missing)),
                    _statTile(
                        'Ambigües',
                        s.ambiguous,
                        ProductImageStatus.ambiguous,
                        ProductImageStatus.foreground(
                            context, ProductImageStatus.ambiguous)),
                    _statTile(
                        'Rejetées',
                        s.rejected,
                        ProductImageStatus.rejected,
                        ProductImageStatus.foreground(
                            context, ProductImageStatus.rejected)),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  'Actions disponibles par présentation (fiche produit → '
                  '« Gérer la photo ») : vérifier avec preuve, refuser, '
                  'remplacer / importer par URL, corriger l\'identité, '
                  'relancer la recherche. L\'historique détaillé '
                  '(catalog_image_history) et la RPC catalog_image_stats '
                  'sont créés en base mais non exposés par l\'API Edge '
                  'tant que l\'accord Session 2 n\'est pas donné.',
                  style: TextStyle(fontSize: 12, color: muted),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (!_loading)
          TextButton.icon(
            onPressed: _refresh,
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('Relancer le contrôle'),
          ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Fermer'),
        ),
      ],
    );
  }
}

/// Ouvre le gestionnaire photo d'une présentation. Retourne `true` si une
/// écriture a réussi (le catalogue doit se recharger).
Future<bool> showCatalogImageManager(
  BuildContext context, {
  required Medication medication,
  required bool canEdit,
}) async {
  final changed = await showDialog<bool>(
    context: context,
    builder: (_) => _CatalogImageManagerDialog(
      medication: medication,
      canEdit: canEdit,
    ),
  );
  return changed == true;
}

class _CatalogImageManagerDialog extends StatefulWidget {
  final Medication medication;
  final bool canEdit;
  const _CatalogImageManagerDialog({
    required this.medication,
    required this.canEdit,
  });

  @override
  State<_CatalogImageManagerDialog> createState() =>
      _CatalogImageManagerDialogState();
}

class _CatalogImageManagerDialogState
    extends State<_CatalogImageManagerDialog> {
  final _photo = TextEditingController();
  final _sourceUrl = TextEditingController();
  final _note = TextEditingController();
  final _dosage = TextEditingController();
  final _form = TextEditingController();
  final _presentation = TextEditingController();
  final _units = TextEditingController();
  final _packaging = TextEditingController();
  final _volume = TextEditingController();
  final _amm = TextEditingController();
  final _ean = TextEditingController();
  String? _sourceType;
  bool _saving = false;
  String? _error;

  Medication get m => widget.medication;

  @override
  void initState() {
    super.initState();
    _photo.text = m.photoUrl ?? '';
    _sourceUrl.text = m.imageSourceUrl ?? '';
    _note.text = m.imageReviewNote ?? '';
    _sourceType = kCatalogImageSourceTypes.contains(m.imageSourceType)
        ? m.imageSourceType
        : null;
    _dosage.text = m.dosage ?? '';
    _form.text = m.form ?? '';
    _presentation.text = m.presentation ?? '';
    _units.text = m.unitsPerBox?.toString() ?? '';
    _packaging.text = m.packagingType ?? '';
    _volume.text = m.volumeWeight ?? '';
    _amm.text = m.ammNumber ?? '';
    _ean.text = m.barcodeEan13 ?? '';
  }

  @override
  void dispose() {
    for (final c in [
      _photo,
      _sourceUrl,
      _note,
      _dosage,
      _form,
      _presentation,
      _units,
      _packaging,
      _volume,
      _amm,
      _ean,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _identityDirty =>
      _dosage.text.trim() != (m.dosage ?? '') ||
      _form.text.trim() != (m.form ?? '') ||
      _presentation.text.trim() != (m.presentation ?? '') ||
      _units.text.trim() != (m.unitsPerBox?.toString() ?? '') ||
      _packaging.text.trim() != (m.packagingType ?? '') ||
      _volume.text.trim() != (m.volumeWeight ?? '') ||
      _amm.text.trim() != (m.ammNumber ?? '') ||
      _ean.text.trim() != (m.barcodeEan13 ?? '');

  String? get _userId => context.read<AuthStore>().user?.id;

  Future<void> _run(
    Future<ApiResult<dynamic>> Function() call, {
    required String successMessage,
  }) async {
    if (!widget.canEdit || _saving) return;
    final userId = _userId;
    if (userId == null) {
      setState(() => _error = 'Session utilisateur introuvable.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final r = await call();
    if (!mounted) return;
    if (r.success) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(successMessage)),
      );
      Navigator.pop(context, true);
    } else {
      setState(() {
        _saving = false;
        _error = r.error?.message ?? 'Échec de l\'enregistrement.';
      });
    }
  }

  void _verify() {
    final err = validateImageVerification(
      photoUrl: _photo.text,
      sourceType: _sourceType,
      sourceUrl: _sourceUrl.text,
      identityDirty: _identityDirty,
    );
    if (err != null) {
      setState(() => _error = err);
      return;
    }
    final userId = _userId;
    if (userId == null) {
      setState(() => _error = 'Session utilisateur introuvable.');
      return;
    }
    _run(
      () => CatalogImageService.patch(
        m.id,
        CatalogImagePayloads.verify(
          m: m,
          photoUrl: _photo.text,
          sourceType: _sourceType!,
          sourceUrl: _sourceUrl.text,
          userId: userId,
          now: DateTime.now(),
        ),
      ),
      successMessage: 'Photo vérifiée et horodatée.',
    );
  }

  void _replaceOrImport() {
    final userId = _userId;
    if (userId == null) {
      setState(() => _error = 'Session utilisateur introuvable.');
      return;
    }
    _run(
      () => CatalogImageService.patch(
        m.id,
        CatalogImagePayloads.replacePhoto(
          photoUrl: _photo.text,
          sourceType: _sourceType,
          sourceUrl: _sourceUrl.text,
          userId: userId,
        ),
      ),
      successMessage: 'Photo enregistrée — statut « à vérifier ».',
    );
  }

  void _reject() {
    final err = validateImageRejection(_note.text);
    if (err != null) {
      setState(() => _error = err);
      return;
    }
    final userId = _userId;
    if (userId == null) {
      setState(() => _error = 'Session utilisateur introuvable.');
      return;
    }
    _run(
      () => CatalogImageService.patch(
        m.id,
        CatalogImagePayloads.reject(note: _note.text, userId: userId),
      ),
      successMessage: 'Photo rejetée.',
    );
  }

  void _needsReview() {
    final userId = _userId;
    if (userId == null) {
      setState(() => _error = 'Session utilisateur introuvable.');
      return;
    }
    _run(
      () => CatalogImageService.patch(
        m.id,
        CatalogImagePayloads.needsReview(note: _note.text, userId: userId),
      ),
      successMessage: 'Photo remise à vérifier.',
    );
  }

  void _resetForSearch() {
    final userId = _userId;
    if (userId == null) {
      setState(() => _error = 'Session utilisateur introuvable.');
      return;
    }
    _run(
      () => CatalogImageService.patch(
        m.id,
        CatalogImagePayloads.resetForSearch(userId: userId),
      ),
      successMessage: 'Présentation replacée en file de recherche.',
    );
  }

  void _saveIdentity() {
    final userId = _userId;
    if (userId == null) {
      setState(() => _error = 'Session utilisateur introuvable.');
      return;
    }
    final units = int.tryParse(_units.text.trim());
    final payload = <String, dynamic>{
      'dosage': _dosage.text.trim().isEmpty ? null : _dosage.text.trim(),
      'form': _form.text.trim().isEmpty ? null : _form.text.trim(),
      'presentation':
          _presentation.text.trim().isEmpty ? null : _presentation.text.trim(),
      'units_per_box': units != null && units > 0 ? units : null,
      'packaging_type':
          _packaging.text.trim().isEmpty ? null : _packaging.text.trim(),
      'volume_weight':
          _volume.text.trim().isEmpty ? null : _volume.text.trim(),
      'amm_number': _amm.text.trim().isEmpty ? null : _amm.text.trim(),
      'barcode_ean13': _ean.text.trim().isEmpty ? null : _ean.text.trim(),
      'image_updated_by': userId,
    };
    // Toute correction d'identite invalide une verification anterieure :
    // la preuve doit etre refaite sur la nouvelle identite.
    if (m.imageStatus == ProductImageStatus.verified) {
      payload['image_status'] = ProductImageStatus.needsReview;
      payload['image_verified_at'] = null;
      payload['image_verified_by'] = null;
      payload['image_verified_snapshot'] = null;
    }
    _run(
      () => CatalogImageService.patch(m.id, payload),
      successMessage: m.imageStatus == ProductImageStatus.verified
          ? 'Identité corrigée — photo remise à vérifier.'
          : 'Identité de présentation enregistrée.',
    );
  }

  Widget _field(
    TextEditingController ctrl,
    String label, {
    int maxLines = 1,
    String? helper,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: TextField(
          controller: ctrl,
          maxLines: maxLines,
          decoration: InputDecoration(
            labelText: label,
            helperText: helper,
            isDense: true,
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final muted = dark ? Colors.white70 : Colors.black54;
    final surface = dark ? AppColors.pharmaSurface : Colors.white;
    final status = ProductImageStatus.normalize(m.imageStatus);
    final statusFg = ProductImageStatus.foreground(context, status);
    final canEdit = widget.canEdit;

    return AlertDialog(
      backgroundColor: surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Row(
        children: [
          const Icon(Icons.photo_camera_back_outlined,
              color: AppColors.gold, size: 26),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Photo — ${m.name}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  MedicationImage(
                    variant: MedicationImageVariant.catalog,
                    size: 96,
                    photoUrl: _photo.text,
                    imageStatus: status,
                    semanticLabel: m.name,
                    name: m.name,
                    dosage: m.dosage,
                    form: m.form,
                    presentation: m.presentation,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(ProductImageStatus.icon(status),
                                size: 16, color: statusFg),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                ProductImageStatus.label(status),
                                style: TextStyle(
                                    fontWeight: FontWeight.w800,
                                    color: statusFg),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          ProductImageStatus.description(status),
                          style: TextStyle(fontSize: 12, color: muted),
                        ),
                        if (m.imageVerifiedAt != null) ...[
                          const SizedBox(height: 4),
                          Text('Vérifiée le : ${m.imageVerifiedAt}',
                              style: TextStyle(fontSize: 12, color: muted)),
                        ],
                        if (m.imageSourceType != null) ...[
                          const SizedBox(height: 2),
                          Text(
                              'Source : ${catalogImageSourceLabel(m.imageSourceType)}',
                              style: TextStyle(fontSize: 12, color: muted)),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (!canEdit)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  margin: const EdgeInsets.only(bottom: 10),
                  decoration: BoxDecoration(
                    color: AppColors.warning.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Text(
                    'Consultation seule : la permission catalog:edit est requise '
                    'pour modifier une photo.',
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
                  ),
                ),
              Text('Photo et preuve de correspondance',
                  style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 13,
                      color: dark ? AppColors.champagne : AppColors.champagneInk)),
              const SizedBox(height: 6),
              _field(_photo, 'URL de la photo (exacte pour CETTE présentation)',
                  helper:
                      'Aucune photo générique de marque, d\'IA ou approximative.'),
              _field(_sourceUrl, 'URL de la source (page officielle / preuve)'),
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: DropdownButtonFormField<String>(
                  initialValue: _sourceType,
                  isExpanded: true,
                  decoration: const InputDecoration(
                      labelText: 'Type de source', isDense: true),
                  items: [
                    const DropdownMenuItem<String>(
                      value: null,
                      child: Text('Non renseignée'),
                    ),
                    for (final t in kCatalogImageSourceTypes)
                      DropdownMenuItem<String>(
                        value: t,
                        child: Text(catalogImageSourceLabel(t)),
                      ),
                  ],
                  onChanged: canEdit
                      ? (v) => setState(() => _sourceType = v)
                      : null,
                ),
              ),
              _field(_note, 'Note de contrôle / motif de rejet'),
              Text('Identité de la présentation',
                  style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 13,
                      color: dark ? AppColors.champagne : AppColors.champagneInk)),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(child: _field(_dosage, 'Dosage')),
                  const SizedBox(width: 8),
                  Expanded(child: _field(_form, 'Forme')),
                ],
              ),
              _field(_presentation, 'Présentation commerciale', maxLines: 2),
              Row(
                children: [
                  Expanded(
                      child: _field(_units, 'Unités / boîte',
                          helper: 'Entier > 0')),
                  const SizedBox(width: 8),
                  Expanded(child: _field(_packaging, 'Conditionnement')),
                ],
              ),
              Row(
                children: [
                  Expanded(child: _field(_volume, 'Volume / poids')),
                  const SizedBox(width: 8),
                  Expanded(child: _field(_amm, 'N° AMM')),
                ],
              ),
              _field(_ean, 'Code-barres EAN-13'),
              if (_identityDirty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    'Corrections d\'identité en attente : enregistrez-les avant '
                    'de vérifier la photo (la vérification invaliderait la preuve).',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: ProductImageStatus.foreground(
                            context, ProductImageStatus.ambiguous)),
                  ),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    _error!,
                    style: const TextStyle(
                        color: AppColors.danger, fontWeight: FontWeight.w700),
                  ),
                ),
            ],
          ),
        ),
      ),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      actions: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.end,
          children: [
            TextButton(
              onPressed: _saving ? null : () => Navigator.pop(context, false),
              child: const Text('Fermer'),
            ),
            if (canEdit) ...[
              OutlinedButton.icon(
                onPressed: _saving ? null : _resetForSearch,
                icon: const Icon(Icons.restart_alt, size: 18),
                label: const Text('Relancer la recherche'),
              ),
              OutlinedButton.icon(
                onPressed: _saving ? null : _needsReview,
                icon: const Icon(Icons.rate_review_outlined, size: 18),
                label: const Text('Remettre à vérifier'),
              ),
              OutlinedButton.icon(
                onPressed: _saving ? null : _reject,
                icon: const Icon(Icons.hide_image_outlined, size: 18),
                label: const Text('Refuser'),
              ),
              OutlinedButton.icon(
                onPressed: _saving ? null : _replaceOrImport,
                icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
                label: const Text('Importer / remplacer'),
              ),
              if (_identityDirty)
                OutlinedButton.icon(
                  onPressed: _saving ? null : _saveIdentity,
                  icon: const Icon(Icons.save_outlined, size: 18),
                  label: const Text('Enregistrer les corrections'),
                ),
              FilledButton.icon(
                onPressed: _saving ? null : _verify,
                icon: const Icon(Icons.verified_outlined, size: 18),
                label: const Text('Vérifier la photo'),
              ),
            ],
          ],
        ),
      ],
    );
  }
}
