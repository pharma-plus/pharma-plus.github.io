import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/colors.dart';
import 'product_art.dart';
import 'product_image_status.dart';

/// ============================================================
/// AFFICHAGE ADAPTATIF DES PHOTOS DE MÉDICAMENTS (hors POS)
/// ============================================================
/// Composant unique réutilisé par le dashboard, le stock, le catalogue
/// (tableau, liste mobile, grille, combobox) et la fiche médicament.
///
/// Règle absolue (Session 3) : une photo n'est affichée comme photo
/// exacte QUE si `image_status == verified` ET qu'une URL est présente.
/// Tout autre statut (y compris valeur inconnue/absente avant migration)
/// produit un visuel neutre « Photo non disponible ».
///
/// Ce widget s'appuie sur [ProductThumb] (BoxFit.contain, ratio conservé,
/// centrage, loader progressif, fallback erreur) : aucune architecture
/// d'image n'est dupliquée.
/// ============================================================
enum MedicationImageVariant {
  /// Vignette compacte des KPI / panneaux du dashboard (40 x 40).
  kpi(30),

  /// Vignette de tableau dense — 42 x 42 visuel, conserve les lignes 48 px.
  table(32),

  /// Vignette de combobox / menu déroulant (32 x 32).
  select(22),

  /// Vignette de liste / carte mobile (56 x 56).
  list(46),

  /// Photo de carte catalogue en grille (120 x 120 par défaut, ajustable).
  catalog(110),

  /// Photo principale de la fiche médicament (200 x 200 par défaut).
  detail(190),

  /// Aperçu agrandi (adaptatif, jamais contraint par une taille fixe).
  preview(300);

  /// Taille interne de l'image (le cadre [ProductThumb] ajoute 10 px).
  final double defaultSize;
  const MedicationImageVariant(this.defaultSize);

  /// Encombrement visuel total (cadre compris).
  double get defaultOuterSize => defaultSize + 10;
}

/// Vignette de médicament adaptative.
///
/// - `photoUrl` / `imageStatus` acceptent une valeur brute d'API (type
///   quelconque) : toute valeur absente ou non textuelle est normalisée en
///   `missing`, jamais interprétée comme vérifiée.
/// - Si la photo est réellement affichable (vérifiée + URL), un clic ouvre
///   un aperçu agrandi (sauf `enablePreview: false`, utilisé dans les menus).
/// - Sinon, le visuel neutre « Photo non disponible » n'est pas cliquable.
class MedicationImage extends StatelessWidget {
  final Object? photoUrl;
  final Object? imageStatus;
  final MedicationImageVariant variant;

  /// Taille interne personnalisée (sinon taille de la variante).
  final double? size;

  final String? semanticLabel;

  /// Nom / dosage utilisés dans l'aperçu agrandi.
  final String? name;
  final String? dosage;
  final String? form;
  final String? presentation;

  /// Autorise l'ouverture de l'aperçu agrandi au clic (photo réelle uniquement).
  final bool enablePreview;

  /// Affiche le libellé « Photo non disponible » dans le visuel neutre quand
  /// la taille le permet (>= 64 px). Toujours présent en Semantics/Tooltip.
  final bool showUnavailableLabel;

  /// Couleur d'accent du cadre lorsque la photo exacte est affichée.
  final Color tint;

  const MedicationImage({
    super.key,
    required this.photoUrl,
    required this.imageStatus,
    this.variant = MedicationImageVariant.table,
    this.size,
    this.semanticLabel,
    this.name,
    this.dosage,
    this.form,
    this.presentation,
    this.enablePreview = true,
    this.showUnavailableLabel = true,
    this.tint = AppColors.sageGreen,
  });

  /// Normalise un statut brut d'API : seule une valeur connue est conservée,
  /// toute autre valeur (absente, `null`, type inattendu) devient `missing`.
  static String normalizeStatus(Object? raw) =>
      raw is String && ProductImageStatus.isValid(raw)
          ? raw
          : ProductImageStatus.missing;

  /// Nettoie une URL brute d'API. Toute valeur non textuelle/vide est ignorée.
  static String? cleanUrl(Object? raw) {
    if (raw is! String) return null;
    final url = raw.trim();
    return url.isEmpty ? null : url;
  }

  /// Vrai uniquement si la photo est vérifiée ET possède une URL exploitable.
  static bool isDisplayable(Object? status, Object? url) =>
      ProductImageStatus.canDisplayPhoto(normalizeStatus(status), cleanUrl(url));

  double get _innerSize => size ?? variant.defaultSize;

  Future<void> _openPreview(BuildContext context) async {
    final st = normalizeStatus(imageStatus);
    final url = cleanUrl(photoUrl);
    if (!ProductImageStatus.canDisplayPhoto(st, url)) return;
    final title = (name ?? semanticLabel ?? '').trim();
    await showDialog<void>(
      context: context,
      builder: (ctx) {
        final mq = MediaQuery.sizeOf(ctx);
        // Aperçu adaptatif : jamais plus large que l'écran, hauteur bornée
        // pour laisser le titre et la description visibles sans déborder.
        final availableW = math.max(120.0, mq.width - 96);
        final availableH = math.max(140.0, mq.height * 0.55);
        final inner = math
            .min(math.min(availableW, availableH), 320.0)
            .clamp(110.0, 320.0)
            .toDouble();
        final muted = Theme.of(ctx).brightness == Brightness.dark
            ? Colors.white70
            : Colors.black54;
        final lines = <String>[
          if ((dosage ?? '').trim().isNotEmpty) dosage!.trim(),
          if ((form ?? '').trim().isNotEmpty) form!.trim(),
          if ((presentation ?? '').trim().isNotEmpty) presentation!.trim(),
        ];
        return Dialog(
          insetPadding: const EdgeInsets.all(20),
          backgroundColor: Theme.of(ctx).colorScheme.surface,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 520, maxHeight: mq.height * 0.85),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(18, 14, 12, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title.isEmpty ? 'Photo du médicament' : title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 15, fontWeight: FontWeight.w800),
                            ),
                            const SizedBox(height: 4),
                            if (lines.isNotEmpty)
                              Text(
                                lines.join(' · '),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, color: muted),
                              ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Fermer',
                        icon: const Icon(Icons.close, size: 20),
                        onPressed: () => Navigator.of(ctx).pop(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Center(
                    child: MedicationImage(
                      photoUrl: url,
                      imageStatus: st,
                      variant: MedicationImageVariant.preview,
                      size: inner,
                      semanticLabel: title.isEmpty ? 'Photo vérifiée' : title,
                      enablePreview: false,
                      tint: tint,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Center(
                    child: MedicationImageStatusChip(imageStatus: st),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    ProductImageStatus.description(st),
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 11.5, color: muted),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final st = normalizeStatus(imageStatus);
    final url = cleanUrl(photoUrl);
    final inner = _innerSize;
    final displayable = ProductImageStatus.canDisplayPhoto(st, url);
    final preview = displayable && enablePreview;

    final thumb = ProductThumb(
      art: ProductArt.generic,
      image: url,
      status: st,
      tint: tint,
      size: inner,
      semanticLabel: semanticLabel,
      showUnavailableLabel: showUnavailableLabel,
      filterQuality: variant == MedicationImageVariant.catalog ||
              variant == MedicationImageVariant.detail ||
              variant == MedicationImageVariant.preview
          ? FilterQuality.medium
          : FilterQuality.low,
    );

    if (!preview) return thumb;

    final label = (name ?? semanticLabel ?? '').trim();
    final tip = label.isEmpty
        ? 'Agrandir la photo vérifiée'
        : 'Agrandir la photo vérifiée — $label';
    return Tooltip(
      message: tip,
      waitDuration: const Duration(milliseconds: 500),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Semantics(
          button: true,
          label: tip,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _openPreview(context),
            child: thumb,
          ),
        ),
      ),
    );
  }
}

/// Badge de statut de vérification photo (libellé + icône + description),
/// couleurs AA clair/sombre centralisées dans [ProductImageStatus].
class MedicationImageStatusChip extends StatelessWidget {
  final Object? imageStatus;
  final bool dense;

  const MedicationImageStatusChip({
    super.key,
    required this.imageStatus,
    this.dense = false,
  });

  @override
  Widget build(BuildContext context) {
    final st = MedicationImage.normalizeStatus(imageStatus);
    final fg = ProductImageStatus.foreground(context, st);
    return Tooltip(
      message: ProductImageStatus.description(st),
      waitDuration: const Duration(milliseconds: 400),
      child: Container(
        padding: EdgeInsets.symmetric(
            horizontal: dense ? 6 : 8, vertical: dense ? 2 : 3),
        decoration: BoxDecoration(
          color: ProductImageStatus.tint(context, st),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(ProductImageStatus.icon(st), size: dense ? 12 : 14, color: fg),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                ProductImageStatus.label(st),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: dense ? 10.5 : 11.5,
                    fontWeight: FontWeight.w700,
                    color: fg),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Élément de liste déroulante / combobox médicament : miniature compacte
/// (variante `select`, 32 x 32) + nom + dosage (ou forme) lisibles.
///
/// Conçu pour être placé dans un `DropdownMenuItem` avec `isExpanded: true`
/// (largeur bornée) : fonctionne aussi dans le bouton sélectionné.
class MedicationSelectItem extends StatelessWidget {
  final String name;
  final String? dosage;
  final String? form;
  final Object? photoUrl;
  final Object? imageStatus;

  const MedicationSelectItem({
    super.key,
    required this.name,
    this.dosage,
    this.form,
    this.photoUrl,
    this.imageStatus,
  });

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).brightness == Brightness.dark
        ? Colors.white70
        : Colors.black54;
    final secondary = (dosage ?? '').trim().isNotEmpty
        ? dosage!.trim()
        : (form ?? '').trim();
    return LayoutBuilder(builder: (context, constraints) {
      // Champ fermé d'un `DropdownButtonFormField` dense : la zone de contenu
      // ne fait que 24 px de haut (2 lignes + vignette 32 px déborderaient).
      // On passe alors sur une ligne compacte vignette 24 px + « nom · dosage ».
      final compact =
          constraints.maxHeight.isFinite && constraints.maxHeight < 44;
      if (compact) {
        final label = secondary.isEmpty ? name : '$name · $secondary';
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            MedicationImage(
              variant: MedicationImageVariant.select,
              size: 14,
              photoUrl: photoUrl,
              imageStatus: imageStatus,
              semanticLabel: name,
              enablePreview: false,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 12.5, fontWeight: FontWeight.w600, height: 1.15),
              ),
            ),
          ],
        );
      }
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          MedicationImage(
            variant: MedicationImageVariant.select,
            photoUrl: photoUrl,
            imageStatus: imageStatus,
            semanticLabel: name,
            enablePreview: false,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600, height: 1.15),
                ),
                if (secondary.isNotEmpty)
                  Text(
                    secondary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 11, color: muted, height: 1.2),
                  ),
              ],
            ),
          ),
        ],
      );
    });
  }
}
