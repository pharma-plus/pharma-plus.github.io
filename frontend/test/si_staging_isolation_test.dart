// RM-PHARMA+ — Test d'intégration RÉEL d'isolation A/B (STAGING uniquement).
//
// Ce test n'utilise AUCUN MockClient. Il n'est exécuté que si les variables
// d'environnement ci-dessous sont fournies par l'exploitant :
//   SI_STAGING_URL   = https://fsonhwzqkxbpltbwkgvz.supabase.co/functions/v1/pharma-api/api/v1
//   SI_TOKEN_A       = JWT du compte synthétique rattaché à la pharmacie A
//   SI_TOKEN_B       = JWT du compte synthétique rattaché à la pharmacie B
//   SI_PHARMACY_A_ID = UUID de la pharmacie A
//   SI_PHARMACY_B_ID = UUID de la pharmacie B
//
// Sans ces variables, il est SKIPPÉ explicitement : aucun test simulé n'est
// présenté comme une preuve d'isolation réelle.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

String? _env(String key) {
  final value = String.fromEnvironment(key);
  return value.isEmpty ? null : value;
}

http.Client? _client;
String get _base => _env('SI_STAGING_URL')!;

Map<String, String> _headers(String token) => {
      'Authorization': 'Bearer $token',
      'Content-Type': 'application/json',
    };

Future<Map<String, dynamic>> _getJson(String path, String token) async {
  final uri = Uri.parse('$_base$path');
  final res = await (_client ??= http.Client()).get(uri, headers: _headers(token));
  if (res.statusCode != 200) {
    throw StateError('HTTP ${res.statusCode} sur $path : ${res.body}');
  }
  return jsonDecode(res.body) as Map<String, dynamic>;
}

void main() {
  final ready = _env('SI_STAGING_URL') != null &&
      _env('SI_TOKEN_A') != null &&
      _env('SI_TOKEN_B') != null &&
      _env('SI_PHARMACY_A_ID') != null &&
      _env('SI_PHARMACY_B_ID') != null;
  final skipReason = ready
    ? null
    : 'STAGING non configuré (URL, jetons A/B ou ids pharmacies absents)';

  setUpAll(() {
    if (!ready) return;
    assert(
      _base.contains('fsonhwzqkxbpltbwkgvz'),
      'Ce test refuse toute cible autre que STAGING',
    );
  });

  tearDownAll(() => _client?.close());

  group('Isolation SI réelle A/B', skip: skipReason, () {
    test('A ne voit que A, B ne voit que B, et les jeux sont disjoints',
        () async {
      final a = await _getJson(
          '/sales/day/transactions?from=2026-11-01T00:00:00&to=2026-12-01T00:00:00&offsetMin=0&page=1&limit=200',
          _env('SI_TOKEN_A')!);
      final b = await _getJson(
          '/sales/day/transactions?from=2026-11-01T00:00:00&to=2026-12-01T00:00:00&offsetMin=0&page=1&limit=200',
          _env('SI_TOKEN_B')!);

      List<dynamic> rows(Map<String, dynamic> payload) {
        final data = payload['data'];
        return data is List ? data : const [];
      }

      final rowsA = rows(a);
      final rowsB = rows(b);
      for (final row in rowsA) {
        final pid = (row as Map)['pharmacy_id']?.toString();
        if (pid != null) expect(pid, _env('SI_PHARMACY_A_ID'));
      }
      for (final row in rowsB) {
        final pid = (row as Map)['pharmacy_id']?.toString();
        if (pid != null) expect(pid, _env('SI_PHARMACY_B_ID'));
      }
      final idsA = rowsA.map((r) => (r as Map)['id']?.toString()).toSet();
      final idsB = rowsB.map((r) => (r as Map)['id']?.toString()).toSet();
      expect(idsA.intersection(idsB), isEmpty,
          reason: 'aucune transaction ne doit apparaître chez les deux tenants');
    });

    test('un pharmacyId imposé par le client est ignoré côté serveur',
        () async {
      final other = _env('SI_PHARMACY_B_ID');
      final res = await (_client ??= http.Client()).get(
        Uri.parse(
            '$_base/sales/day/transactions?from=2026-11-01T00:00:00&to=2026-12-01T00:00:00&offsetMin=0&page=1&limit=200&pharmacyId=$other&pharmacy_id=$other'),
        headers: _headers(_env('SI_TOKEN_A')!),
      );
      expect(res.statusCode, 200);
      final payload = jsonDecode(res.body) as Map<String, dynamic>;
      final data = payload['data'];
      if (data is List) {
        for (final row in data) {
          final pid = (row as Map)['pharmacy_id']?.toString();
          if (pid != null) expect(pid, _env('SI_PHARMACY_A_ID'));
        }
      }
    });
  });
}
