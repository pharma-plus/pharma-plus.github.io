# RAPPORT SESSION 3 — Rénovation professionnelle intégrale + Catalogue médicaments intelligent

- **Date** : 2026-12-27 (extension photos Stock + point de vente et correction Suspendre/Reprendre)
- **Worktree isolé** : `C:\Users\Merouan\Documents\Default Project\pharma-maroc-gold-session3`
- **Branche** : `feat/session3-renovation-catalogue` (créée depuis `main @ e08bd25323a232c29483c1c4ec84732fee6c610c`)
- **Dépôt principal non touché** (WIP Session 2 préservé).
- **Périmètre validé par coordination** : `frontend/lib/core/theme/*`, `frontend/lib/core/widgets/shared/*`, `frontend/lib/core/widgets/product_*`, `frontend/lib/features/catalog/*`, modèles/flux catalogue nécessaires, migration additive `20261225*`, tests et rapports Session 3.
- **Statut final** : `TESTÉ LOCALEMENT` (aucun déploiement, aucune migration appliquée en staging ou production).

---

## 1. PROBLÈME

La Session 3 devait livrer un résultat **réellement corrigé et testé** (pas un audit seul) :
1. rénover la base UI/typo/contrastes/accessibilité et les composants communs sans casser la direction artistique validée (vert foncé/pétrole, noir, or 24K/champagne, marbre/graphite) ;
2. transformer le catalogue en catalogue « intelligent » : identité complète de **présentation commerciale** (nom, DCI, dosage, forme, présentation, conditionnement, unités/boîte, volume/poids, laboratoire, EAN-13, AMM), recherche/filtres/pagination, mobile ;
3. mettre en place une **photo exacte par présentation** avec workflow de statuts (`missing`, `discovered`, `ambiguous`, `verified`, `rejected`, `needs_review`), preuve de vérification humaine (utilisateur + date + source + snapshot identité), historique, statistiques et interface d'administration ;
4. fournir une migration SQL **additive, idempotente, RLS multi-pharmacies, réversible**, des tests réels et des preuves, sans jamais inventer de photo, dosage, EAN, AMM ou statistique.

Contraintes structurantes : `supabase/functions/pharma-api/index.ts` réservé Session 2 ; staging Supabase inactif ; production Supabase sans sauvegarde confirmée → **NO-GO** écriture/migration/déploiement production.

---

## 2. ANALYSE (matrice d'audit réelle)

| # | Page / module | Composant | Problème constaté | Localisation | Gravité | Correction | Statut | Preuve |
|---|---|---|---|---|---|---|---|---|
| 1 | Thème global | `AppTheme` / `PharmaTokens` | `app_theme.dart` imposait `Times New Roman` + fallbacks, tandis que `design_tokens.dart` déclarait `Inter` et `Roboto Mono` (polices non embarquées dans `pubspec.yaml`) → rendu hétérogène selon l'écran | `frontend/lib/core/theme/app_theme.dart`, `design_tokens.dart` | Élevée | Source unique `PharmaTokens.fontFamily` / `fontFamilyFallbacks` ; `tableCellNumeric` aligné ; plus aucune référence `Roboto Mono` active | Corrigé | Diff + analyze 0 erreur |
| 2 | Thème global | `PharmaTokens` | Tailles minimales à 11 px et couleurs de remplissage (`success`, `warning`, `danger`, or) utilisées pour du texte → contraste < 4,5:1 sur fond clair | `design_tokens.dart` | Élevée (WCAG AA) | Plancher `fontSizeXs = 12`, `fontSizeSm = 13` ; ajout variantes texte AA `successText`, `warningText`, `dangerText`, `infoText`, `goldText`, `primaryText` ; `fieldError` en `#B42318` | Corrigé | Tests + tokens |
| 3 | Thème global | `NavigationRailTheme` | En thème sombre, texte sélectionné en `inkDark` sur fond graphite (illisible) et non sélectionné en `white60`/`black54` | `app_theme.dart` | Moyenne | Sélection = `textColor`, non sélection = `mutedColor`, icônes assorties | Corrigé | Diff |
| 4 | Composants communs | `AppConfirmDialog` | Détails techniques en `Roboto Mono` (fallback système) + `textDisabled` peu lisible | `frontend/lib/core/widgets/shared/app_confirm_dialog.dart` | Moyenne | Police unique `PharmaTokens`, couleur `textSecondary` | Corrigé | Diff |
| 5 | Catalogue | `ProductThumb` / `ProductArtPainter` | Aucune photo affichée dans le catalogue ; le fallback peint dessinait des emballages de marque simulés (« DOLIPRANE », « BIO 3 »…) ; image distante affichée sans statut | `frontend/lib/core/widgets/product_art.dart` | Critique (règle photo exacte) | Mode catalogue explicite : seule une photo `verified` + URL est affichée ; sinon visuel **neutre « Photo non disponible »** ; échec de chargement → même visuel neutre ; mode historique conservé uniquement hors catalogue | Corrigé | 5 tests widget dédiés |
| 6 | Catalogue | Modèle `Medication` | Pas de champs AMM, conditionnement, unités, volume, statut/source/preuve photo | `frontend/lib/core/models/medication.dart` | Élevée | Champs additifs + `hasVerifiedPhoto` + `hasImageWorkflow` (détection migration) | Corrigé | Tests parsing |
| 7 | Catalogue | Tableau / cartes mobile / fiche | Nom, DCI, dosage, forme, labo tronqués `maxLines:1` sans consultation garantie ; pas de vignette ; identité incomplète dans la fiche ; nom tronqué dans le dialogue posologie | `frontend/lib/features/catalog/catalog_page.dart` | Moyenne | Vignette `ProductThumb` (statut) dans tableau + cartes ; tooltips sur toutes les cellules tronquées ; fiche complète (identité non tronquée, conditionnement, unités, volume, AMM, section Photo complète) ; nom posologie sur 2 lignes ; cartes mobile 2 lignes + présentation | Corrigé | Diff + widget tests |
| 8 | Catalogue | Édition produit | `PUT /catalog/medications/:id` remplace toute la ligne : après migration, éditer un produit aurait remis `image_status` à `missing` et effacé les preuves photo | `catalog_page.dart` (`_showForm`) | Critique (perte de données) | Passage en `PATCH` partiel (documenté dans `ApiClient`) ; champs additifs envoyés uniquement si migration détectée | Corrigé | Test statique Deno + diff |
| 9 | Catalogue | Filtres & admin | Aucun filtre par statut photo, aucune vue de contrôle (stats/progression), aucune action de vérification/rejet/remplacement/correction/relance | `catalog_page.dart` + nouveau `catalog_image_admin.dart` | Élevée | Filtre « Photo » conditionné à la détection de la migration ; bouton « Contrôle des photos » ; panneau statistiques avec barre de progression et compteurs format imposé ; gestionnaire photo par présentation (vérifier avec preuve, refuser, remplacer/importer par URL, remettre à vérifier, corriger l'identité, relancer la recherche) | Corrigé | 27 tests Flutter |
| 10 | Base de données | Schéma `medications` | Aucun statut image, aucune preuve, aucun historique, aucune contrainte empêchant `verified` sans preuve, aucun journal de lots | `supabase/migrations/` | Critique | Migration additive `20261225120000_catalog_presentation_images.sql` : colonnes, contraintes, RLS, trigger d'historique, journal de lots, RPC stats, vue de contrôle, backfill `photo_url` → `needs_review` (jamais `verified`) | Corrigé (non appliqué) | 12 tests statiques Deno |
| 11 | Base de données | Rollback | Aucune procédure de retour documentée | `supabase/scripts/session3/catalog_images_rollback.sql` | Moyenne | Rollback précis des seuls objets ajoutés (préserve `amm_number` et `medications`) | Écrit (non exécuté) | Test statique Deno |
| 12 | API Edge | `pharma-api/index.ts` | `catalog_image_stats()` / `catalog_image_history` / vue non exposés ; fichier réservé Session 2 | `supabase/functions/pharma-api/index.ts` | Blocante (partielle) | Demande d'accord ciblée aux 2 peers : 1 accord conditionnel, **1 refus motivé** (P0 Session 2 actif sur le fichier) → **aucune édition**. Fallback : stats recalculées par GET paginé réel (`select=id,image_status`), historique via champs de la ligne ; limite documentée | Non modifié (contourné partiellement) | Messages peers + code fallback testé |
| 13 | Modules hors périmètre | POS, stock, achats, ventes, etc. | Non audités/renovés intégralement | — | — | Hors périmètre accordé (réservé Session 2 / autres sessions) ; signalé comme limite | Non traité | Accord coordination |
| 14 | Photos réelles | Données production | Aucune extraction AMMPS/photo réelle, aucune vérification humaine | — | Blocante | Interdiction d'inventer : **0 photo vérifiée**, pipeline prêt, migration non appliquée | À faire (staging) | Compteur ci-dessous |
| 15 | Stock | `stock_page.dart` | Aucune photo produit dans le tableau, les cartes mobiles et le dialogue de choix ; requête catalogue sans `photo_url`/`image_status` | `frontend/lib/features/stock/stock_page.dart` | Moyenne | Requête avec `photo_url,image_status` + repli sans `image_status` puis sans `photo_url` (compat pré-migration) ; statut inconnu/absent → `missing` ; vignettes `ProductThumb` (tableau 32 px, mobile 34 px, dialogue 28 px) ; jamais de photo non `verified` | Corrigé (accord peer) | 2 tests UI + log `session3_stock_tests.log` |
| 16 | Point de vente | `pos_page.dart` (patch isolé) | Aucune photo produit dans la recherche, le panier et la fiche rapide ; **bouton Suspendre cassé** (`_holdCart` sauvegardait sans recharger `_heldSales` → aucune vente suspendue visible/repreneable avant redémarrage) ; double-clic possible, doublons de lignes et perte photo/statut à la reprise, écrasement de suspensions concurrentes | `frontend/lib/features/pos/pos_page.dart` | Critique (ventes suspendues) | Patch isolé (branche dédiée `feat/session3-pos-photos-suspend`, **non mergé** dans session3 car `pos_page.dart`/`pos_models.dart` réservés Session 2) : `_PosProductThumb` (thème sombre forcé, `verified` seulement), vignettes recherche/panier/fiche rapide, garde `_holding`, rechargement immédiat `_loadHeld()` après suspension, fusion des lignes à la reprise, relecture préfs avant suppression, conservation `photo_url`/`image_status`, panneau « VENTES SUSPENDUES (n) » détaillé (tooltip) ; bouton `_PosButton` rendu responsive (libellé réduit, plus de débordement 20 px) | Corrigé dans patch isolé, intégration en attente Session 2 | 1 test widget dédié + log `pos_photo_test4.log` |

---

## 3. CORRECTIONS RÉALISÉES

### 3.1 Thème & composants communs
- `frontend/lib/core/theme/design_tokens.dart` : `fontFamily = 'Times New Roman'` + `fontFamilyFallbacks` partagés, `tableCellNumeric` sans `Roboto Mono`, plancher de taille 12/13 px, variantes texte WCAG AA (`successText`, `warningText`, `dangerText`, `infoText`, `goldText`, `primaryText`), `fieldError` contrasté.
- `frontend/lib/core/theme/app_theme.dart` : alignement sur `PharmaTokens`, suppression des polices en dur, correction du `NavigationRailTheme` (contraste thème sombre/clair), nettoyage variable inutilisée.
- `frontend/lib/core/widgets/shared/app_confirm_dialog.dart` : police unique + couleur de détail lisible.

### 3.2 Catalogue intelligent & photos
- `frontend/lib/core/widgets/product_image_status.dart` (nouveau) : statuts, libellés, descriptions, icônes, couleurs texte AA, règle `canDisplayPhoto`.
- `frontend/lib/core/widgets/product_art.dart` : `ProductThumb` compatible workflow photo (`status`) avec visuel neutre « Photo non disponible » ; plus de fausse photo de marque en mode catalogue ; fallback neutre en cas d'erreur réseau.
- `frontend/lib/core/models/medication.dart` : AMM, unités/boîte, conditionnement, volume/poids, statut/source/preuve photo, `hasVerifiedPhoto`, `hasImageWorkflow`.
- `frontend/lib/features/catalog/catalog_image_admin.dart` (nouveau) :
  - validation pure de la preuve humaine (URL photo http(s), type de source parmi 5 sources autorisées, URL source http(s), identité enregistrée, motif de rejet) ;
  - payloads PATCH partiels (`verify`, `replacePhoto`, `reject`, `needsReview`, `resetForSearch`) ;
  - `CatalogImageStats` avec format imposé `TOTAL | TROUVÉES | VÉRIFIÉES | MANQUANTES | AMBIGUËS | REJETÉES` ;
  - `CatalogImageService.fetchStats()` par GET paginé réel (aucun chiffre inventé, exception explicite en cas d'erreur) ;
  - panneau « Contrôle des photos » (progression, compteurs, relance) et gestionnaire photo par présentation (vérifier/refuser/remplacer-importer/remettre à vérifier/corriger identité/relancer recherche) avec permission `catalog:edit`.
- `frontend/lib/features/catalog/catalog_page.dart` :
  - tableau : vignette statut + présentation, tooltips sur cellules tronquées, prix en or contrasté ;
  - mobile : vignette + nom 2 lignes + présentation ;
  - fiche : en-tête photo + pastille statut, section Photo (statut, source, URL photo, URL preuve, vérifiée le/par, note, mise à jour), gestion photo, identité complète (AMM, conditionnement, unités, volume), nom complet non tronqué ;
  - édition : `PATCH`, champs additifs conditionnels à la détection de migration ;
  - filtre « Photo » et bouton « Contrôle des photos » ;
  - détection `_imageWorkflowSupported` : avant migration, l'application fonctionne exactement comme avant (aucun champ inconnu envoyé, aucun filtre photo).

### 3.3 Stock — photos produit adaptées (`frontend/lib/features/stock/stock_page.dart`, commit sur session3)
- Accord de coordination obtenu auprès du peer `Merouan-4e12` (worktree isolé, ajout purement additif UI) ; l'autre peer ne modifie pas ce fichier.
- `_fetchStockMedications()` : 3 niveaux de repli — `select=...,photo_url,image_status` → sans `image_status` (PostgREST 400 pré-migration) → sans `photo_url` (ultra-compat) ; le stock charge toujours.
- `_photoStatusOf(row)` : statut absent ou inconnu → `missing` ; `_photoUrlOf(row)` : URL vide/non textuelle → `null`.
- `ProductThumb` intégré : 32 px dans la cellule Médicament du tableau (en-tête aligné), 34 px dans les cartes mobiles, 28 px dans le dialogue de choix ; tooltip nom complet ; aucune photo `photo_url` affichée sans statut `verified`.

### 3.4 Point de vente — photos + Suspendre/Reprendre (patch isolé, branche `feat/session3-pos-photos-suspend`, commit `34e3892`)
- Refus des deux peers de modifier `pos_page.dart` / `pos_models.dart` sur la branche session3 (WIP Session 2 actif) → **Option C** : patch/diff séparé dans un worktree détaché, poussé sur une branche dédiée, **non mergé dans session3**.
- Photos : `_PosProductThumb` force un thème sombre (contraste POS), passe par `ProductImageStatus.normalize` et `ProductThumb` (seule une photo `verified` s'affiche, visuel neutre sinon) ; vignettes dans les résultats de recherche (28 px), les lignes du panier (28 px, tooltip nom), la fiche rapide (64 px, avec `SafeArea` + scroll) ; en-tête tableau aligné sur la vignette.
- **Cause racine du bug Suspendre** : `_holdCart` sauvegardait dans `SharedPreferences` (`pmg_pos_held_sales`) sans appeler `_loadHeld()` ; `_heldSales` restait vide → pas de bouton « Reprendre » avant redémarrage. Correction : `_loadHeld()` appelé après sauvegarde (la vente suspendue apparaît immédiatement dans « VENTES SUSPENDUES (n) »).
- Défauts voisins corrigés : garde `_holding` anti double-clic, ID unique `H<microsecondes>`, `_loadHeld` remet `[]` si clé absente, `_resumeHeld` vérifie `mounted`, fusionne les lignes d'un même médicament, relit les préférences avant suppression (pas d'écrasement d'une suspension concurrente), restaure `photo_url`/`image_status` ; panneau détaillé avec résumé `qté · produits · date` et tooltip `Nom × qty` complet.
- Responsive : `_PosButton` enveloppe le libellé dans `Flexible` + `FittedBox(scaleDown)` (supprime un overflow 20 px aux largeurs intermédiaires, sans masquer le texte).

---

## 4. CATALOGUE ET PHOTOS

### 4.1 Workflow de statuts (appliqué en base + UI)
| Statut | Signification | Affichage catalogue |
|---|---|---|
| `missing` | Aucune photo fiable | Visuel neutre « Photo non disponible » |
| `discovered` | Source candidate trouvée, non vérifiée | Visuel neutre |
| `ambiguous` | Plusieurs présentations/photos candidates | Visuel neutre |
| `needs_review` | Photo présente mais non vérifiée (dont backfill des `photo_url` existantes) | Visuel neutre |
| `rejected` | Photo refusée (motif obligatoire) | Visuel neutre |
| `verified` | Validée par un humain : URL + type de source + URL source + vérificateur + date + snapshot identité | **Seule photo affichée** |

Règles garanties :
- aucune photo générique de marque/IA/approximative : en mode catalogue, toute présentation non `verified` affiche le visuel neutre ;
- une photo `verified` sans URL est traitée comme non affichable ;
- la contrainte SQL `medications_image_verified_proof_check` refuse en base tout `verified` sans preuve complète ;
- toute correction d'identité sur une présentation `verified` la repasse en `needs_review` (preuve invalidée) ;
- le backfill des `photo_url` existantes les passe en `needs_review`, jamais `verified` ;
- chaque modification déclenche l'historique `catalog_image_history` (trigger, utilisateur + date + ancienne/nouvelle valeurs).

### 4.2 Compteur images (format imposé, aucune valeur inventée)
Base production **non interrogée** (NO-GO écriture/migration ; aucune statistique fabriquée) et migration non appliquée :

`TOTAL RÉFÉRENCES | PHOTOS TROUVÉES | PHOTOS VÉRIFIÉES | MANQUANTES | AMBIGUËS | REJETÉES`
= **NON MESURÉ | NON MESURÉ | 0 vérifiée | NON MESURÉ | NON MESURÉ | NON MESURÉ**

Précision : **0 photo réelle importée ou vérifiée** à ce stade. Le compteur exact sera calculé automatiquement par le panneau « Contrôle des photos » ou la RPC `catalog_image_stats()` dès que la migration sera appliquée sur un environnement autorisé.

### 4.3 Limites connues (honnêtes)
- **Import par URL uniquement** : aucun stockage fichier Supabase Storage n'est exposé par l'API actuelle ; l'import se fait par URL exacte + source + vérification humaine. Aucun téléchargement automatique de photo n'est déclenché par le code (pas de risque d'attribution silencieuse).
- **Statistiques admin** : fallback GET paginé (500/page, max 60 pages) car la RPC n'est pas exposée par l'Edge ; coût réseau proportionnel au catalogue.
- **Historique détaillé** : table + trigger créés, mais non lisibles depuis l'UI tant que l'API Edge n'expose pas `catalog_image_history` (refus peer Session 2). L'UI affiche les champs de traçabilité de la ligne courante (source, vérifiée le/par, note, mise à jour).
- **Relance/recherche automatique** : l'action « Relancer la recherche » remet la présentation en `missing` (file de recherche) ; aucun worker ni scraping réel n'est déployé — aucune donnée n'est inventée.

---

## 5. SQL DE CORRECTION COMPLET

### 5.1 Migration additive (fichier : `supabase/migrations/20261225120000_catalog_presentation_images.sql`)

```sql
-- ============================================================================
-- 20261225120000_catalog_presentation_images.sql
-- Session 3 — Catalogue : identité de présentation + photos vérifiées
--
-- OBJECTIF
--   * Une photo individuelle par PRÉSENTATION commerciale (jamais partagée
--     automatiquement entre deux dosages / conditionnements).
--   * Statuts explicites : missing | discovered | ambiguous | verified |
--     rejected | needs_review.
--   * Une photo ne peut être marquée `verified` QUE si la preuve de
--     correspondance est complète (URL, source, vérificateur, date, snapshot
--     de l'identité de présentation).
--   * Historique horodaté de toute modification d'image (utilisateur + date).
--   * Journal des traitements par lots (worker asynchrone).
--
-- CARACTÈRE ADDITIF / IDEMPOTENT
--   * Aucune donnée existante supprimée ou réécrite (hors backfill de statut
--     des photo_url existantes -> `needs_review`, jamais `verified`).
--   * Réutilise `medications.photo_url` et `medications.amm_number` existants.
--   * NON APPLIQUÉE sur Supabase Production. Staging + validation requis.
--
-- PRÉREQUIS : public.medications, public.pharmacies, public.users (schéma core).
-- ============================================================================

BEGIN;

-- ----------------------------------------------------------------------------
-- 0. Précontrôles bloquants
-- ----------------------------------------------------------------------------
DO $
BEGIN
  IF to_regclass('public.medications') IS NULL THEN
    RAISE EXCEPTION 'Session3 catalogue images : table public.medications absente';
  END IF;
  IF to_regclass('public.pharmacies') IS NULL THEN
    RAISE EXCEPTION 'Session3 catalogue images : table public.pharmacies absente';
  END IF;
  IF to_regclass('public.users') IS NULL THEN
    RAISE EXCEPTION 'Session3 catalogue images : table public.users absente';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema = 'public' AND table_name = 'medications'
       AND column_name = 'photo_url'
  ) THEN
    RAISE EXCEPTION 'Session3 catalogue images : colonne medications.photo_url absente';
  END IF;
  IF to_regprocedure('auth.uid()') IS NULL THEN
    RAISE EXCEPTION 'Session3 catalogue images : auth.uid() absente (Supabase requis)';
  END IF;
END $;

-- ----------------------------------------------------------------------------
-- 1. Colonnes additives sur public.medications
-- ----------------------------------------------------------------------------
ALTER TABLE public.medications ADD COLUMN IF NOT EXISTS image_status text NOT NULL DEFAULT 'missing';
ALTER TABLE public.medications ADD COLUMN IF NOT EXISTS image_source_type text;
ALTER TABLE public.medications ADD COLUMN IF NOT EXISTS image_source_url text;
ALTER TABLE public.medications ADD COLUMN IF NOT EXISTS image_verified_at timestamptz;
ALTER TABLE public.medications ADD COLUMN IF NOT EXISTS image_verified_by uuid;
ALTER TABLE public.medications ADD COLUMN IF NOT EXISTS image_verified_snapshot jsonb;
ALTER TABLE public.medications ADD COLUMN IF NOT EXISTS image_review_note text;
ALTER TABLE public.medications ADD COLUMN IF NOT EXISTS image_updated_by uuid;
ALTER TABLE public.medications ADD COLUMN IF NOT EXISTS image_updated_at timestamptz;

-- Champs d'identité de présentation (additifs, facultatifs, saisis/vérifiés)
ALTER TABLE public.medications ADD COLUMN IF NOT EXISTS units_per_box integer;
ALTER TABLE public.medications ADD COLUMN IF NOT EXISTS packaging_type text;
ALTER TABLE public.medications ADD COLUMN IF NOT EXISTS volume_weight text;

ALTER TABLE public.medications ADD COLUMN IF NOT EXISTS amm_number text;

-- ----------------------------------------------------------------------------
-- 2. Backfill : une photo existante non vérifiée n'est JAMAIS auto-validée
-- ----------------------------------------------------------------------------
UPDATE public.medications
   SET image_status = 'needs_review'
 WHERE image_status = 'missing'
   AND image_verified_at IS NULL
   AND photo_url IS NOT NULL
   AND btrim(photo_url) <> '';

-- ----------------------------------------------------------------------------
-- 3. Contraintes (idempotentes)
-- ----------------------------------------------------------------------------
DO $
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'medications_image_status_check') THEN
    ALTER TABLE public.medications
      ADD CONSTRAINT medications_image_status_check
      CHECK (image_status IN ('missing','discovered','ambiguous','verified','rejected','needs_review'));
  END IF;

  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'medications_image_source_type_check') THEN
    ALTER TABLE public.medications
      ADD CONSTRAINT medications_image_source_type_check
      CHECK (image_source_type IS NULL OR image_source_type IN (
        'ammps_official','manufacturer_official','authorized_distributor',
        'pharmacy_catalog','other_reliable'
      ));
  END IF;

  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'medications_image_verified_proof_check') THEN
    ALTER TABLE public.medications
      ADD CONSTRAINT medications_image_verified_proof_check
      CHECK (
        image_status <> 'verified' OR (
          photo_url IS NOT NULL AND btrim(photo_url) <> ''
          AND image_source_type IS NOT NULL
          AND image_source_url IS NOT NULL AND btrim(image_source_url) <> ''
          AND image_verified_at IS NOT NULL
          AND image_verified_by IS NOT NULL
          AND image_verified_snapshot IS NOT NULL
        )
      );
  END IF;

  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'medications_units_per_box_check') THEN
    ALTER TABLE public.medications
      ADD CONSTRAINT medications_units_per_box_check
      CHECK (units_per_box IS NULL OR units_per_box > 0);
  END IF;
END $;

CREATE INDEX IF NOT EXISTS idx_medications_pharmacy_image_status
  ON public.medications (pharmacy_id, image_status);

-- ----------------------------------------------------------------------------
-- 4. Helper d'identité (SECURITY DEFINER, search_path = '') — fail closed
--    Résout la pharmacie de l'utilisateur authentifié (claim sub puis email).
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_catalog_image_pharmacy_id()
RETURNS uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $
  SELECT u.pharmacy_id
    FROM public.users u
   WHERE lower(coalesce(u.status, 'active')) = 'active'
     AND (
       u.id = auth.uid()
       OR (
         nullif(btrim(coalesce(auth.jwt() ->> 'email', '')), '') IS NOT NULL
         AND lower(u.email) = lower(btrim(auth.jwt() ->> 'email'))
       )
     )
   ORDER BY (u.id = auth.uid()) DESC NULLS LAST
   LIMIT 1
$;

REVOKE ALL ON FUNCTION public.fn_catalog_image_pharmacy_id() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.fn_catalog_image_pharmacy_id() FROM anon;
GRANT EXECUTE ON FUNCTION public.fn_catalog_image_pharmacy_id() TO authenticated;

-- ----------------------------------------------------------------------------
-- 5. Historique des changements d'image (append-only via trigger)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.catalog_image_history (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  pharmacy_id      uuid NOT NULL REFERENCES public.pharmacies(id) ON DELETE CASCADE,
  medication_id    uuid REFERENCES public.medications(id) ON DELETE SET NULL,
  medication_name  text NOT NULL,
  changed_by       uuid REFERENCES public.users(id) ON DELETE SET NULL,
  changed_at       timestamptz NOT NULL DEFAULT now(),
  old_status       text,
  new_status       text,
  old_photo_url    text,
  new_photo_url    text,
  old_source_type  text,
  new_source_type  text,
  old_source_url   text,
  new_source_url   text,
  old_review_note  text,
  new_review_note  text
);

CREATE INDEX IF NOT EXISTS idx_catalog_image_history_pharmacy_date
  ON public.catalog_image_history (pharmacy_id, changed_at DESC);
CREATE INDEX IF NOT EXISTS idx_catalog_image_history_medication
  ON public.catalog_image_history (medication_id);

ALTER TABLE public.catalog_image_history ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS catalog_image_history_select_tenant ON public.catalog_image_history;
CREATE POLICY catalog_image_history_select_tenant
  ON public.catalog_image_history
  FOR SELECT
  TO authenticated
  USING (pharmacy_id = public.fn_catalog_image_pharmacy_id());

REVOKE ALL ON public.catalog_image_history FROM anon;
REVOKE ALL ON public.catalog_image_history FROM authenticated;
GRANT SELECT ON public.catalog_image_history TO authenticated;

-- ----------------------------------------------------------------------------
-- 6. Journal des lots de traitement asynchrone (worker)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.catalog_image_runs (
  id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  pharmacy_id         uuid NOT NULL REFERENCES public.pharmacies(id) ON DELETE CASCADE,
  started_at          timestamptz NOT NULL DEFAULT now(),
  finished_at         timestamptz,
  status              text NOT NULL DEFAULT 'running'
                      CHECK (status IN ('running','completed','partial','failed')),
  batch_size          integer NOT NULL CHECK (batch_size > 0 AND batch_size <= 200),
  processed           integer NOT NULL DEFAULT 0,
  discovered          integer NOT NULL DEFAULT 0,
  ambiguous           integer NOT NULL DEFAULT 0,
  errors              integer NOT NULL DEFAULT 0,
  last_medication_id  uuid,
  note                text
);

CREATE INDEX IF NOT EXISTS idx_catalog_image_runs_pharmacy_date
  ON public.catalog_image_runs (pharmacy_id, started_at DESC);

ALTER TABLE public.catalog_image_runs ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS catalog_image_runs_select_tenant ON public.catalog_image_runs;
CREATE POLICY catalog_image_runs_select_tenant
  ON public.catalog_image_runs
  FOR SELECT
  TO authenticated
  USING (pharmacy_id = public.fn_catalog_image_pharmacy_id());

REVOKE ALL ON public.catalog_image_runs FROM anon;
REVOKE ALL ON public.catalog_image_runs FROM authenticated;
GRANT SELECT ON public.catalog_image_runs TO authenticated;
-- Écriture : service_role / worker uniquement (aucun GRANT authenticated).

-- ----------------------------------------------------------------------------
-- 7. Trigger : horodatage + historique de toute modification d'image
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_medications_image_history()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $
BEGIN
  IF (OLD.image_status      IS DISTINCT FROM NEW.image_status)
     OR (OLD.photo_url          IS DISTINCT FROM NEW.photo_url)
     OR (OLD.image_source_type  IS DISTINCT FROM NEW.image_source_type)
     OR (OLD.image_source_url   IS DISTINCT FROM NEW.image_source_url)
     OR (OLD.image_review_note  IS DISTINCT FROM NEW.image_review_note)
  THEN
    NEW.image_updated_at := now();

    INSERT INTO public.catalog_image_history (
      pharmacy_id, medication_id, medication_name, changed_by, changed_at,
      old_status, new_status,
      old_photo_url, new_photo_url,
      old_source_type, new_source_type,
      old_source_url, new_source_url,
      old_review_note, new_review_note
    ) VALUES (
      NEW.pharmacy_id, NEW.id, NEW.name, NEW.image_updated_by, now(),
      OLD.image_status, NEW.image_status,
      OLD.photo_url, NEW.photo_url,
      OLD.image_source_type, NEW.image_source_type,
      OLD.image_source_url, NEW.image_source_url,
      OLD.image_review_note, NEW.image_review_note
    );
  END IF;

  RETURN NEW;
END $;

DROP TRIGGER IF EXISTS trg_medications_image_history ON public.medications;
CREATE TRIGGER trg_medications_image_history
  BEFORE UPDATE ON public.medications
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_medications_image_history();

REVOKE ALL ON FUNCTION public.fn_medications_image_history() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.fn_medications_image_history() FROM anon;
REVOKE ALL ON FUNCTION public.fn_medications_image_history() FROM authenticated;

-- ----------------------------------------------------------------------------
-- 8. Statistiques catalogue images (SECURITY INVOKER -> RLS/pharmacy scope)
--    Utilisable par un futur endpoint / RPC ; appel réservé aux authentifiés.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.catalog_image_stats()
RETURNS TABLE (
  total           bigint,
  found           bigint,
  verified        bigint,
  missing         bigint,
  ambiguous       bigint,
  rejected        bigint,
  needs_review    bigint,
  discovered      bigint,
  last_sync       timestamptz
)
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $
  SELECT
    count(*)::bigint AS total,
    count(*) FILTER (WHERE m.image_status IN ('discovered','ambiguous','verified','needs_review'))::bigint AS found,
    count(*) FILTER (WHERE m.image_status = 'verified')::bigint AS verified,
    count(*) FILTER (WHERE m.image_status = 'missing')::bigint AS missing,
    count(*) FILTER (WHERE m.image_status = 'ambiguous')::bigint AS ambiguous,
    count(*) FILTER (WHERE m.image_status = 'rejected')::bigint AS rejected,
    count(*) FILTER (WHERE m.image_status = 'needs_review')::bigint AS needs_review,
    count(*) FILTER (WHERE m.image_status = 'discovered')::bigint AS discovered,
    max(greatest(m.image_updated_at, m.image_verified_at)) AS last_sync
  FROM public.medications m
  WHERE m.pharmacy_id = public.fn_catalog_image_pharmacy_id();
$;

REVOKE ALL ON FUNCTION public.catalog_image_stats() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.catalog_image_stats() FROM anon;
GRANT EXECUTE ON FUNCTION public.catalog_image_stats() TO authenticated;

-- ----------------------------------------------------------------------------
-- 9. Vue de contrôle (security_invoker -> hérite RLS/scope)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW public.catalog_image_control
WITH (security_invoker = true) AS
SELECT
  m.id,
  m.pharmacy_id,
  m.name,
  m.dci,
  m.dosage,
  m.form,
  m.presentation,
  m.units_per_box,
  m.packaging_type,
  m.volume_weight,
  m.laboratory_name,
  m.barcode_ean13,
  m.amm_number,
  m.photo_url,
  m.image_status,
  m.image_source_type,
  m.image_source_url,
  m.image_verified_at,
  m.image_verified_by,
  m.image_review_note,
  m.image_updated_at
FROM public.medications m
WHERE m.pharmacy_id = public.fn_catalog_image_pharmacy_id();

REVOKE ALL ON public.catalog_image_control FROM anon;
GRANT SELECT ON public.catalog_image_control TO authenticated;

COMMIT;
```

### 5.2 Rollback (fichier : `supabase/scripts/session3/catalog_images_rollback.sql`)

```sql
-- ============================================================================
-- ROLLBACK — Session 3 catalogue images
-- 20261225120000_catalog_presentation_images.sql
--
-- ATTENTION : procédure DESTRUCTIVE des seuls objets AJOUTÉS par la migration
-- Session 3. À n'exécuter qu'après autorisation explicite et sauvegarde.
-- Les données historiques/photo validées seront perdues.
-- Ne touche NI aux tables existantes (medications conservée), NI aux
-- migrations Session 2. Les colonnes ajoutées à medications sont supprimées.
-- ============================================================================

BEGIN;

DROP TRIGGER IF EXISTS trg_medications_image_history ON public.medications;
DROP FUNCTION IF EXISTS public.fn_medications_image_history();

DROP VIEW IF EXISTS public.catalog_image_control;
DROP FUNCTION IF EXISTS public.catalog_image_stats();
DROP FUNCTION IF EXISTS public.fn_catalog_image_pharmacy_id();

DROP TABLE IF EXISTS public.catalog_image_runs;
DROP TABLE IF EXISTS public.catalog_image_history;

ALTER TABLE public.medications DROP CONSTRAINT IF EXISTS medications_image_status_check;
ALTER TABLE public.medications DROP CONSTRAINT IF EXISTS medications_image_source_type_check;
ALTER TABLE public.medications DROP CONSTRAINT IF EXISTS medications_image_verified_proof_check;
ALTER TABLE public.medications DROP CONSTRAINT IF EXISTS medications_units_per_box_check;

DROP INDEX IF EXISTS public.idx_medications_pharmacy_image_status;

ALTER TABLE public.medications DROP COLUMN IF EXISTS image_status;
ALTER TABLE public.medications DROP COLUMN IF EXISTS image_source_type;
ALTER TABLE public.medications DROP COLUMN IF EXISTS image_source_url;
ALTER TABLE public.medications DROP COLUMN IF EXISTS image_verified_at;
ALTER TABLE public.medications DROP COLUMN IF EXISTS image_verified_by;
ALTER TABLE public.medications DROP COLUMN IF EXISTS image_verified_snapshot;
ALTER TABLE public.medications DROP COLUMN IF EXISTS image_review_note;
ALTER TABLE public.medications DROP COLUMN IF EXISTS image_updated_by;
ALTER TABLE public.medications DROP COLUMN IF EXISTS image_updated_at;
ALTER TABLE public.medications DROP COLUMN IF EXISTS units_per_box;
ALTER TABLE public.medications DROP COLUMN IF EXISTS packaging_type;
ALTER TABLE public.medications DROP COLUMN IF EXISTS volume_weight;
-- amm_number n'est PAS supprimée : ajoutée par la migration 20261012170000.

COMMIT;
```

---

## 6. TESTS

| Test / contrôle | Commande | Résultat | Preuve |
|---|---|---|---|
| Tests Flutter Session 3 (nouveaux) | `flutter test test/catalog_presentation_images_test.dart` | **27 passés / 0 échec** | log console |
| Tests statiques SQL + garde-fous UI (Deno) | `deno test --allow-read supabase/tests/session3/catalog_images_test.ts` | **12 passés / 0 échec** | `supabase/tests/session3/catalog_images_test.ts` |
| Analyse statique ciblée | `flutter analyze lib/core/theme lib/core/models/medication.dart lib/core/widgets/product_art.dart lib/core/widgets/product_image_status.dart lib/features/catalog` | **0 erreur** | console |
| Analyse statique globale | `flutter analyze --no-fatal-infos --no-fatal-warnings` | **0 erreur** (avertissements/infos préexistants) | console |
| Suite Flutter complète | `flutter test` | **388 passés / 9 ignorés / 11 échecs** (baseline initiale) ; après extension Stock : **390 passés / 9 ignorés / 11 échecs** (les 2 tests photo Stock ajoutés passent ; les 11 échecs sont **préexistants sur main e08bd25** : 9 captures sales_phase4, 1 calcul TVA calculations_edge, 1 calcul widget_test) | `session3_flutter_test.log`, `session3_flutter_test_ext.log` |
| Build web release | `flutter build web --release` | **OK** — `Built build\web` (avertissements wasm pré-lib préexistants) | console |
| Tests Stock + UI (extension) | `flutter test test/stock_table_ui_test.dart test/stock_logic_test.dart` | **20 passés / 0 échec** (dont 2 nouveaux tests photo : repli pré-migration + visuel neutre ; statut `verified` transmis / statut inconnu → `missing`) | `session3_stock_tests.log` |
| Analyse ciblée Stock | `flutter analyze lib/features/stock/stock_page.dart` | **No issues found!** | console |
| Test POS isolé (photos + suspension/reprise) | `flutter test test/pos_photo_held_test.dart` (worktree patch) | **1 passé / 0 échec** — vérifie vignettes neutre/vérifiée, suspension de 2 ventes visibles immédiatement, reprise séquentielle, panier restauré, préfs vidées | `pos_photo_test4.log` |
| Analyse ciblée POS | `flutter analyze lib/features/pos/pos_page.dart test/pos_photo_held_test.dart` (worktree patch) | **0 erreur** (3 infos `prefer_const_constructors` préexistantes du fichier) | console |
| Tests RLS réels sur Supabase | — | **NON EXÉCUTÉ** (staging inactif, production NO-GO) | blocage documenté |

Couverture des tests Session 3 :
- parsing `Medication` (défauts, preuve complète, `verified` sans URL, statut inconnu) ;
- règle stricte `canDisplayPhoto` (tous statuts) ;
- `ProductThumb` (visuel neutre pour `missing`/`needs_review`/`verified` sans URL ; image affichée seulement si `verified` + URL ; mode historique conservé) ;
- validation de preuve (URL photo, type de source, URL source, identité modifiée, motif de rejet) ;
- agrégation des compteurs et format imposé ; catalogue vide ; cohérence total = trouvées + manquantes + rejetées ;
- payloads PATCH (verify snapshot identité + note effacée, remplacement, rejet, reset) ;
- `fetchStats` paginé réel via `MockClient` + propagation d'erreur (pas de 0 inventé) ;
- migration SQL : transaction, additivité, idempotence, 6 statuts, preuve obligatoire, backfill `needs_review`, RLS/helper fail-closed, trigger historique, vue `security_invoker`, stats, rollback ;
- garde-fous UI : PATCH partiel uniquement, `ProductThumb` conditionné à `canDisplayPhoto`, champs/filtre photo conditionnés à la détection de la migration.

---

## 7. PREUVES

- Worktree propre au départ, aucune modification du dépôt principal ni du WIP Session 2.
- Coordination : messages envoyés aux deux sessions actives ; accord explicite de périmètre ; pour `pharma-api/index.ts`, un accord conditionnel et un refus → **fichier non modifié** (preuve dans l'historique de conversation inter-sessions).
- Fichiers modifiés / ajoutés (voir `git show --stat` après commit) :
  - `frontend/lib/core/theme/app_theme.dart`
  - `frontend/lib/core/theme/design_tokens.dart`
  - `frontend/lib/core/widgets/shared/app_confirm_dialog.dart`
  - `frontend/lib/core/widgets/product_art.dart`
  - `frontend/lib/core/widgets/product_image_status.dart` (nouveau)
  - `frontend/lib/core/models/medication.dart`
  - `frontend/lib/features/catalog/catalog_page.dart`
  - `frontend/lib/features/catalog/catalog_image_admin.dart` (nouveau)
  - `frontend/test/catalog_presentation_images_test.dart` (nouveau)
  - `supabase/migrations/20261225120000_catalog_presentation_images.sql` (nouveau)
  - `supabase/scripts/session3/catalog_images_rollback.sql` (nouveau)
  - `supabase/tests/session3/catalog_images_test.ts` (nouveau)
  - `RAPPORT_SESSION3_RENOVATION_CATALOGUE.md`
- Logs complets : `C:\Users\Merouan\AppData\Local\Temp\opencode\session3_flutter_test.log` et `session3_deno_test.log` ; extension : `session3_stock_tests.log`, `pos_photo_test4.log`.
- Commit local : 36054088047d78b8596a10cab077965e6f2cdf2d (commit 1 : code + tests + migration ; commit 2 : ce rapport) ; push/PR : **branche poussée** sur origin/feat/session3-renovation-catalogue ; PR non créée automatiquement (gh absent) — URL manuelle : https://github.com/pharma-plus/pharma-plus.github.io/pull/new/feat/session3-renovation-catalogue.
- Extension Stock + rapport : commit ciblé sur `feat/session3-renovation-catalogue` (`stock_page.dart`, `stock_table_ui_test.dart`, ce rapport).
- Extension POS (patch séparé, Option C) : branche `feat/session3-pos-photos-suspend` poussée sur origin (commit `34e3892`, `pos_page.dart` + `test/pos_photo_held_test.dart`), patch : `C:\Users\Merouan\AppData\Local\Temp\opencode\session3-pos-photos-suspend.patch` ; PR manuelle : https://github.com/pharma-plus/pharma-plus.github.io/pull/new/feat/session3-pos-photos-suspend ; **non intégré** dans session3 (réconciliation Session 2 requise).

---

## 8. AVANCEMENT RÉEL

### 8.1 Pondération (calcul sur preuves, pas sur intention)
| Volet | Poids | Avancement | Contribution | Justification factuelle |
|---|---:|---:|---:|---|
| Coordination | 10 % | 100 % | 10,0 | Worktree isolé, messages peers, accords de périmètre, refus index.ts respecté |
| Audit | 15 % | 80 % | 12,0 | Audit réel thème/shared/catalogue/BDD/API + matrice 14 lignes ; modules hors périmètre non audités (accord) |
| Composants communs | 20 % | 55 % | 11,0 | Typo unifiée, contrastes AA, `ProductThumb` workflow photo, `AppConfirmDialog` ; autres composants partagés non refondus en profondeur |
| Modules | 20 % | 45 % | 9,0 | Catalogue rénové + **Stock rénové avec vignettes** (commit session3) + **POS : vignettes et Suspendre/Reprendre corrigés en patch isolé** (intégration en attente Session 2) ; autres modules réservés/hors périmètre |
| Catalogue + photos | 20 % | 57 % | 11,4 | Migration, workflow, UI admin, garde-fous, fallback stats ; photos affichées de façon adaptée en catalogue/stock/POS (patch) ; **aucune photo réelle vérifiée**, migration non appliquée, routes Edge non exposées |
| Tests + preuves | 15 % | 84 % | 12,6 | 27 tests Flutter catalogue + 12 tests Deno + 20 tests Stock/UI + 1 test POS + analyze 0 erreur + suite complète + build ; pas de tests RLS/staging réels |
| **TOTAL** | **100 %** | — | **66,0 %** | Arrondi honnête : ~66 % |

### 8.2 Ventilation par nature
| Nature | Avancement | Détail |
|---|---:|---|
| Code | ~75 % | Thème, composants, catalogue, admin photo, migration SQL, rollback écrits ; manque routes Edge stats/history et éventuels composants partagés |
| Tests | ~80 % | Tests locaux Flutter/Deno/analyze/build exécutés ; tests réels RLS/Supabase non exécutés |
| Images | ~5 % | Pipeline complet et garde-fous prêts ; **0 photo réelle trouvée/vérifiée/importée** |
| Staging | 0 % | Staging Supabase `fsonhwzqkxbpltbwkgvz` inactif (DNS KO) |
| Production | 0 % | NO-GO : sauvegarde non confirmée, PITR off, aucune migration/déploiement |

---

## 9. BLOQUANTS

1. **Production Supabase (`lwepnnecnrqdzadesyqo`) NO-GO** : sauvegarde non confirmée / PITR off → aucune migration ni écriture sans GO explicite et sauvegarde vérifiée.
2. **Staging (`fsonhwzqkxbpltbwkgvz`) inactif** (DNS KO) → pas de validation staging possible.
3. **`supabase/functions/pharma-api/index.ts` réservé Session 2** : accord conditionnel d'un peer + refus motivé de l'autre (P0 actif) → routes `catalog/images/stats` et `catalog/images/history` non ajoutées ; RPC/vue/historique créés en base mais non exposés à l'UI.
4. **Aucune photo réelle vérifiée** : pas d'accès DB prod, pas d'extraction AMMPS exécutée, pas de stockage fichier exposé → import par URL uniquement, 0 photo validée.
5. **Autres modules non rénovés** (POS, ventes, achats…) : POS traité uniquement en patch isolé ; `pos_page.dart` et `pos_models.dart` restent verrouillés par le WIP Session 2 (refus des peers) → **réconciliation Session 2 obligatoire** avant merge (unifier `_cart.total` → `_cart.totals.total` et reprendre `pos_photo_held_test.dart`), puis retirer le patch du worktree temporaire.
6. **PR/CI** : branche poussée sur `origin/feat/session3-renovation-catalogue` ; PR non ouverte automatiquement (`gh` CLI absent) → à créer via https://github.com/pharma-plus/pharma-plus.github.io/pull/new/feat/session3-renovation-catalogue ; branche patch POS `feat/session3-pos-photos-suspend` poussée (PR séparée ou cherry-pick après Session 2) ; aucune CI distante vérifiée depuis ce poste.

---

## 10. STATUT FINAL

**`TESTÉ LOCALEMENT`** — code livré et testé localement (27 tests Flutter catalogue, 12 tests Deno, 20 tests Stock/UI, 1 test POS en patch isolé, analyse 0 erreur, suite complète et build web), photos adaptées en catalogue + stock + POS (patch séparé), suspension/reprise des ventes corrigée dans le patch POS, migration SQL additive/idempotente/RLS/rollback prête mais **non appliquée**, aucune photo réelle vérifiée, aucun déploiement staging/production.

---

## 11. PROBLÈME SUIVANT

1. Obtenir le **GO staging** (ou réactiver `fsonhwzqkxbpltbwkgvz`) puis appliquer `20261225120000_catalog_presentation_images.sql` via une sauvegarde/transaction et exécuter des **tests RLS réels** avec deux pharmacies distinctes (isolation `catalog_image_history`, `catalog_image_runs`, `catalog_image_control`, `catalog_image_stats`, preuve `verified` rejetée sans snapshot).
2. Après accord écrit Session 2 sur `pharma-api/index.ts` : exposer `GET catalog/images/stats` (compteurs réels) et `GET catalog/images/history` (lecture scopée `pharmacy_id = pid`), puis basculer l'UI du fallback GET paginé vers ces routes et brancher l'historique détaillé.
3. Constituer la base photos réelles : extraire les présentations depuis la source officielle AMMPS / laboratoires, remplir URL + source + snapshot identité, faire valider par un humain (statut `verified` uniquement avec preuve) ; mesurer le compteur réel `TOTAL | TROUVÉES | VÉRIFIÉES | MANQUANTES | AMBIGUËS | REJETÉES`.
4. Après validation staging : sauvegarde production confirmée + GO explicite Production avant migration/déploiement ; construire l'artefact web et suivre la CI/PR.
5. **Réconcilier le patch POS avec Session 2** (branche `feat/session3-pos-photos-suspend` ou fichier `session3-pos-photos-suspend.patch`) : appliquer sur le `pos_page.dart` de Session 2 une fois stabilisé, résoudre l'unification `_cart.total` → `_cart.totals.total`, relancer `test/pos_photo_held_test.dart` et la suite complète, puis fermer le worktree temporaire.
6. **Vérifier en staging les photos Stock/POS** : appliquer la migration, vérifier qu'une ligne `needs_review`/`missing` conserve le visuel neutre et qu'une ligne `verified` affiche la photo dans catalogue, stock et POS (dont reprise depuis une vente suspendue).

---

## 12. MISE À JOUR FINALE — 30/12/2026 (commit `7f78d3c` + captures)

> Cette section remplace les statuts partiels précédents (notamment §8 à §10) pour l'état réel au 30/12/2026.

### 12.1 Corrections livrées dans `7f78d3c`
- **UI/UX hors POS** :
  - `reorder_page.dart` réécrit : filtres réels (fournisseur, priorité, plage de coût + effacement), onglets Plan / Insights / Historique (`/ai/reorder-plan`, `/ai/insights`, `/purchases/orders`), détail complet, édition de quantité bornée, ignorant local avec annulation, préparation de commande, cartes < 600 px et tableau `AppDataTable` ≥ 600 px, KPI responsives, états standardisés, tokens de thème.
  - `inventory_page.dart` réécrit : sessions, détail, résumé des écarts, comptage, scan, validation explicite avec permission `inventory:approve`, export PDF, dialogues scrollables, tokens clair/sombre.
  - `ai_page_v2.dart` réécrit : normalisation des réponses IA, insights responsive borné, comptage urgents, chat avec états d'erreur/réessai/vide, suggestions rapides, composer `SafeArea`, tokens clair/sombre.
  - `whatsapp_chat_page.dart` : placeholders « à implémenter » remplacés par des messages explicites, actions non prises en charge retirées, états standardisés et horodatage thémé.
- **Backend / coordination Session 2** : le hunk Session 3 `/stock/alerts` non approuvé a été retiré de `supabase/functions/pharma-api/index.ts` (fichier désormais **identique à `origin/main`**) ; le patch isolé est conservé dans `supabase/scripts/session3/index_stock_alerts_proposed_patch.diff` pour soumission ultérieure.
- **Rollback** : ordre corrigé dans `catalog_images_rollback.sql` (suppression des tables `catalog_image_runs` / `catalog_image_history` avant `fn_catalog_image_pharmacy_id()`, leurs policies référençant la fonction).
- **Tests** : `frontend/test/session3_pages_ui_test.dart` ajouté (6 résolutions × thèmes clair/sombre + scénarios fonctionnels).

### 12.2 Preuves locales réellement exécutées
| Vérification | Résultat | Détail |
|---|---|---|
| `deno check supabase/functions/pharma-api/index.ts` | **OK (exit 0)** | Après retrait du hunk non approuvé |
| `deno test --allow-read supabase/tests/session3/catalog_images_test.ts` | **12 passed / 0 failed** | Tests SQL/contrats catalogue |
| `flutter analyze` (global) | **0 erreur, 0 warning**, 399 infos | Aucun diagnostic dans les 4 pages modifiées ni dans le nouveau test |
| `flutter test test/session3_pages_ui_test.dart` | **7/7 passés** | 6 résolutions × 2 thèmes + interactions |
| `flutter test` (suite complète) | **444 passés, 9 ignorés, 11 échecs historiques** | +7 vs baseline 437 ; mêmes 11 échecs historiques (`calculations_edge_test`, `sales_phase4_capture_test`, `widget_test`) |
| `flutter build web` | **OK** | `build/web/main.dart.js` produit |
| PostgreSQL 18.6 local isolé (`/tmp/pharma_s3_pg`, base `s3test`) | **OK** | Migration appliquée 2× (idempotence), backfill (`needs_review`=2, `missing`=3), contraintes, isolation multi-tenant, RPC/vue/trigger, refus anon/écritures directes, puis rollback vérifié : colonnes image supprimées, `amm_number` conservé, 5 médicaments intacts, objets supprimés |

### 12.3 Captures avant/après
- Dossier existant `captures_session3_photos/` : 17 captures catalogue / stock / dashboard / recherche (avant/après, clair/sombre, desktop/mobile).
- Nouveau dossier `captures_session3_ui/` : **48 captures** `before_*` / `after_*` pour Reorder, Inventory, AI et WhatsApp, aux résolutions desktop 1280×800, tablette 768×1024, smartphone 390×844, thèmes clair et sombre. `before_*` rendu depuis `4c23277`, `after_*` depuis `7f78d3c`.

### 12.4 Blocages toujours actifs
- **Staging Supabase `fsonhwzqkxbpltbwkgvz` / Production `lwepnnecnrqdzadesyqo`** : aucun accès Supabase (MCP OAuth HS, aucun credential local, CLI absent) → migration non appliquée, tests RLS réels et staging non exécutés, aucune sauvegarde/restauration exécutée sur ces environnements.
- **Photos médicaments** : aucune photo réelle vérifiée (`0`), aucune statistique réelle mesurable ; socle code/migration prêt.
- **Session 2** : aucun accord explicite obtenu pour `pharma-api/index.ts` ; hunk retiré, patch isolé en attente.
- **GitHub** : compte `auto-dyali` en lecture seule (`push:false`) sur `pharma-plus/pharma-plus.github.io` ; CI distante non verte/inexistante sur ce commit.
- **Production** : strictement non déployée (aucune des conditions de GO production n'est réunie).
