import 'package:flutter/material.dart';

/// Statuts du workflow photo catalogue (Session 3).
///
/// Regle absolue : une photo n'est affichee comme exacte QUE si son statut
/// est [verified] ET qu'une URL est presente. Tout autre statut produit un
/// visuel neutre « Photo non disponible » : jamais de photo de marque,
/// d'IA ou approximative attribuee a une presentation.
abstract final class ProductImageStatus {
  ProductImageStatus._();

  static const String missing = 'missing';
  static const String discovered = 'discovered';
  static const String ambiguous = 'ambiguous';
  static const String verified = 'verified';
  static const String rejected = 'rejected';
  static const String needsReview = 'needs_review';

  static const List<String> all = [
    missing,
    discovered,
    ambiguous,
    verified,
    rejected,
    needsReview,
  ];

  static bool isValid(String? status) =>
      status != null && all.contains(status);

  /// Normalise une valeur inconnue en [missing] (aucune validation implicite).
  static String normalize(String? status) =>
      isValid(status) ? status! : missing;

  /// Vrai uniquement si la photo est verifiee ET exploitable.
  static bool canDisplayPhoto(String? status, String? photoUrl) =>
      status == verified &&
      photoUrl != null &&
      photoUrl.trim().isNotEmpty;

  static String label(String? status) {
    switch (status) {
      case discovered:
        return 'Photo trouvée (à vérifier)';
      case ambiguous:
        return 'Photo ambiguë';
      case verified:
        return 'Photo vérifiée';
      case rejected:
        return 'Photo rejetée';
      case needsReview:
        return 'Photo à vérifier';
      case missing:
      default:
        return 'Photo manquante';
    }
  }

  static String description(String? status) {
    switch (status) {
      case discovered:
        return 'Une source a été identifiée mais la correspondance '
            'présentation/photo n\'a pas encore été validée par un humain.';
      case ambiguous:
        return 'Plusieurs présentations ou plusieurs photos candidates : '
            'aucune photo ne peut être attribuée sans arbitrage humain.';
      case verified:
        return 'Photo validée par un humain avec source et preuve '
            'enregistrées (date, vérificateur, identité de présentation).';
      case rejected:
        return 'Photo refusée (non conforme, mauvaise présentation ou '
            'qualité insuffisante). Un remplacement est nécessaire.';
      case needsReview:
        return 'Photo présente mais non vérifiée : elle n\'est pas affichée '
            'comme photo exacte tant qu\'un humain ne l\'a pas validée.';
      case missing:
      default:
        return 'Aucune photo fiable disponible pour cette présentation.';
    }
  }

  static IconData icon(String? status) {
    switch (status) {
      case discovered:
        return Icons.travel_explore_outlined;
      case ambiguous:
        return Icons.help_outline_rounded;
      case verified:
        return Icons.verified_outlined;
      case rejected:
        return Icons.hide_image_outlined;
      case needsReview:
        return Icons.rate_review_outlined;
      case missing:
      default:
        return Icons.image_not_supported_outlined;
    }
  }

  /// Couleur de TEXTE a contraste WCAG AA (>= 4.5:1) sur fond clair/sombre.
  static Color foreground(BuildContext context, String? status) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    switch (status) {
      case discovered:
        return dark ? const Color(0xFF8CCBEF) : const Color(0xFF1B5F8A);
      case ambiguous:
        return dark ? const Color(0xFFF4C06A) : const Color(0xFF8A5300);
      case verified:
        return dark ? const Color(0xFF7FD3A3) : const Color(0xFF17603C);
      case rejected:
        return dark ? const Color(0xFFFF8A80) : const Color(0xFFB42318);
      case needsReview:
        return dark ? const Color(0xFFC8B0F0) : const Color(0xFF5B3F8C);
      case missing:
      default:
        return dark ? const Color(0xFFC3CCD4) : const Color(0xFF4D5862);
    }
  }

  static Color tint(BuildContext context, String? status) =>
      foreground(context, status).withValues(alpha: 0.12);
}
