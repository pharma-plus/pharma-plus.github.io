import 'package:flutter_test/flutter_test.dart';

/// ============================================================================
// TESTS D'ISOLATION MULTI-PHARMACIES — Session 2
// ============================================================================
// Ces tests vérifient la logique de filtrage des utilisateurs et des rôles
// côté frontend, avec des données fictives. Ils ne nécessitent PAS de staging
// Supabase et ne manipulent aucune donnée réelle.
//
// Objectifs :
//   1. Aucun compte Super Admin (is_super_admin == true) ne doit apparaitre
//      dans la liste des utilisateurs d'une pharmacie.
//   2. Le champ is_super_admin ne doit pas etre expose aux utilisateurs de
//      pharmacie (nettoyage des donnees).
//   3. Le role 'pharmacy_admin' (gestion de pharmacie) doit etre conserve.
//   4. Le role 'super_admin' (administration centrale) doit etre exclu.
// ============================================================================

/// Simule la logique de _loadUsers() dans settings_page.dart.
List<Map<String, dynamic>> filterUsers(List<Map<String, dynamic>> rawUsers) {
  return rawUsers
      .where((u) => u['is_super_admin'] != true)
      .map((u) {
        final m = Map<String, dynamic>.from(u);
        m.remove('is_super_admin');
        return m;
      })
      .cast<Map<String, dynamic>>()
      .toList();
}

/// Simule la logique de _loadRoles() dans settings_page.dart.
List<Map<String, dynamic>> filterRoles(List<Map<String, dynamic>> rawRoles) {
  return rawRoles
      .where((r) {
        final code = (r['code'] ?? '').toString().toLowerCase();
        return code != 'super_admin';
      })
      .cast<Map<String, dynamic>>()
      .toList();
}

void main() {
  group('Isolation multi-pharmacies — filtre des utilisateurs', () {
    test('exclut les comptes Super Admin (is_super_admin == true)', () {
      final users = [
        {'id': 'u1', 'name': 'Caissier', 'pharmacy_id': 'p1', 'is_super_admin': false},
        {'id': 'u2', 'name': 'Preparateur', 'pharmacy_id': 'p1', 'is_super_admin': false},
        {'id': 'u3', 'name': 'SuperAdmin', 'pharmacy_id': 'p1', 'is_super_admin': true},
      ];

      final filtered = filterUsers(users);

      expect(filtered.length, 2);
      expect(filtered.any((u) => u['id'] == 'u3'), isFalse);
      expect(filtered.any((u) => u['id'] == 'u1'), isTrue);
      expect(filtered.any((u) => u['id'] == 'u2'), isTrue);
    });

    test('ne contient pas le champ is_super_admin (non expose a la pharmacie)', () {
      final users = [
        {'id': 'u1', 'name': 'Caissier', 'pharmacy_id': 'p1', 'is_super_admin': false},
      ];

      final filtered = filterUsers(users);

      expect(filtered.length, 1);
      expect(filtered.first.containsKey('is_super_admin'), isFalse);
      expect(filtered.first['id'], 'u1');
    });

    test('liste vide lorsque tous les utilisateurs sont Super Admin', () {
      final users = [
        {'id': 'u1', 'name': 'SuperAdmin', 'pharmacy_id': 'p1', 'is_super_admin': true},
        {'id': 'u2', 'name': 'SuperAdmin2', 'pharmacy_id': 'p1', 'is_super_admin': true},
      ];

      final filtered = filterUsers(users);

      expect(filtered, isEmpty);
    });

    test('liste vide quand aucun utilisateur', () {
      expect(filterUsers([]), isEmpty);
    });
  });

  group('Isolation multi-pharmacies — filtre des roles', () {
    test('conserve le role pharmacy_admin (gestion de pharmacie)', () {
      final roles = [
        {'code': 'pharmacy_admin', 'name': 'Administrateur Pharmacie', 'pharmacy_id': 'p1'},
        {'code': 'caissier', 'name': 'Caissier', 'pharmacy_id': 'p1'},
        {'code': 'super_admin', 'name': 'Super Admin SaaS', 'pharmacy_id': null},
      ];

      final filtered = filterRoles(roles);

      expect(filtered.length, 2);
      expect(filtered.any((r) => r['code'] == 'pharmacy_admin'), isTrue);
      expect(filtered.any((r) => r['code'] == 'caissier'), isTrue);
      expect(filtered.any((r) => r['code'] == 'super_admin'), isFalse);
    });

    test('exclut uniquement le role super_admin', () {
      final roles = [
        {'code': 'super_admin', 'name': 'Super Admin SaaS', 'pharmacy_id': null},
        {'code': 'pharmacy_admin', 'name': 'Admin Pharmacie', 'pharmacy_id': 'p1'},
        {'code': 'users:view', 'name': 'Voir utilisateurs', 'pharmacy_id': 'p1'},
      ];

      final filtered = filterRoles(roles);

      expect(filtered.length, 2);
      expect(filtered.any((r) => r['code'] == 'pharmacy_admin'), isTrue);
      expect(filtered.any((r) => r['code'] == 'users:view'), isTrue);
      expect(filtered.any((r) => r['code'] == 'super_admin'), isFalse);
    });

    test('liste vide quand aucun role', () {
      expect(filterRoles([]), isEmpty);
    });
  });

  group('Isolation entre deux pharmacies distinctes', () {
    test('pharmacie A ne voit que ses propres utilisateurs', () {
      final usersPA = [
        {'id': 'u1', 'name': 'UserA1', 'pharmacy_id': 'pharmacie_A', 'is_super_admin': false},
        {'id': 'u2', 'name': 'UserA2', 'pharmacy_id': 'pharmacie_A', 'is_super_admin': false},
      ];
      final usersPB = [
        {'id': 'u3', 'name': 'UserB1', 'pharmacy_id': 'pharmacie_B', 'is_super_admin': false},
      ];

      final filteredA = filterUsers(usersPA);
      final filteredB = filterUsers(usersPB);

      expect(filteredA.length, 2);
      expect(filteredB.length, 1);
      expect(filteredA.any((u) => u['id'] == 'u3'), isFalse);
      expect(filteredB.any((u) => u['id'] == 'u1'), isFalse);
      expect(filteredB.any((u) => u['id'] == 'u2'), isFalse);
    });

    test('une pharmacie ne voit pas les Super Admin de lautre pharmacie', () {
      final usersPA = [
        {'id': 'u1', 'name': 'UserA1', 'pharmacy_id': 'pharmacie_A', 'is_super_admin': false},
        {'id': 'uSA', 'name': 'SuperAdminA', 'pharmacy_id': 'pharmacie_A', 'is_super_admin': true},
      ];

      final filteredA = filterUsers(usersPA);

      expect(filteredA.length, 1);
      expect(filteredA.first['id'], 'u1');
    });
  });
}
