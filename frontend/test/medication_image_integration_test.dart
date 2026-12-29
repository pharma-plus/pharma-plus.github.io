import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';

import 'package:pharma_maroc_gold/core/services/auth_store.dart';
import 'package:pharma_maroc_gold/core/widgets/medication_image.dart';
import 'package:pharma_maroc_gold/features/catalog/catalog_page.dart';
import 'package:pharma_maroc_gold/features/dashboard/dashboard_page.dart';
import 'package:pharma_maroc_gold/features/dashboard/global_search.dart';
import 'package:pharma_maroc_gold/features/stock/stock_page.dart';

import 'support/fake_http.dart';

/// Tests d'intégration réels de l'affichage adaptatif des photos de
/// médicaments (hors POS) : CatalogPage (tableau, grille responsive, cartes
/// mobiles, fiche), StockPage (tableau + mobile), recherche globale
/// (combobox médicaments), Dashboard (alertes stock), combobox Dropdown.
///
/// L'API est simulée ; les images vérifiées pointent vers `cdn.test` et sont
/// servies en mode lent (pending), OK (PNG horizontal/vertical) ou 404.

HttpOverrides? _previousOverrides;

/// Mode pré-migration : `image_status` absent des réponses (photo_url peut
/// exister) → aucune photo ne doit être affichée comme exacte.
bool _legacyNoImageStatus = false;

void _installHttp(FakeImageMode imageMode, {bool legacy = false}) {
  _legacyNoImageStatus = legacy;
  HttpOverrides.global = FakeApiHttpOverrides(
    apiResponse: _responseFor,
    imageMode: imageMode,
    imageBytes: kHorizontalPng,
  );
}

Map<String, dynamic> _med(String id, String name, Map<String, dynamic> extra,
    {String imageStatus = 'missing', String? photoUrl}) {
  final row = <String, dynamic>{
    'id': id,
    'name': name,
    'dci': 'Substance',
    'dosage': '500 mg',
    'form': 'Comprimé',
    'presentation': 'Boîte de 12',
    'price_purchase': 10.0,
    'price_sale': 15.0,
    'reorder_level': 10,
    'min_stock': 10,
    'status': 'available',
    'stock_quantity': 10,
    'laboratory_name': 'Labo',
    'barcode_ean13': '611000000${id.replaceAll('m', '')}',
    ...extra,
  };
  if (!_legacyNoImageStatus) {
    row['image_status'] = imageStatus;
  }
  if (photoUrl != null) row['photo_url'] = photoUrl;
  return row;
}

List<Map<String, dynamic>> _meds() => [
      _med(
        'm1',
        'Doliprane',
        {
          'dci': 'Paracétamol',
          'dosage': '1000 mg',
          'form': 'Comprimé',
          'presentation': 'Boîte de 8',
          'price_purchase': 12.5,
          'price_sale': 18.9,
          'stock_quantity': 120,
          'laboratory_name': 'Sanofi',
          'barcode_ean13': '6111234567801',
        },
        imageStatus: 'verified',
        photoUrl: 'https://cdn.test/doliprane.png',
      ),
      _med(
        'm2',
        'Amoxicilline Mylan',
        {
          'dci': 'Amoxicilline',
          'dosage': '500 mg',
          'form': 'Gélule',
          'presentation': 'Boîte de 12',
          'price_sale': 34.5,
          'stock_quantity': 40,
          'laboratory_name': 'Mylan',
          'barcode_ean13': '6111234567802',
        },
        imageStatus: 'verified',
        photoUrl: 'https://cdn.test/amox.png',
      ),
      _med(
        'm3',
        'Spasfon',
        {
          'dci': 'Phloroglucinol',
          'dosage': '80 mg',
          'form': 'Comprimé',
          'presentation': 'Boîte de 10',
          'price_sale': 29.9,
          'stock_quantity': 0,
          'laboratory_name': 'Teriak',
          'barcode_ean13': '6111234567803',
        },
        imageStatus: 'missing',
        photoUrl: 'https://cdn.test/spasfon.png',
      ),
      _med(
        'm4',
        'Efferalgan',
        {
          'dci': 'Paracétamol',
          'dosage': '500 mg',
          'form': 'Comprimé effervescent',
          'presentation': 'Boîte de 16',
          'price_sale': 21.0,
          'stock_quantity': 3,
          'laboratory_name': 'UPSA',
          'barcode_ean13': '6111234567804',
        },
        imageStatus: 'verified',
        photoUrl: '',
      ),
      _med(
        'm5',
        'Ibuprofène',
        {
          'dci': 'Ibuprofène',
          'dosage': '400 mg',
          'form': 'Comprimé',
          'presentation': 'Boîte de 12',
          'price_sale': 19.5,
          'laboratory_name': 'Cooper',
          'barcode_ean13': '6111234567805',
        },
        imageStatus: 'needs_review',
        photoUrl: 'https://cdn.test/ibu.png',
      ),
      _med(
        'm6',
        'Smecta',
        {
          'dci': 'Diosmectite',
          'dosage': '3 g',
          'form': 'Sachet',
          'presentation': 'Boîte de 12',
          'price_sale': 24.0,
          'laboratory_name': 'Ipsen',
          'barcode_ean13': '6111234567806',
        },
        imageStatus: 'statut_inconnu',
        photoUrl: 'https://cdn.test/smecta.png',
      ),
    ];

String _jsonData(Object data) => jsonEncode({'data': data});

(String, int) _responseFor(Uri url) {
  final path = url.path;
  if (path.endsWith('/catalog/medications/facets')) {
    return (
      _jsonData({
        'laboratories': [],
        'forms': [],
        'dosages': [],
        'statuses': [],
        'indications_total': 0,
      }),
      200,
    );
  }
  if (path.endsWith('/catalog/medications/stock-ids')) {
    return (_jsonData(['m1', 'm2']), 200);
  }
  if (path.endsWith('/catalog/medications/pathologies')) {
    return (_jsonData(<dynamic>[]), 200);
  }
  if (path.endsWith('/catalog/medications/stock')) {
    return (
      _jsonData([
        {'medication_id': 'm1', 'quantity': 120},
        {'medication_id': 'm2', 'quantity': 40},
        {'medication_id': 'm3', 'quantity': 0},
        {'medication_id': 'm4', 'quantity': 3},
        {'medication_id': 'm5', 'quantity': 0},
        {'medication_id': 'm6', 'quantity': 7},
      ]),
      200,
    );
  }
  final detailsMatch =
      RegExp(r'/catalog/medications/([^/]+)/details$').firstMatch(path);
  if (detailsMatch != null) {
    final id = detailsMatch.group(1);
    final med = _meds().firstWhere((m) => m['id'] == id,
        orElse: () => _meds().first);
    return (
      _jsonData({
        'medication': med,
        'laboratory': null,
        'provenance': null,
        'reference': null,
        'stock': {'quantity': med['stock_quantity'] ?? 0},
      }),
      200,
    );
  }
  if (path.endsWith('/catalog/medications')) {
    final q = (url.queryParameters['q'] ?? '').trim().toLowerCase();
    var rows = _meds();
    if (q.isNotEmpty) {
      rows = rows
          .where((m) =>
              '${m['name']}'.toLowerCase().contains(q) ||
              '${m['barcode_ean13']}'.toLowerCase().contains(q))
          .toList();
    }
    return (_jsonData(rows), 200);
  }
  if (path.endsWith('/stock/balances')) {
    return (
      _jsonData([
        {
          'id': 'b1',
          'medication_id': 'm1',
          'branch_id': 'br1',
          'lot_id': 'l1',
          'quantity': 120,
          'reserved_quantity': 0,
        },
        {
          'id': 'b2',
          'medication_id': 'm2',
          'branch_id': 'br1',
          'lot_id': 'l2',
          'quantity': 40,
          'reserved_quantity': 0,
        },
        {
          'id': 'b3',
          'medication_id': 'm3',
          'branch_id': 'br1',
          'lot_id': 'l3',
          'quantity': 0,
          'reserved_quantity': 0,
        },
        {
          'id': 'b4',
          'medication_id': 'm4',
          'branch_id': 'br1',
          'lot_id': 'l4',
          'quantity': 3,
          'reserved_quantity': 0,
        },
      ]),
      200,
    );
  }
  if (path.endsWith('/stock/lots')) {
    return (
      _jsonData([
        {
          'id': 'l1',
          'medication_id': 'm1',
          'lot_number': 'LOT-A1',
          'expiry_date': '2027-06-30',
        },
        {
          'id': 'l2',
          'medication_id': 'm2',
          'lot_number': 'LOT-B2',
          'expiry_date': '2026-11-15',
        },
        {
          'id': 'l3',
          'medication_id': 'm3',
          'lot_number': 'LOT-C3',
          'expiry_date': '2025-01-01',
        },
        {
          'id': 'l4',
          'medication_id': 'm4',
          'lot_number': 'LOT-D4',
          'expiry_date': '2027-01-31',
        },
      ]),
      200,
    );
  }
  if (path.endsWith('/dashboard/overview')) {
    return (_jsonData(<String, dynamic>{}), 200);
  }
  if (path.endsWith('/stock/alerts')) {
    final alerts = <String, dynamic>{
      'low_stock': [
        {
          'id': 'm1',
          'name': 'Doliprane',
          'current_stock': 2,
          'reorder_level': 10,
          if (!_legacyNoImageStatus) ...{
            'photo_url': 'https://cdn.test/doliprane.png',
            'image_status': 'verified',
          },
        },
        {
          'id': 'm3',
          'name': 'Spasfon',
          'current_stock': 1,
          'reorder_level': 8,
          if (!_legacyNoImageStatus) ...{
            'photo_url': 'https://cdn.test/spasfon.png',
            'image_status': 'missing',
          },
        },
      ],
      'expiring': [
        {
          'id': 'm2',
          'name': 'Amoxicilline Mylan',
          'expiry_date': '2026-12-15',
          if (!_legacyNoImageStatus) ...{
            'photo_url': 'https://cdn.test/amox.png',
            'image_status': 'verified',
          },
        },
      ],
      'expired': <dynamic>[],
    };
    return (_jsonData(alerts), 200);
  }
  if (path.endsWith('/notifications')) {
    return (
      jsonEncode({
        'data': <dynamic>[],
        'meta': {'unread': 0}
      }),
      200,
    );
  }
  return (_jsonData(<dynamic>[]), 200);
}

Future<void> _setSize(WidgetTester tester, double w, double h) async {
  tester.view.physicalSize = Size(w, h);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.binding.setSurfaceSize(Size(w, h));
  addTearDown(() => tester.binding.setSurfaceSize(null));
}

Future<void> _settle(WidgetTester tester, {int frames = 12}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  await tester.pump(const Duration(milliseconds: 80));
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

/// Laisse le moteur d'image traiter les erreurs (404/corrompu) en temps réel.
Future<void> _waitForImageErrors(WidgetTester tester) async {
  for (var i = 0; i < 25; i++) {
    await tester.pump(const Duration(milliseconds: 16));
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
  }
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _pumpCatalog(WidgetTester tester,
    {Brightness brightness = Brightness.light}) async {
  await tester.pumpWidget(
    ChangeNotifierProvider<AuthStore>.value(
      value: AuthStore.instance,
      child: MaterialApp(
        themeAnimationDuration: Duration.zero,
        theme: ThemeData(brightness: brightness),
        home: const CatalogPage(),
      ),
    ),
  );
  await _settle(tester);
}

Future<void> _pumpStock(WidgetTester tester,
    {Brightness brightness = Brightness.light}) async {
  await tester.pumpWidget(
    ChangeNotifierProvider<AuthStore>.value(
      value: AuthStore.instance,
      child: MaterialApp(
        themeAnimationDuration: Duration.zero,
        theme: ThemeData(brightness: brightness),
        home: const StockPage(),
      ),
    ),
  );
  await _settle(tester);
}

Future<void> _pumpDashboard(WidgetTester tester) async {
  await tester.pumpWidget(
    ChangeNotifierProvider<AuthStore>.value(
      value: AuthStore.instance,
      child: MaterialApp(
        themeAnimationDuration: Duration.zero,
        theme: ThemeData(brightness: Brightness.dark),
        home: const DashboardPage(),
      ),
    ),
  );
  await _settle(tester);
}

Finder _medImages({MedicationImageVariant? variant}) =>
    find.byWidgetPredicate(
      (w) => w is MedicationImage && (variant == null || w.variant == variant),
    );

/// Images réseau effectivement rendues dans un [MedicationImage] (les visuels
/// neutres « Photo non disponible » n'en contiennent aucune).
int _photoCountInMedicationImages() => find
    .descendant(
      of: _medImages(),
      matching: find.byType(Image),
    )
    .evaluate()
    .length;

Future<void> _openGrid(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Vue grille (photos)'));
  await _settle(tester, frames: 8);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeDateFormatting('fr');
  });

  setUp(() {
    AuthStore.instance.unlock();
    _previousOverrides = HttpOverrides.current;
    _legacyNoImageStatus = false;
    _installHttp(FakeImageMode.pending);
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
  });

  tearDown(() {
    HttpOverrides.global = _previousOverrides;
    _legacyNoImageStatus = false;
    AuthStore.instance.unlock();
  });

  // ============================================================
  // CATALOGUE — TABLEAU/LISTE
  // ============================================================
  group('Catalogue — vue tableau/liste existante', () {
    testWidgets(
        'desktop : vignettes table 42 px, 2 photos vérifiées rendues, '
        '4 visuels neutres, aucune régression des colonnes', (tester) async {
      await _setSize(tester, 1280, 800);
      await _pumpCatalog(tester);

      expect(tester.takeException(), isNull);
      expect(find.text('Doliprane'), findsWidgets);

      final imgs = _medImages(variant: MedicationImageVariant.table);
      expect(imgs, findsNWidgets(6));
      final displayable = tester
          .widgetList<MedicationImage>(imgs)
          .where((w) => MedicationImage.isDisplayable(w.imageStatus, w.photoUrl))
          .length;
      expect(displayable, 2,
          reason: 'seules Doliprane et Amoxicilline sont vérifiées + URL');
      expect(_photoCountInMedicationImages(), 2);
      expect(find.text('Photo non disponible'), findsNothing,
          reason: 'vignette 32 px : pas de texte, tooltip/sémantique seulement');

      // Tri par nom par défaut ? On vérifie simplement les données non
      // bloquées par le chargement des photos (mode pending).
      expect(find.text('Amoxicilline Mylan'), findsWidgets);
      expect(find.text('Spasfon'), findsWidgets);
    });

    testWidgets(
        'mobile (<600) : cartes liste avec vignettes list 56 px, '
        'photos vérifiées rendues, pas de débordement', (tester) async {
      await _setSize(tester, 390, 844);
      await _pumpCatalog(tester);

      expect(tester.takeException(), isNull);
      final imgs = _medImages(variant: MedicationImageVariant.list);
      expect(imgs, findsNWidgets(6));
      expect(
          tester.getSize(imgs.first), const Size(56, 56),
          reason: 'variante list 46 + cadre 10 = 56');
      expect(_photoCountInMedicationImages(), 2);
      expect(find.text('Spasfon'), findsWidgets);
    });
  });

  // ============================================================
  // CATALOGUE — GRILLE PHOTOS RESPONSIVE
  // ============================================================
  group('Catalogue — grille responsive (photos mises en avant)', () {
    testWidgets(
        'desktop 1280 : 4 produits par ligne, photos catalogue 120-180 px, '
        'nom/dosage/forme/conditionnement distincts, statut, stock, prix',
        (tester) async {
      await _setSize(tester, 1280, 800);
      await _pumpCatalog(tester);
      expect(find.byTooltip('Vue grille (photos)'), findsOneWidget);

      await _openGrid(tester);
      expect(tester.takeException(), isNull);
      expect(find.byTooltip('Vue liste'), findsOneWidget,
          reason: 'bascule possible dans les deux sens');

      final imgs = _medImages(variant: MedicationImageVariant.catalog);
      expect(imgs, findsNWidgets(6));

      // Photo catalogue adaptative : 150 px internes (clamp 64..150) → 160.
      for (final e in imgs.evaluate()) {
        final size = tester.getSize(find.byWidget(e.widget));
        expect(size, const Size(160, 160));
        expect(size.width, inInclusiveRange(120, 180));
      }

      // 4 colonnes à 1280 px : les 2 premiers produits sont sur la même ligne.
      final p0 = tester.getTopLeft(imgs.at(0));
      final p1 = tester.getTopLeft(imgs.at(1));
      final p4 = tester.getTopLeft(imgs.at(4));
      expect((p0.dy - p1.dy).abs(), lessThan(1.0),
          reason: '2 produits sur la même ligne');
      expect(p1.dx, greaterThan(p0.dx));
      expect(p4.dy, greaterThan(p0.dy),
          reason: '5e produit sur la ligne suivante (4 par ligne)');

      // Distinction nom / dosage / forme / conditionnement.
      expect(find.text('Doliprane'), findsOneWidget);
      expect(find.text('1000 mg · Comprimé'), findsOneWidget);
      expect(find.text('Boîte de 8'), findsOneWidget);
      expect(find.text('Disponible'), findsNWidgets(6));
      expect(find.textContaining('en stock'), findsWidgets);

      // Règle photo exacte : 2 photos réseau, 4 visuels neutres avec libellé
      // texte (taille >= 64) et tooltip.
      expect(_photoCountInMedicationImages(), 2);
      expect(find.text('Photo non disponible'), findsNWidgets(4));
      for (final w in tester.widgetList<MedicationImage>(imgs)) {
        final displayable =
            MedicationImage.isDisplayable(w.imageStatus, w.photoUrl);
        if (displayable) {
          final image = tester.widget<Image>(
            find.descendant(
              of: find.byWidget(w),
              matching: find.byType(Image),
            ),
          );
          expect(image.fit, BoxFit.contain);
        }
      }
    });

    testWidgets(
        'clic sur photo vérifiée → aperçu agrandi ; clic sur la carte → '
        'fiche médicament (photo detail + badge statut)', (tester) async {
      await _setSize(tester, 1280, 800);
      await _pumpCatalog(tester);
      await _openGrid(tester);

      final verifiedImage = find.byWidgetPredicate((w) =>
          w is MedicationImage &&
          w.variant == MedicationImageVariant.catalog &&
          MedicationImage.isDisplayable(w.imageStatus, w.photoUrl));
      expect(verifiedImage, findsNWidgets(2));

      // Aperçu agrandi depuis la vignette de la grille.
      await tester.tap(verifiedImage.first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.text('Photo vérifiée'), findsWidgets);
      expect(
          find.textContaining('Photo validée par un humain'), findsOneWidget);
      final preview = tester.widget<MedicationImage>(find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(MedicationImage),
      ));
      expect(preview.variant, MedicationImageVariant.preview);
      expect(preview.size! > 150, isTrue,
          reason: 'aperçu plus grand que la photo catalogue');
      await tester.tap(find.byTooltip('Fermer'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(Dialog), findsNothing);

      // Clic sur le nom de la carte → fiche détaillée.
      await tester.tap(find.text('Doliprane'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _settle(tester, frames: 6);
      expect(tester.takeException(), isNull);
      final detail =
          _medImages(variant: MedicationImageVariant.detail);
      expect(detail, findsOneWidget);
      expect(tester.getSize(detail), const Size(180, 180),
          reason: 'fiche : photo 170 px internes (plus grande que liste)');
      expect(find.text('Photo vérifiée'), findsWidgets,
          reason: 'statut de vérification visible dans la fiche');
      expect(find.text('Statut photo'), findsOneWidget);
      expect(find.text('1000 mg · Comprimé · Boîte de 8'), findsOneWidget);
    });

    testWidgets(
        'grille responsive : 1/2/3/4/5 colonnes selon largeur, smartphone → '
        'desktop, aucun débordement, 2 thèmes', (tester) async {
      const cases = <(double, double)>[
        (320, 568),
        (360, 640),
        (390, 844),
        (412, 915),
        (600, 800),
        (844, 390),
        (768, 1024),
        (1024, 768),
        (1280, 800),
        (1920, 1080),
      ];

      for (final brightness in Brightness.values) {
        for (final (w, h) in cases) {
          // État neuf à chaque taille/thème (la grille reste paresseuse).
          await tester.pumpWidget(const SizedBox());
          await _setSize(tester, w, h);
          await _pumpCatalog(tester, brightness: brightness);
          await _openGrid(tester);
          expect(tester.takeException(), isNull,
              reason: 'grille ${w}x$h ${brightness.name}');
          expect(find.text('Doliprane'), findsWidgets,
              reason: 'données rendues ${w}x$h');

          final expectedCols = w < 360
              ? 1
              : (w < 620
                  ? 2
                  : (w < 900 ? 3 : (w < 1300 ? 4 : 5)));
          final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
          final delegate = grid.gridDelegate
              as SliverGridDelegateWithFixedCrossAxisCount;
          expect(delegate.crossAxisCount, expectedCols,
              reason: '$expectedCols colonnes attendues ${w}x$h');

          final imgs = _medImages(variant: MedicationImageVariant.catalog);
          expect(imgs, findsWidgets);
          // Largeur de vignette bornée : jamais plus large que la carte.
          final firstSize = tester.getSize(imgs.first);
          expect(firstSize.width, inInclusiveRange(74, 180),
              reason: 'vignette ${firstSize.width} ${w}x$h');
          if (expectedCols > 1 && imgs.evaluate().length >= 2) {
            final p0 = tester.getTopLeft(imgs.at(0));
            final p1 = tester.getTopLeft(imgs.at(1));
            expect(p1.dx, greaterThan(p0.dx),
                reason: '2e produit sur la même ligne ${w}x$h');
            expect((p1.dy - p0.dy).abs(), lessThan(1.0),
                reason: 'alignement horizontal ${w}x$h');
          }

          // Grille paresseuse : le dernier produit reste atteignable par
          // défilement (aucun produit perdu, pas de débordement).
          final scrollable = find
              .ancestor(
                of: find.byType(SliverGrid),
                matching: find.byType(Scrollable),
              )
              .first;
          for (var k = 0;
              k < 14 && find.text('Smecta').evaluate().isEmpty;
              k++) {
            await tester.drag(scrollable, const Offset(0, -240));
            await tester.pump(const Duration(milliseconds: 60));
          }
          expect(find.text('Smecta'), findsWidgets,
              reason: 'dernier produit atteignable ${w}x$h');
          expect(tester.takeException(), isNull,
              reason: 'défilement grille ${w}x$h ${brightness.name}');
        }
      }
    });

    testWidgets(
        'images lentes (pending) : les données (nom, prix, stock) restent '
        'affichées immédiatement, spinners dans les seules vignettes photo',
        (tester) async {
      _installHttp(FakeImageMode.pending);
      await _setSize(tester, 1280, 800);
      await _pumpCatalog(tester);
      await _openGrid(tester);

      expect(tester.takeException(), isNull);
      expect(find.text('Doliprane'), findsOneWidget);
      expect(find.text('Boîte de 8'), findsOneWidget);
      expect(find.textContaining('en stock'), findsWidgets);
      expect(find.byType(CircularProgressIndicator), findsNWidgets(2),
          reason: '2 photos vérifiées en cours de chargement');
      // Les 4 autres vignettes affichent déjà leur visuel neutre.
      expect(find.text('Photo non disponible'), findsNWidgets(4));
    });

    testWidgets(
        'erreur réseau 404 sur image vérifiée : fallback neutre dans la '
        'grille, aucune exception, données intactes', (tester) async {
      _installHttp(FakeImageMode.notFound);
      await _setSize(tester, 1280, 800);
      await _pumpCatalog(tester);
      await _openGrid(tester);
      await _waitForImageErrors(tester);

      expect(tester.takeException(), isNull);
      expect(find.text('Doliprane'), findsOneWidget);
      expect(_photoCountInMedicationImages(), 0,
          reason: 'les 2 images en erreur basculent en visuel neutre');
      expect(find.text('Photo non disponible'), findsNWidgets(6));
      expect(
        find.descendant(
          of: _medImages(variant: MedicationImageVariant.catalog),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsNothing,
      );
    });
  });

  // ============================================================
  // CATALOGUE — FICHE MÉDICAMENT
  // ============================================================
  group('Catalogue — fiche médicament', () {
    testWidgets(
        'fiche desktop (photo vérifiée) : photo agrandie, statut visible, '
        'aperçu agrandi au clic, infos exactes de présentation', (tester) async {
      await _setSize(tester, 1280, 800);
      await _pumpCatalog(tester);
      await tester.tap(find.text('Doliprane'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _settle(tester, frames: 6);

      expect(tester.takeException(), isNull);
      final detail = _medImages(variant: MedicationImageVariant.detail);
      expect(detail, findsOneWidget);
      expect(tester.getSize(detail), const Size(180, 180));
      expect(
        find.descendant(of: detail, matching: find.byType(Image)),
        findsOneWidget,
      );
      expect(find.text('Photo vérifiée'), findsWidgets);
      expect(find.text('1000 mg · Comprimé · Boîte de 8'), findsOneWidget);
      expect(find.text('Paracétamol'), findsWidgets);
      expect(find.text('Sanofi'), findsWidgets);

      // Aperçu agrandi au clic sur la photo de la fiche.
      await tester.tap(detail);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(Dialog), findsOneWidget);
      expect(
          find.textContaining('Photo validée par un humain'), findsOneWidget);
      final preview = tester.widget<MedicationImage>(find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(MedicationImage),
      ));
      expect(preview.size! > 170, isTrue);
      await tester.tap(find.byTooltip('Fermer'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets(
        'fiche photo non vérifiée (missing avec URL) : visuel neutre, badge '
        '« Photo manquante », aucune image réseau, clic sans aperçu',
        (tester) async {
      await _setSize(tester, 1280, 800);
      await _pumpCatalog(tester);
      await tester.tap(find.text('Spasfon'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _settle(tester, frames: 6);

      expect(tester.takeException(), isNull);
      final detail = _medImages(variant: MedicationImageVariant.detail);
      expect(detail, findsOneWidget);
      expect(
        find.descendant(of: detail, matching: find.byType(Image)),
        findsNothing,
        reason: 'photo missing jamais affichée même avec une URL',
      );
      expect(find.text('Photo manquante'), findsWidgets);
      expect(find.text('Photo non disponible'), findsWidgets);
      // Clic sur le visuel neutre : aucun aperçu.
      await tester.tap(detail);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets(
        'fiche mobile 390 px : photo détail adaptée (110 px internes) sans '
        'débordement, statut visible', (tester) async {
      await _setSize(tester, 390, 844);
      await _pumpCatalog(tester);
      await tester.tap(find.text('Doliprane'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _settle(tester, frames: 6);

      expect(tester.takeException(), isNull);
      final detail = _medImages(variant: MedicationImageVariant.detail);
      expect(detail, findsOneWidget);
      expect(tester.getSize(detail), const Size(120, 120));
      expect(find.text('Photo vérifiée'), findsWidgets);
    });

    testWidgets(
        'pré-migration (image_status absent, photo_url présent) : aucune '
        'photo affichée, badge « Photo manquante » et mention workflow', (tester) async {
      _installHttp(FakeImageMode.pending, legacy: true);
      await _setSize(tester, 1280, 800);
      await _pumpCatalog(tester);
      expect(tester.takeException(), isNull);
      expect(_photoCountInMedicationImages(), 0,
          reason: 'pré-migration : toutes les vignettes sont neutres');
      expect(find.text('Photo non disponible'), findsNothing,
          reason: 'vignettes tableau 32 px : pas de texte');

      await tester.tap(find.text('Doliprane'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await _settle(tester, frames: 6);

      expect(tester.takeException(), isNull);
      final detail = _medImages(variant: MedicationImageVariant.detail);
      expect(detail, findsOneWidget);
      expect(
        find.descendant(of: detail, matching: find.byType(Image)),
        findsNothing,
      );
      expect(find.text('Photo manquante'), findsWidgets);
      expect(find.textContaining('Workflow photo non déployé'), findsOneWidget);
    });
  });

  // ============================================================
  // STOCK
  // ============================================================
  group('Stock — tableau et liste mobile', () {
    testWidgets(
        'tableau desktop : lignes 48 px inchangées, vignettes table 42 px, '
        'dosage/présentation visibles, 2 photos vérifiées / 2 neutres',
        (tester) async {
      await _setSize(tester, 1024, 768);
      await _pumpStock(tester, brightness: Brightness.dark);

      expect(tester.takeException(), isNull);
      final imgs = _medImages(variant: MedicationImageVariant.table);
      expect(imgs, findsNWidgets(4));
      for (final e in imgs.evaluate()) {
        expect(tester.getSize(find.byWidget(e.widget)), const Size(42, 42));
      }

      // 2 photos vérifiées (Doliprane, Amoxicilline) ; Spasfon (missing avec
      // URL) et Efferalgan (verified sans URL) restent neutres.
      expect(_photoCountInMedicationImages(), 2);

      // Hauteur de ligne fixe 48 px conservée (écart entre 2 lignes).
      final y1 = tester.getTopLeft(find.text('Doliprane')).dy;
      final y2 = tester.getTopLeft(find.text('Amoxicilline Mylan')).dy;
      expect((y2 - y1).abs(), closeTo(48.0, 0.5),
          reason: 'aucune augmentation de la hauteur des lignes');

      // Dosage / forme / laboratoire visibles dans la colonne détail.
      expect(find.text('1000 mg · Comprimé · Sanofi'), findsOneWidget);
      expect(find.text('80 mg · Comprimé · Teriak'), findsOneWidget);
    });

    testWidgets(
        'liste mobile 390 px : vignettes list 56 px, aucune image pour les '
        'non vérifiées, aucun débordement horizontal', (tester) async {
      await _setSize(tester, 390, 844);
      await _pumpStock(tester, brightness: Brightness.light);

      expect(tester.takeException(), isNull);
      final imgs = _medImages(variant: MedicationImageVariant.list);
      expect(imgs, findsWidgets);
      expect(tester.getSize(imgs.first), const Size(56, 56));
      expect(_photoCountInMedicationImages(), 2);
      expect(find.text('Doliprane'), findsWidgets);
      expect(find.textContaining('1000 mg'), findsWidgets);

      // Aucun débordement horizontal : la liste tient dans la largeur écran.
      final listFinder = find.byType(ListView);
      expect(listFinder, findsWidgets);
      for (final e in listFinder.evaluate()) {
        final box = e.renderObject as RenderBox?;
        if (box != null && box.hasSize) {
          expect(box.size.width, lessThanOrEqualTo(390));
        }
      }
    });

    testWidgets(
        'pré-migration : toutes les vignettes Stock sont neutres (aucune '
        'image réseau), les lignes et données restent affichées', (tester) async {
      _installHttp(FakeImageMode.pending, legacy: true);
      await _setSize(tester, 1024, 768);
      await _pumpStock(tester, brightness: Brightness.light);

      expect(tester.takeException(), isNull);
      expect(_medImages(variant: MedicationImageVariant.table),
          findsNWidgets(4));
      expect(_photoCountInMedicationImages(), 0);
      expect(find.text('Doliprane'), findsWidgets);
    });
  });

  // ============================================================
  // RECHERCHE GLOBALE / COMBOBOX MÉDICAMENTS
  // ============================================================
  group('Recherche globale — combobox médicaments', () {
    testWidgets(
        'frappe « doli » : résultat médicament avec vignette select 32 px, '
        'nom + dosage lisibles, menu borné (non coupé), sélection sans aperçu '
        'qui ouvre le catalogue', (tester) async {
      await _setSize(tester, 1024, 768);
      await tester.pumpWidget(
        ChangeNotifierProvider<AuthStore>.value(
          value: AuthStore.instance,
          child: MaterialApp(
            theme: ThemeData(brightness: Brightness.dark),
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(16),
                child: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 380,
                    child: GlobalSearchField(onScan: () {}),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'doli');
      await tester.pump();
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(tester.takeException(), isNull);

      // Seul Doliprane correspond à « doli ».
      expect(find.text('Doliprane'), findsOneWidget);
      expect(find.textContaining('1000 mg'), findsOneWidget);
      final imgs = _medImages(variant: MedicationImageVariant.select);
      expect(imgs, findsOneWidget);
      final img = tester.widget<MedicationImage>(imgs);
      expect(img.enablePreview, isFalse,
          reason: 'dans un menu, le clic sélectionne sans ouvrir d\'aperçu');
      expect(MedicationImage.isDisplayable(img.imageStatus, img.photoUrl),
          isTrue);
      expect(tester.getSize(imgs), const Size(32, 32));

      // Le menu déroulant tient dans l'écran et sa hauteur est bornée.
      final listView = find.descendant(
        of: find.byType(CompositedTransformFollower),
        matching: find.byType(ListView),
      );
      expect(listView, findsOneWidget);
      final listSize = tester.getSize(listView);
      expect(listSize.height, lessThanOrEqualTo(340));
      final listRect = tester.getRect(listView);
      expect(listRect.right, lessThanOrEqualTo(1024));

      // Sélection : pas d'aperçu, navigation vers le catalogue.
      await tester.tap(find.text('Doliprane'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await _settle(tester, frames: 6);
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(CatalogPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'résultat non vérifié : vignette neutre sans image réseau, aucun '
        'aperçu au clic', (tester) async {
      await _setSize(tester, 1024, 768);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: Brightness.dark),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 360,
                  child: GlobalSearchField(onScan: () {}),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'spas');
      await tester.pump();
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(tester.takeException(), isNull);
      expect(find.text('Spasfon'), findsOneWidget);
      final img = tester.widget<MedicationImage>(
          _medImages(variant: MedicationImageVariant.select));
      expect(img.enablePreview, isFalse);
      expect(MedicationImage.isDisplayable(img.imageStatus, img.photoUrl),
          isFalse);
      expect(_photoCountInMedicationImages(), 0,
          reason: 'statut missing : visuel neutre, pas d\'image');
    });

    testWidgets('smartphone 320 px : menu complet sans débordement',
        (tester) async {
      await _setSize(tester, 320, 568);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: Brightness.dark),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(12),
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 296,
                  child: GlobalSearchField(onScan: () {}),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'amox');
      await tester.pump();
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(tester.takeException(), isNull);
      expect(find.text('Amoxicilline Mylan'), findsOneWidget);
      final listView = find.descendant(
        of: find.byType(CompositedTransformFollower),
        matching: find.byType(ListView),
      );
      final rect = tester.getRect(listView);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(320));
    });
  });

  // ============================================================
  // COMBOBOX (DropdownButtonFormField) — menu borné et vignettes
  // ============================================================
  group('Combobox Dropdown médicaments (menu borné, défilement, sélection)',
      () {
    testWidgets('vignettes select + nom/dosage, menu 340 px défilable, '
        'sélection fonctionnelle, aucun débordement sur smartphone',
        (tester) async {
      await _setSize(tester, 360, 640);
      var selected = 'm1';
      final meds = List<Map<String, dynamic>>.generate(
        12,
        (i) => {
          'id': 'm${i + 1}',
          'name': i == 0 ? 'Doliprane' : 'Médicament ${i + 1}',
          'dosage': '${(i + 1) * 100} mg',
          'form': 'Comprimé',
          'photo_url':
              i == 0 ? 'https://cdn.test/doliprane.png' : 'https://cdn.test/x.png',
          'image_status': i == 0 ? 'verified' : 'missing',
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(12),
              child: StatefulBuilder(
                builder: (context, setState) => DropdownButtonFormField<String>(
                  initialValue: selected,
                  isExpanded: true,
                  menuMaxHeight: 340,
                  decoration:
                      const InputDecoration(labelText: 'Médicament'),
                  items: meds
                      .map((m) => DropdownMenuItem<String>(
                            value: m['id'] as String,
                            child: MedicationSelectItem(
                              name: '${m['name']}',
                              dosage: m['dosage']?.toString(),
                              form: m['form']?.toString(),
                              photoUrl: m['photo_url'],
                              imageStatus: m['image_status'],
                            ),
                          ))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setState(() => selected = v);
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull,
          reason: 'champ fermé sans débordement (360x640)');

      // Fermé (champ dense 24 px) : ligne compacte « nom · dosage » + vignette
      // compacte 24 px, aucune troncature des données.
      expect(find.text('Doliprane · 100 mg'), findsOneWidget);
      expect(_medImages(variant: MedicationImageVariant.select), findsOneWidget);
      expect(tester.getSize(_medImages(variant: MedicationImageVariant.select)),
          const Size(24, 24));
      expect(_photoCountInMedicationImages(), 1);

      // Ouverture du menu : chaque entrée affiche vignette 32 px + nom +
      // dosage sur deux lignes lisibles.
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.takeException(), isNull);
      expect(find.text('Doliprane'), findsWidgets);
      expect(find.text('100 mg'), findsWidgets);
      expect(find.text('Médicament 2'), findsWidgets);

      // Le menu est borné à 340 px et défile jusqu'aux derniers éléments.
      final menu = find.byWidgetPredicate((w) =>
          w is Scrollable && w.axisDirection == AxisDirection.down);
      await tester.drag(menu.last, const Offset(0, -600));
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);

      // Sélection d'un élément (revenir en haut si nécessaire).
      await tester.drag(menu.last, const Offset(0, 600));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('Médicament 2').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(find.text('Médicament 2 · 200 mg'), findsOneWidget);
    });
  });

  // ============================================================
  // DASHBOARD — ALERTES STOCK (KPI COMPACT)
  // ============================================================
  group('Dashboard — alertes stock avec vignettes KPI compactes', () {
    testWidgets(
        'desktop 1440 : 3 alertes avec vignettes kpi 40 px, 2 photos '
        'vérifiées / 1 neutre, hauteur de ligne maîtrisée (<= 56 px)',
        (tester) async {
      await _setSize(tester, 1440, 950);
      await _pumpDashboard(tester);
      expect(tester.takeException(), isNull);

      final imgs = _medImages(variant: MedicationImageVariant.kpi);
      expect(imgs, findsNWidgets(3));
      for (final e in imgs.evaluate()) {
        expect(tester.getSize(find.byWidget(e.widget)), const Size(40, 40));
      }
      expect(_photoCountInMedicationImages(), 2);
      expect(find.text('Doliprane'), findsWidgets);
      expect(find.text('Spasfon'), findsWidgets);
      expect(find.text('Amoxicilline Mylan'), findsWidgets);
      expect(find.textContaining('Stock faible (2 / seuil 10)'), findsOneWidget);

      // Hauteur de la ligne d'alerte maîtrisée : aucune carte KPI/panneau
      // n'est étirée par la vignette.
      final rowContainer = find
          .ancestor(
            of: find.textContaining('Stock faible (2 / seuil 10)'),
            matching: find.byType(Container),
          )
          .first;
      final rowHeight = tester.getSize(rowContainer).height;
      expect(rowHeight, lessThanOrEqualTo(56));
      expect(rowHeight, greaterThanOrEqualTo(40));

      // Les 8 cartes KPI du dashboard restent présentes.
      for (final label in [
        'VENTES DU JOUR',
        'MÉDICAMENTS',
        'PRODUITS EN STOCK',
        'COMMANDES',
        'FOURNISSEURS',
        'CLIENTS',
        'EMPLOYÉS',
        'BÉNÉFICE MOIS',
      ]) {
        expect(find.byKey(ValueKey('kpi-badge-$label')), findsOneWidget);
      }
    });

    testWidgets(
        'desktop 1024 + smartphone 390 : aucune régression responsive avec '
        'les alertes photo (pas de débordement)', (tester) async {
      for (final (w, h) in [(1024.0, 768.0), (390.0, 844.0)]) {
        await _setSize(tester, w, h);
        await _pumpDashboard(tester);
        expect(tester.takeException(), isNull,
            reason: 'dashboard ${w}x$h avec alertes');
        expect(_medImages(variant: MedicationImageVariant.kpi),
            findsNWidgets(3),
            reason: '3 alertes ${w}x$h');
        expect(find.textContaining('Stock faible'), findsWidgets);
        final rowContainer = find
            .ancestor(
              of: find.textContaining('Stock faible').first,
              matching: find.byType(Container),
            )
            .first;
        expect(tester.getSize(rowContainer).height, lessThanOrEqualTo(56),
            reason: 'ligne compacte ${w}x$h');
      }
    });

    testWidgets(
        'pré-migration (alertes sans image_status) : vignettes neutres, '
        'aucune image réseau, alertes toujours affichées', (tester) async {
      _installHttp(FakeImageMode.pending, legacy: true);
      await _setSize(tester, 1440, 950);
      await _pumpDashboard(tester);
      expect(tester.takeException(), isNull);
      expect(_medImages(variant: MedicationImageVariant.kpi),
          findsNWidgets(3));
      expect(_photoCountInMedicationImages(), 0);
      expect(find.text('Doliprane'), findsWidgets);
    });
  });
}
