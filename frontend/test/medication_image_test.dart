import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pharma_maroc_gold/core/widgets/medication_image.dart';
import 'package:pharma_maroc_gold/core/widgets/product_art.dart';
import 'package:pharma_maroc_gold/core/widgets/product_image_status.dart';

import 'support/fake_http.dart';

/// Mission « affichage adaptatif des photos de médicaments » (hors POS).
/// Tests du composant unique [MedicationImage] :
///  - règle absolue : photo affichée UNIQUEMENT si `verified` + URL ;
///  - variantes/tailles (kpi/table/select/list/catalog/detail/preview) ;
///  - BoxFit.contain, jamais déformée (emballages horizontaux/verticaux) ;
///  - chargement progressif non bloquant, erreur réseau → visuel neutre ;
///  - aperçu agrandi au clic uniquement si photo exacte réelle ;
///  - thèmes clair/sombre ; badge de statut de vérification.

HttpOverrides? _previousOverrides;

void _useHttp(
  FakeImageMode mode, {
  int w = 1,
  int h = 1,
}) {
  HttpOverrides.global = FakeApiHttpOverrides(
    apiResponse: (url) => ('{"data":[]}', 200),
    imageMode: mode,
    imageBytes: h > w ? kVerticalPng : kHorizontalPng,
  );
}

Widget _host(
  Widget child, {
  Brightness brightness = Brightness.light,
  double hostWidth = 420,
}) {
  return MaterialApp(
    themeAnimationDuration: Duration.zero,
    theme: ThemeData(brightness: brightness),
    home: Scaffold(
      body: Center(
        child: SizedBox(width: hostWidth, child: Center(child: child)),
      ),
    ),
  );
}

Future<void> _pump(WidgetTester tester, Widget child,
    {Brightness brightness = Brightness.light, double hostWidth = 420}) async {
  await tester.pumpWidget(
      _host(child, brightness: brightness, hostWidth: hostWidth));
  await tester.pump();
}

/// Laisse le temps réel au moteur de décodage d'image de répondre.
Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int tries = 60,
}) async {
  for (var i = 0; i < tries; i++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (condition()) return;
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
}

bool _hasDecodedRawImage(WidgetTester tester) {
  for (final e in find.byType(RawImage).evaluate()) {
    if ((e.widget as RawImage).image != null) return true;
  }
  return false;
}

bool _hasUnavailableTooltip() => find
    .byWidgetPredicate((w) =>
        w is Tooltip && (w.message ?? '').contains('Photo non disponible'))
    .evaluate()
    .isNotEmpty;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    _previousOverrides = HttpOverrides.current;
    _useHttp(FakeImageMode.pending);
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
  });

  tearDown(() {
    HttpOverrides.global = _previousOverrides;
  });

  // ============================================================
  // 1. Normalisation sûre des valeurs d'API
  // ============================================================
  group('Normalisation statut/URL (valeurs d\'API dynamiques)', () {
    test('statut : valeurs connues conservées, tout le reste → missing', () {
      for (final st in ProductImageStatus.all) {
        expect(MedicationImage.normalizeStatus(st), st);
      }
      expect(MedicationImage.normalizeStatus(null), 'missing');
      expect(MedicationImage.normalizeStatus(''), 'missing');
      expect(MedicationImage.normalizeStatus('verified '), 'missing');
      expect(MedicationImage.normalizeStatus('VERIFIED'), 'missing');
      expect(MedicationImage.normalizeStatus('inconnu'), 'missing');
      expect(MedicationImage.normalizeStatus(1), 'missing');
      expect(MedicationImage.normalizeStatus(true), 'missing');
      expect(MedicationImage.normalizeStatus(<String, dynamic>{}), 'missing');
      expect(MedicationImage.normalizeStatus(['verified']), 'missing');
    });

    test('URL : nettoyée, seules les chaînes non vides sont retenues', () {
      expect(MedicationImage.cleanUrl(null), isNull);
      expect(MedicationImage.cleanUrl(42), isNull);
      expect(MedicationImage.cleanUrl(true), isNull);
      expect(MedicationImage.cleanUrl({'url': 'x'}), isNull);
      expect(MedicationImage.cleanUrl(''), isNull);
      expect(MedicationImage.cleanUrl('   '), isNull);
      expect(MedicationImage.cleanUrl('  https://cdn.test/a.png '),
          'https://cdn.test/a.png');
    });

    test('isDisplayable : verified + URL uniquement', () {
      expect(
          MedicationImage.isDisplayable(
              'verified', 'https://cdn.test/a.png'),
          isTrue);
      expect(MedicationImage.isDisplayable('verified', null), isFalse);
      expect(MedicationImage.isDisplayable('verified', ''), isFalse);
      expect(MedicationImage.isDisplayable('verified', '   '), isFalse);
      for (final st in [
        'missing',
        'discovered',
        'ambiguous',
        'rejected',
        'needs_review',
        'unknown',
        null,
        1,
      ]) {
        expect(
            MedicationImage.isDisplayable(st, 'https://cdn.test/a.png'),
            isFalse,
            reason: 'statut $st ne doit jamais afficher de photo');
      }
    });
  });

  // ============================================================
  // 2. Variantes et encombrements
  // ============================================================
  group('Variantes, tailles et compatibilité ProductThumb', () {
    testWidgets('tailles par défaut : kpi 40, table 42, select 32, list 56, '
        'catalog 120, detail 200, preview 310', (tester) async {
      const expected = <MedicationImageVariant, double>{
        MedicationImageVariant.kpi: 40,
        MedicationImageVariant.table: 42,
        MedicationImageVariant.select: 32,
        MedicationImageVariant.list: 56,
        MedicationImageVariant.catalog: 120,
        MedicationImageVariant.detail: 200,
        MedicationImageVariant.preview: 310,
      };
      for (final entry in expected.entries) {
        await _pump(
          tester,
          MedicationImage(
            variant: entry.key,
            photoUrl: null,
            imageStatus: 'missing',
            semanticLabel: 'Test',
          ),
        );
        expect(tester.takeException(), isNull, reason: '${entry.key}');
        expect(
          tester.getSize(find.byType(MedicationImage)),
          Size(entry.value, entry.value),
          reason: 'encombrement ${entry.key}',
        );
        expect(entry.key.defaultSize + 10, entry.value);
      }
    });

    testWidgets('taille personnalisée responsive (size) respectée',
        (tester) async {
      await _pump(
        tester,
        const MedicationImage(
          variant: MedicationImageVariant.catalog,
          size: 150,
          photoUrl: null,
          imageStatus: 'missing',
        ),
      );
      expect(tester.getSize(find.byType(MedicationImage)), const Size(160, 160));
    });

    testWidgets(
        'variante table = ProductThumb size 32 (compatibilité tableau Stock)',
        (tester) async {
      await _pump(
        tester,
        const MedicationImage(
          variant: MedicationImageVariant.table,
          photoUrl: null,
          imageStatus: 'missing',
        ),
      );
      final thumb =
          tester.widget<ProductThumb>(find.byType(ProductThumb));
      expect(thumb.size, 32);
      expect(thumb.status, 'missing');
      expect(thumb.filterQuality, FilterQuality.low);
    });

    testWidgets('qualité de filtrage : moyenne pour fiche/catalogue/aperçu',
        (tester) async {
      for (final v in [
        MedicationImageVariant.kpi,
        MedicationImageVariant.table,
        MedicationImageVariant.select,
        MedicationImageVariant.list,
      ]) {
        await _pump(tester,
            MedicationImage(variant: v, photoUrl: null, imageStatus: 'missing'));
        expect(tester.widget<ProductThumb>(find.byType(ProductThumb)).filterQuality,
            FilterQuality.low);
      }
      for (final v in [
        MedicationImageVariant.catalog,
        MedicationImageVariant.detail,
        MedicationImageVariant.preview,
      ]) {
        await _pump(tester,
            MedicationImage(variant: v, photoUrl: null, imageStatus: 'missing'));
        expect(tester.widget<ProductThumb>(find.byType(ProductThumb)).filterQuality,
            FilterQuality.medium);
      }
    });
  });

  // ============================================================
  // 3. Règle photo exacte (statut + URL)
  // ============================================================
  group('Règle absolue : seule une photo vérifiée + URL est affichée', () {
    testWidgets(
        'statuts non vérifiés avec URL : visuel neutre, aucune image réseau',
        (tester) async {
      for (final st in [
        'missing',
        'discovered',
        'ambiguous',
        'rejected',
        'needs_review',
        'unknown_status',
        null,
        1,
        true,
        ['verified'],
      ]) {
        await _pump(
          tester,
          MedicationImage(
            variant: MedicationImageVariant.catalog,
            photoUrl: 'https://cdn.test/photo.png',
            imageStatus: st,
            semanticLabel: 'Doliprane',
          ),
        );
        expect(tester.takeException(), isNull, reason: 'statut $st');
        expect(find.byType(Image), findsNothing,
            reason: 'aucune photo affichée pour $st');
        expect(_hasUnavailableTooltip(), isTrue, reason: 'fallback $st');
        // Grande taille (>= 64) : libellé texte visible.
        expect(find.text('Photo non disponible'), findsOneWidget,
            reason: 'libellé neutre $st');
      }
    });

    testWidgets('verified sans URL / URL vide / URL non textuelle → neutre',
        (tester) async {
      for (final url in [null, '', '   ', 42, true, {'u': 'x'}]) {
        await _pump(
          tester,
          MedicationImage(
            variant: MedicationImageVariant.catalog,
            photoUrl: url,
            imageStatus: 'verified',
            semanticLabel: 'Doliprane',
          ),
        );
        expect(find.byType(Image), findsNothing, reason: 'url $url');
        expect(find.text('Photo non disponible'), findsOneWidget);
      }
    });

    testWidgets('petites vignettes : neutre sans texte, tooltip/sémantique '
        'toujours présents', (tester) async {
      for (final v in [
        MedicationImageVariant.kpi,
        MedicationImageVariant.table,
        MedicationImageVariant.select,
        MedicationImageVariant.list,
      ]) {
        await _pump(
          tester,
          MedicationImage(
            variant: v,
            photoUrl: 'https://cdn.test/photo.png',
            imageStatus: 'needs_review',
          ),
        );
        expect(find.text('Photo non disponible'), findsNothing,
            reason: 'vignette compacte $v');
        expect(_hasUnavailableTooltip(), isTrue, reason: 'tooltip $v');
        expect(find.byType(Image), findsNothing);
      }
    });

    testWidgets('verified + URL : image réseau en cours de chargement '
        '(spinner progressif, pas de blocage)', (tester) async {
      _useHttp(FakeImageMode.pending);
      await _pump(
        tester,
        const MedicationImage(
          variant: MedicationImageVariant.table,
          photoUrl: 'https://cdn.test/photo.png',
          imageStatus: 'verified',
          semanticLabel: 'Doliprane',
        ),
      );
      await tester.pump(const Duration(milliseconds: 20));

      expect(tester.takeException(), isNull);
      expect(find.byType(Image), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      // Jamais de libellé « non disponible » pendant le chargement.
      expect(_hasUnavailableTooltip(), isFalse);
      // Le conteneur garde sa taille : les données autour ne bougent pas.
      expect(tester.getSize(find.byType(MedicationImage)), const Size(42, 42));
    });

    testWidgets('image vérifiée : BoxFit.contain, dimensions carrées, '
        'cacheWidth renseigné (miniature décodée à la taille utile)',
        (tester) async {
      _useHttp(FakeImageMode.pending);
      await _pump(
        tester,
        const MedicationImage(
          variant: MedicationImageVariant.kpi,
          photoUrl: 'https://cdn.test/photo.png',
          imageStatus: 'verified',
          semanticLabel: 'Doliprane',
        ),
      );
      await tester.pump(const Duration(milliseconds: 20));
      final image = tester.widget<Image>(find.byType(Image));
      expect(image.fit, BoxFit.contain);
      expect(image.width, 30);
      expect(image.height, 30);
      expect(image.gaplessPlayback, isTrue);
      final provider = image.image;
      expect(provider, isA<ResizeImage>());
      expect((provider as ResizeImage).width, greaterThan(0));
      // Le widget occupe exactement la vignette : aucune déformation.
      expect(tester.getSize(find.byType(Image)), const Size(30, 30));
    });

    testWidgets(
        'emballage HORIZONTAL (4x1) : décodé et rendu contenu sans déformation',
        (tester) async {
      _useHttp(FakeImageMode.ok);
      await _pump(
        tester,
        const MedicationImage(
          variant: MedicationImageVariant.catalog,
          photoUrl: 'https://cdn.test/horizontal.png',
          imageStatus: 'verified',
          semanticLabel: 'Boîte horizontale',
        ),
      );
      await _pumpUntil(tester, () => _hasDecodedRawImage(tester));
      expect(tester.takeException(), isNull);
      final raw = tester.widget<RawImage>(find.byType(RawImage));
      expect(raw.image, isNotNull, reason: 'PNG horizontal décodé');
      expect(raw.image!.width, 4);
      expect(raw.image!.height, 1);
      final image = tester.widget<Image>(find.byType(Image));
      expect(image.fit, BoxFit.contain);
      // Le RenderImage a la boîte carrée de la variante : BoxFit.contain
      // conserve le ratio 4:1 à l'intérieur (aucun étirement).
      expect(tester.getSize(find.byType(Image)), const Size(110, 110));
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets(
        'emballage VERTICAL (1x4) : décodé et rendu contenu sans déformation',
        (tester) async {
      _useHttp(FakeImageMode.ok, w: 1, h: 4);
      await _pump(
        tester,
        const MedicationImage(
          variant: MedicationImageVariant.detail,
          photoUrl: 'https://cdn.test/vertical.png',
          imageStatus: 'verified',
          semanticLabel: 'Boîte verticale',
        ),
      );
      await _pumpUntil(tester, () => _hasDecodedRawImage(tester));
      expect(tester.takeException(), isNull);
      final raw = tester.widget<RawImage>(find.byType(RawImage));
      expect(raw.image, isNotNull, reason: 'PNG vertical décodé');
      expect(raw.image!.width, 1);
      expect(raw.image!.height, 4);
      final image = tester.widget<Image>(find.byType(Image));
      expect(image.fit, BoxFit.contain);
      expect(tester.getSize(find.byType(Image)), const Size(190, 190));
    });

    testWidgets('erreur réseau 404 → visuel neutre « Photo non disponible », '
        'aucune exception, spinner disparu', (tester) async {
      _useHttp(FakeImageMode.notFound);
      await _pump(
        tester,
        const MedicationImage(
          variant: MedicationImageVariant.catalog,
          photoUrl: 'https://cdn.test/absent.png',
          imageStatus: 'verified',
          semanticLabel: 'Doliprane',
        ),
      );
      await _pumpUntil(tester, _hasUnavailableTooltip);
      expect(tester.takeException(), isNull);
      expect(_hasUnavailableTooltip(), isTrue);
      expect(find.text('Photo non disponible'), findsOneWidget);
      // Le widget Image reste monté mais n'affiche plus aucune image décodée :
      // seul le visuel neutre de replacement est rendu.
      expect(find.byType(RawImage), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      // Taille inchangée après bascule en fallback.
      expect(tester.getSize(find.byType(MedicationImage)), const Size(120, 120));
    });

    testWidgets('données d\'image corrompues → même fallback neutre',
        (tester) async {
      _useHttp(FakeImageMode.garbage);
      await _pump(
        tester,
        const MedicationImage(
          variant: MedicationImageVariant.list,
          photoUrl: 'https://cdn.test/corrompu.png',
          imageStatus: 'verified',
          semanticLabel: 'Doliprane',
        ),
      );
      await _pumpUntil(tester, _hasUnavailableTooltip);
      expect(tester.takeException(), isNull);
      expect(_hasUnavailableTooltip(), isTrue);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });
  });

  // ============================================================
  // 4. Aperçu agrandi au clic (photo réelle vérifiée uniquement)
  // ============================================================
  group('Aperçu agrandi au clic', () {
    testWidgets(
        'photo vérifiée réelle : clic → dialogue agrandi (nom, dosage, '
        'statut, description), fermeture par bouton', (tester) async {
      _useHttp(FakeImageMode.pending);
      await _pump(
        tester,
        const MedicationImage(
          variant: MedicationImageVariant.catalog,
          photoUrl: 'https://cdn.test/photo.png',
          imageStatus: 'verified',
          semanticLabel: 'Doliprane',
          name: 'Doliprane',
          dosage: '1000 mg',
          form: 'Comprimé',
          presentation: 'Boîte de 8',
        ),
      );
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.byType(Dialog), findsNothing);

      await tester.tap(find.byType(MedicationImage));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(Dialog), findsOneWidget);
      expect(find.text('Doliprane'), findsOneWidget);
      expect(find.text('1000 mg · Comprimé · Boîte de 8'), findsOneWidget);
      expect(find.text('Photo vérifiée'), findsOneWidget);
      expect(find.text(ProductImageStatus.description('verified')),
          findsOneWidget);
      // La photo de l'aperçu est plus grande que la vignette d'origine.
      final preview = tester.widget<MedicationImage>(find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(MedicationImage),
      ));
      expect(preview.variant, MedicationImageVariant.preview);
      expect(preview.size! > 110, isTrue);
      expect(preview.enablePreview, isFalse);

      await tester.tap(find.byTooltip('Fermer'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets('photo non vérifiée / absente : le clic n\'ouvre aucun aperçu',
        (tester) async {
      for (final st in ['missing', 'needs_review', 'rejected']) {
        await _pump(
          tester,
          MedicationImage(
            variant: MedicationImageVariant.list,
            photoUrl: 'https://cdn.test/photo.png',
            imageStatus: st,
            name: 'Doliprane',
          ),
        );
        await tester.tap(find.byType(MedicationImage));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(Dialog), findsNothing, reason: 'statut $st');
      }
    });

    testWidgets('enablePreview: false (combobox) : aucun aperçu au clic',
        (tester) async {
      await _pump(
        tester,
        const MedicationImage(
          variant: MedicationImageVariant.select,
          photoUrl: 'https://cdn.test/photo.png',
          imageStatus: 'verified',
          enablePreview: false,
          name: 'Doliprane',
        ),
      );
      await tester.tap(find.byType(MedicationImage));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(Dialog), findsNothing);
    });

    testWidgets('aperçu sur smartphone 320 px : adaptatif, aucun débordement',
        (tester) async {
      addTearDown(tester.view.reset);
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      await _pump(
        tester,
        const MedicationImage(
          variant: MedicationImageVariant.list,
          photoUrl: 'https://cdn.test/photo.png',
          imageStatus: 'verified',
          name: 'Amoxicilline Mylan',
          dosage: '500 mg',
          form: 'Gélule',
          presentation: 'Boîte de 12',
        ),
        hostWidth: 300,
      );
      await tester.tap(find.byType(MedicationImage));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
      expect(find.byType(Dialog), findsOneWidget);
      final preview = tester.widget<MedicationImage>(find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(MedicationImage),
      ));
      expect(preview.size, lessThanOrEqualTo(320));
    });
  });

  // ============================================================
  // 5. Badge de statut de vérification
  // ============================================================
  group('MedicationImageStatusChip', () {
    testWidgets('libellés exacts pour tous les statuts + valeur inconnue',
        (tester) async {
      const cases = <Object?, String>{
        'verified': 'Photo vérifiée',
        'missing': 'Photo manquante',
        'discovered': 'Photo trouvée (à vérifier)',
        'ambiguous': 'Photo ambiguë',
        'rejected': 'Photo rejetée',
        'needs_review': 'Photo à vérifier',
        'valeur_inconnue': 'Photo manquante',
      };
      for (final c in cases.entries) {
        await _pump(tester, MedicationImageStatusChip(imageStatus: c.key));
        expect(tester.takeException(), isNull, reason: '${c.key}');
        expect(find.text(c.value), findsOneWidget, reason: '${c.key}');
      }
    });

    testWidgets('lisible dans les thèmes clair et sombre, sans débordement '
        'en largeur étroite', (tester) async {
      for (final b in Brightness.values) {
        for (final st in ProductImageStatus.all) {
          await _pump(
            tester,
            MedicationImageStatusChip(imageStatus: st),
            brightness: b,
            hostWidth: 120,
          );
          expect(tester.takeException(), isNull, reason: '$st $b');
          expect(find.text(ProductImageStatus.label(st)), findsOneWidget);
        }
      }
    });
  });

  // ============================================================
  // 6. Élément combobox / menu déroulant
  // ============================================================
  group('MedicationSelectItem (combobox médicaments)', () {
    testWidgets('miniature select 32 px + nom + dosage lisibles',
        (tester) async {
      await _pump(
        tester,
        const SizedBox(
          width: 220,
          child: MedicationSelectItem(
            name: 'Doliprane',
            dosage: '1000 mg',
            form: 'Comprimé',
            photoUrl: 'https://cdn.test/photo.png',
            imageStatus: 'missing',
          ),
        ),
      );
      expect(find.text('Doliprane'), findsOneWidget);
      expect(find.text('1000 mg'), findsOneWidget);
      final img = tester.widget<MedicationImage>(find.byType(MedicationImage));
      expect(img.variant, MedicationImageVariant.select);
      expect(img.enablePreview, isFalse);
      expect(tester.getSize(find.byType(MedicationImage)), const Size(32, 32));
      // Photo non vérifiée : pas d'image réseau.
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('repli sur la forme si dosage absent, nom tronqué proprement',
        (tester) async {
      await _pump(
        tester,
        const SizedBox(
          width: 160,
          child: MedicationSelectItem(
            name: 'Paracétamol Générique Très Long Nom',
            form: 'Sirop',
            photoUrl: null,
            imageStatus: 'verified',
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Sirop'), findsOneWidget);
      expect(find.text('Paracétamol Générique Très Long Nom'), findsOneWidget);
    });
  });

  // ============================================================
  // 7. Thèmes clair / sombre
  // ============================================================
  group('Thèmes clair et sombre', () {
    testWidgets('toutes les variantes + statuts rendent sans exception '
        'dans les deux thèmes', (tester) async {
      for (final b in Brightness.values) {
        for (final v in MedicationImageVariant.values) {
          for (final st in ['verified', 'missing', 'needs_review']) {
            await _pump(
              tester,
              MedicationImage(
                variant: v,
                photoUrl: st == 'verified' ? 'https://cdn.test/photo.png' : null,
                imageStatus: st,
                semanticLabel: 'Doliprane',
                enablePreview: false,
              ),
              brightness: b,
            );
            expect(tester.takeException(), isNull,
                reason: '${v.name} $st ${b.name}');
          }
        }
      }
    });

    testWidgets('contraste neutre : couleur du badge distincte en clair et '
        'en sombre', (tester) async {
      final colors = <Brightness, Color?>{};
      for (final b in Brightness.values) {
        await _pump(
          tester,
          const MedicationImageStatusChip(imageStatus: 'missing'),
          brightness: b,
        );
        final icon = tester.widget<Icon>(find.descendant(
          of: find.byType(MedicationImageStatusChip),
          matching: find.byType(Icon),
        ));
        colors[b] = icon.color;
      }
      expect(colors[Brightness.light], isNotNull);
      expect(colors[Brightness.dark], isNotNull);
      expect(colors[Brightness.light], isNot(colors[Brightness.dark]));
    });
  });
}
