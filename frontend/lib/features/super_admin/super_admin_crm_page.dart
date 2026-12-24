/// ============================================================
/// SUPER ADMIN — Compatibilité : le portail CRM est désormais intégré
/// au shell unifié SuperAdminShell (section « crm »).
/// Ce wrapper conserve l'API publique historique (SuperAdminCRMPage) sans
/// dupliquer modules, routes ni formulaires.
/// ============================================================
import 'package:flutter/material.dart';

import 'super_admin_shell.dart';

/// Référence conservée pour la rétention tree-shaking (main.dart / app.dart).
final Type _superAdminCRMPageRef = SuperAdminCRMPage;

/// Ancien point d'entrée CRM : redirige vers le shell Super Admin unifié.
class SuperAdminCRMPage extends StatelessWidget {
  const SuperAdminCRMPage({super.key});

  @override
  Widget build(BuildContext context) {
    return const SuperAdminShell(initialSection: 'crm');
  }

  // Évite un avertissement d'inutilisation tout en gardant une seule source.
  static void retain() => _superAdminCRMPageRef.toString();
}
