// MR-POS-01 — Données de la recherche thérapeutique (maquette 3).
//
// AUCUNE correspondance médicale n'est inventée ici : les « domaines » sont
// les valeurs réelles de `pathologie` exposées par le backend
// (`/catalog/medications/pathologies`, table `medicine_indications`). Quand
// cette table est vide, la liste est vide et l'interface le dit explicitement.
import '../../../core/models/medication.dart';
import '../../../core/services/api_client.dart';
import '../../../core/services/api_list.dart';

/// Domaine thérapeutique réel = une valeur `pathologie` du catalogue.
class TherapeuticDomain {
  final String label;
  final int count;

  const TherapeuticDomain({required this.label, required this.count});

  factory TherapeuticDomain.fromJson(Map<String, dynamic> json) {
    final raw = json['pathologie'] ?? json['label'] ?? '';
    return TherapeuticDomain(
      label: '$raw'.trim(),
      count: (json['count'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Accès API testable (ApiClient.setClientForTesting) et sans état.
class TherapeuticService {
  TherapeuticService._();

  static final TherapeuticService instance = TherapeuticService._();

  /// GET /catalog/medications/pathologies — valeurs réelles, triées par le
  /// serveur (occurrences décroissantes).
  Future<List<TherapeuticDomain>> loadDomains() async {
    final r = await ApiClient.instance.get(
      '/catalog/medications/pathologies',
      timeout: const Duration(seconds: 15),
    );
    if (!r.success) {
      throw TherapeuticException(
          r.error?.readableMessage ?? 'Domaines thérapeutiques indisponibles');
    }
    return ApiList.of(r.data)
        .whereType<Map<String, dynamic>>()
        .map(TherapeuticDomain.fromJson)
        .where((d) => d.label.isNotEmpty)
        .toList();
  }

  /// GET /catalog/medications?pathologie=…&q=…
  ///
  /// - `domain` vide/null → pas de filtre pathologie ;
  /// - `query` vide → liste du domaine (ou catalogue) ;
  /// - les deux → intersection calculée côté Edge (medicine_indications).
  Future<List<Medication>> search({
    String? domain,
    String query = '',
  }) async {
    final params = <String, dynamic>{'limit': 60};
    final q = query.trim();
    if (q.isNotEmpty) params['q'] = q;
    final d = (domain ?? '').trim();
    if (d.isNotEmpty) params['pathologie'] = d;
    final r = await ApiClient.instance.get(
      '/catalog/medications',
      query: params,
      timeout: const Duration(seconds: 20),
    );
    if (!r.success) {
      throw TherapeuticException(
          r.error?.readableMessage ?? 'Recherche thérapeutique indisponible');
    }
    return ApiList.of(r.data).map(Medication.fromJson).toList();
  }

  /// Stock réel des produits affichés (GET /catalog/medications/stock).
  Future<Map<String, double>> loadStock(List<String> ids) async {
    if (ids.isEmpty) return const {};
    final r = await ApiClient.instance.get(
      '/catalog/medications/stock',
      query: {'ids': ids.take(100).join(',')},
      timeout: const Duration(seconds: 15),
    );
    if (!r.success || r.data is! List) return const {};
    final out = <String, double>{};
    for (final row in r.data as List) {
      if (row is Map) {
        out['${row['medication_id']}'] =
            (row['quantity'] as num?)?.toDouble() ?? 0;
      }
    }
    return out;
  }
}

class TherapeuticException implements Exception {
  final String message;
  const TherapeuticException(this.message);
  @override
  String toString() => message;
}
