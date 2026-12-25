import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;

import 'package:pharma_maroc_gold/core/models/medication.dart';
import 'package:pharma_maroc_gold/core/services/api_client.dart';
import 'package:pharma_maroc_gold/core/widgets/product_art.dart';
import 'package:pharma_maroc_gold/core/widgets/product_image_status.dart';
import 'package:pharma_maroc_gold/features/catalog/catalog_image_admin.dart';

Widget _wrap(Widget child) => MaterialApp(
      theme: ThemeData.light(),
      home: Scaffold(body: Center(child: child)),
    );

void main() {
  group('Medication.fromJson — workflow photo Session 3', () {
    test('sans colonnes image_status : défaut missing, jamais vérifiée', () {
      final m = Medication.fromJson({
        'id': 'med-1',
        'name': 'Paracétamol 500 mg',
        'photo_url': 'https://exemple.test/photo.jpg',
      });
      expect(m.imageStatus, 'missing');
      expect(m.hasImageWorkflow, isFalse);
      // Une photo_url pré-existante n'est JAMAIS auto-affichée comme exacte.
      expect(m.hasVerifiedPhoto, isFalse);
      expect(m.photoUrl, 'https://exemple.test/photo.jpg');
    });

    test('parse tous les champs additifs et la preuve de vérification', () {
      final m = Medication.fromJson({
        'id': 'med-2',
        'name': 'Amoxicilline 1 g',
        'dci': 'Amoxicilline',
        'dosage': '1 g',
        'form': 'Comprimé',
        'presentation': 'Boîte de 14',
        'photo_url': 'https://exemple.test/amox-1g-14.jpg',
        'image_status': 'verified',
        'image_source_type': 'manufacturer_official',
        'image_source_url': 'https://exemple.test/notice-amox-1g-14',
        'image_verified_at': '2026-12-25T10:00:00Z',
        'image_verified_by': 'user-1',
        'image_review_note': 'Conforme',
        'units_per_box': 14,
        'packaging_type': 'boîte',
        'volume_weight': '14 comprimés',
        'amm_number': 'AMM-0001',
      });
      expect(m.hasImageWorkflow, isTrue);
      expect(m.imageStatus, 'verified');
      expect(m.hasVerifiedPhoto, isTrue);
      expect(m.unitsPerBox, 14);
      expect(m.packagingType, 'boîte');
      expect(m.volumeWeight, '14 comprimés');
      expect(m.ammNumber, 'AMM-0001');
      expect(m.imageSourceType, 'manufacturer_official');
      expect(m.imageVerifiedBy, 'user-1');
    });

    test('verified sans URL ou URL vide => hasVerifiedPhoto false', () {
      final m = Medication.fromJson({
        'id': 'med-3',
        'name': 'Test',
        'image_status': 'verified',
        'photo_url': '   ',
      });
      expect(m.hasVerifiedPhoto, isFalse);
    });

    test('statut inconnu normalisé en missing pour l\'affichage', () {
      final m = Medication.fromJson({
        'id': 'med-4',
        'name': 'Test',
        'image_status': 'auto_validated',
      });
      expect(ProductImageStatus.normalize(m.imageStatus),
          ProductImageStatus.missing);
    });
  });

  group('ProductImageStatus — règles absolues', () {
    test('6 statuts exacts', () {
      expect(ProductImageStatus.all, [
        'missing',
        'discovered',
        'ambiguous',
        'verified',
        'rejected',
        'needs_review',
      ]);
    });

    test('seule une photo verified + URL est affichable', () {
      expect(
          ProductImageStatus.canDisplayPhoto(
              'verified', 'https://exemple.test/p.jpg'),
          isTrue);
      for (final s in [
        'missing',
        'discovered',
        'ambiguous',
        'rejected',
        'needs_review',
        null,
        'unknown',
      ]) {
        expect(
            ProductImageStatus.canDisplayPhoto(
                s, 'https://exemple.test/p.jpg'),
            isFalse,
            reason: 'statut $s ne doit jamais afficher la photo');
      }
      expect(ProductImageStatus.canDisplayPhoto('verified', null), isFalse);
      expect(ProductImageStatus.canDisplayPhoto('verified', '  '), isFalse);
    });

    test('chaque statut a un libellé et une description explicites', () {
      for (final s in ProductImageStatus.all) {
        expect(ProductImageStatus.label(s), isNotEmpty);
        expect(ProductImageStatus.description(s), isNotEmpty);
        expect(ProductImageStatus.isValid(s), isTrue);
      }
      expect(ProductImageStatus.isValid('n_importe_quoi'), isFalse);
    });
  });

  group('ProductThumb — visuel neutre obligatoire', () {
    testWidgets('statut missing + URL => Photo non disponible, aucune Image',
        (tester) async {
      await tester.pumpWidget(_wrap(const ProductThumb(
        art: ProductArt.generic,
        image: 'https://exemple.test/photo.jpg',
        status: 'missing',
        tint: Colors.green,
        size: 84,
      )));
      expect(find.text('Photo non disponible'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('statut needs_review + URL => visuel neutre', (tester) async {
      await tester.pumpWidget(_wrap(const ProductThumb(
        art: ProductArt.generic,
        image: 'https://exemple.test/photo.jpg',
        status: 'needs_review',
        tint: Colors.green,
        size: 84,
      )));
      expect(find.text('Photo non disponible'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('statut verified sans URL => visuel neutre', (tester) async {
      await tester.pumpWidget(_wrap(const ProductThumb(
        art: ProductArt.generic,
        image: null,
        status: 'verified',
        tint: Colors.green,
        size: 84,
      )));
      expect(find.text('Photo non disponible'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('statut verified + URL http => Image affichée', (tester) async {
      await tester.pumpWidget(_wrap(const ProductThumb(
        art: ProductArt.generic,
        image: 'https://exemple.test/exacte.jpg',
        status: 'verified',
        tint: Colors.green,
        size: 84,
      )));
      expect(find.byType(Image), findsOneWidget);
      expect(find.text('Photo non disponible'), findsNothing);
    });

    testWidgets('sans statut (mode historique) : illustration peinte conservée',
        (tester) async {
      await tester.pumpWidget(_wrap(const ProductThumb(
        art: ProductArt.generic,
        image: null,
        tint: Colors.green,
        size: 40,
      )));
      expect(find.byType(CustomPaint), findsWidgets);
      expect(find.text('Photo non disponible'), findsNothing);
    });
  });

  group('Validation de la preuve humaine', () {
    const photo = 'https://exemple.test/p.jpg';
    const source = 'https://ammps.gov.ma/recherche-medicaments';

    test('preuve complète valide', () {
      expect(
          validateImageVerification(
              photoUrl: photo,
              sourceType: 'ammps_official',
              sourceUrl: source),
          isNull);
    });

    test('URL photo manquante ou non http(s)', () {
      expect(
          validateImageVerification(
              photoUrl: '',
              sourceType: 'ammps_official',
              sourceUrl: source),
          contains('URL de la photo'));
      expect(
          validateImageVerification(
              photoUrl: 'file:///tmp/p.jpg',
              sourceType: 'ammps_official',
              sourceUrl: source),
          contains('http(s)'));
    });

    test('type de source requis et contrôlé', () {
      expect(
          validateImageVerification(
              photoUrl: photo, sourceType: null, sourceUrl: source),
          contains('Type de source'));
      expect(
          validateImageVerification(
              photoUrl: photo, sourceType: 'ia_generative', sourceUrl: source),
          contains('Type de source'));
    });

    test('URL source (preuve) requise et http(s)', () {
      expect(
          validateImageVerification(
              photoUrl: photo,
              sourceType: 'ammps_official',
              sourceUrl: ''),
          contains('URL de la source'));
      expect(
          validateImageVerification(
              photoUrl: photo,
              sourceType: 'ammps_official',
              sourceUrl: 'javascript:alert(1)'),
          contains('http(s)'));
    });

    test('identité non enregistrée => vérification bloquée', () {
      expect(
          validateImageVerification(
              photoUrl: photo,
              sourceType: 'ammps_official',
              sourceUrl: source,
              identityDirty: true),
          contains('corrections d\'identité'));
    });

    test('rejet exige un motif', () {
      expect(validateImageRejection(null), isNotNull);
      expect(validateImageRejection('   '), isNotNull);
      expect(validateImageRejection('Mauvaise présentation'), isNull);
    });
  });

  group('CatalogImageStats — compteurs réels', () {
    test('agrégation et format imposé', () {
      final stats = CatalogImageStats.fromStatuses([
        'verified',
        'verified',
        'discovered',
        'ambiguous',
        'needs_review',
        'missing',
        'rejected',
        null,
        'statut_inconnu',
      ]);
      expect(stats.total, 9);
      expect(stats.verified, 2);
      expect(stats.found, 5);
      expect(stats.missing, 3);
      expect(stats.ambiguous, 1);
      expect(stats.rejected, 1);
      expect(stats.discovered, 1);
      expect(stats.needsReview, 1);
      expect(stats.counterLine, '9 | 5 | 2 | 3 | 1 | 1');
      expect(stats.total,
          stats.found + stats.missing + stats.rejected);
    });

    test('catalogue vide : aucun compteur inventé', () {
      const stats = CatalogImageStats.empty();
      expect(stats.counterLine, '0 | 0 | 0 | 0 | 0 | 0');
      expect(stats.verifiedRatio, 0);
    });
  });

  group('CatalogImagePayloads — PATCH partiels', () {
    final med = Medication.fromJson({
      'id': 'med-9',
      'name': 'Ibuprofène 400 mg',
      'dci': 'Ibuprofène',
      'dosage': '400 mg',
      'form': 'Comprimé',
      'presentation': 'Boîte de 20',
      'laboratory_name': 'Labo X',
      'barcode_ean13': '3400930000000',
      'amm_number': 'AMM-X',
      'image_status': 'missing',
    });

    test('verify : preuve complète + snapshot identité + note effacée', () {
      final now = DateTime.utc(2026, 12, 25, 12, 0, 0);
      final p = CatalogImagePayloads.verify(
        m: med,
        photoUrl: 'https://exemple.test/ibu-400-20.jpg',
        sourceType: 'manufacturer_official',
        sourceUrl: 'https://exemple.test/labo-x-ibu-400-20',
        userId: 'user-42',
        now: now,
      );
      expect(p['image_status'], 'verified');
      expect(p['photo_url'], 'https://exemple.test/ibu-400-20.jpg');
      expect(p['image_source_type'], 'manufacturer_official');
      expect(p['image_source_url'], 'https://exemple.test/labo-x-ibu-400-20');
      expect(p['image_verified_at'], '2026-12-25T12:00:00.000Z');
      expect(p['image_verified_by'], 'user-42');
      expect(p.containsKey('image_review_note'), isTrue);
      expect(p['image_review_note'], isNull);
      final snap = p['image_verified_snapshot'] as Map<String, dynamic>;
      expect(snap['name'], 'Ibuprofène 400 mg');
      expect(snap['dosage'], '400 mg');
      expect(snap['presentation'], 'Boîte de 20');
      expect(snap['laboratory_name'], 'Labo X');
      expect(snap['amm_number'], 'AMM-X');
      expect(snap['verified_by'], 'user-42');
    });

    test('replace/import : statut needs_review et preuve remise à zéro', () {
      final p = CatalogImagePayloads.replacePhoto(
        photoUrl: ' https://exemple.test/new.jpg ',
        sourceType: 'authorized_distributor',
        sourceUrl: ' https://exemple.test/src ',
        userId: 'user-1',
      );
      expect(p['image_status'], 'needs_review');
      expect(p['photo_url'], 'https://exemple.test/new.jpg');
      expect(p['image_source_url'], 'https://exemple.test/src');
      expect(p['image_verified_at'], isNull);
      expect(p['image_verified_by'], isNull);
      expect(p['image_verified_snapshot'], isNull);
    });

    test('replace avec URL vide => missing', () {
      final p = CatalogImagePayloads.replacePhoto(
        photoUrl: '   ',
        sourceType: null,
        sourceUrl: null,
        userId: 'u',
      );
      expect(p['image_status'], 'missing');
      expect(p['photo_url'], isNull);
    });

    test('reject : motif conservé, preuve supprimée', () {
      final p = CatalogImagePayloads.reject(
          note: ' Photo floue ', userId: 'user-1');
      expect(p['image_status'], 'rejected');
      expect(p['image_review_note'], 'Photo floue');
      expect(p['image_verified_at'], isNull);
      expect(p['image_verified_by'], isNull);
      expect(p['image_verified_snapshot'], isNull);
    });

    test('resetForSearch : tout effacé sauf photo_url (non touchée)', () {
      final p = CatalogImagePayloads.resetForSearch(userId: 'user-1');
      expect(p['image_status'], 'missing');
      expect(p['image_source_type'], isNull);
      expect(p['image_source_url'], isNull);
      expect(p['image_verified_at'], isNull);
      expect(p['image_verified_by'], isNull);
      expect(p['image_verified_snapshot'], isNull);
      expect(p['image_review_note'], isNull);
      expect(p.containsKey('photo_url'), isFalse);
    });
  });

  group('CatalogImageService.fetchStats — GET paginé réel (MockClient)', () {
    tearDown(() {
      ApiClient.resetClientForTesting();
    });

    test('cumule les pages et calcule les compteurs', () async {
      var calls = 0;
      ApiClient.setClientForTesting(http_testing.MockClient((req) async {
        calls++;
        expect(req.url.queryParameters['select'], 'id,image_status');
        expect(req.url.queryParameters['limit'], '2');
        expect(req.url.queryParameters['page'], calls == 1 ? '1' : '2');
        final rows = calls == 1
            ? [
                {'id': 'a', 'image_status': 'verified'},
                {'id': 'b', 'image_status': 'needs_review'},
              ]
            : [
                {'id': 'c', 'image_status': 'missing'},
              ];
        return http.Response(
          jsonEncode({
            'data': rows,
            'meta': {'total': 3},
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }));
      final stats =
          await CatalogImageService.fetchStats(pageSize: 2, maxPages: 5);
      expect(calls, 2);
      expect(stats.total, 3);
      expect(stats.verified, 1);
      expect(stats.needsReview, 1);
      expect(stats.missing, 1);
      expect(stats.found, 2);
      expect(stats.counterLine, '3 | 2 | 1 | 1 | 0 | 0');
    });

    test('erreur API sur la première page => exception (pas de 0 inventé)',
        () async {
      ApiClient.setClientForTesting(http_testing.MockClient((req) async {
        return http.Response(
          jsonEncode({
            'error': {'code': 'PGRST204', 'message': 'colonne absente'}
          }),
          400,
          headers: {'content-type': 'application/json'},
        );
      }));
      await expectLater(
        CatalogImageService.fetchStats(pageSize: 2, maxPages: 2),
        throwsA(isA<Exception>()),
      );
    });
  });
}
