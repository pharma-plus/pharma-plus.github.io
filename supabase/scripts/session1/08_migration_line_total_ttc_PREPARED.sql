-- ============================================================
-- !!! MIGRATION PRÉPARÉE — NE PAS APPLIQUER SANS AUTORISATION !!!
-- SESSION 1 — Alignement sale_items.line_total sur la règle TTC (19/11/2026)
-- ------------------------------------------------------------
-- CONTEXTE (audit P0-TTC, voir rapport Session 1) :
--   · En base LIVE, sale_items.line_total est une colonne GENERATED ALWAYS
--     (ancienne formule "avec TVA", créée HORS dépôt le 20/12/2026).
--   · L'Edge Function POST /sales n'envoie PAS line_total (un INSERT explicite
--     sur une colonne GENERATED ALWAYS serait rejeté par PostgreSQL : erreur 428C9).
--   · Conséquence : line_total live suit l'ancienne formule, INCOHÉRENTE avec la
--     règle TTC validée (line_total doit être le TTC net après remise de ligne).
--   · Le schéma LOCAL (database/schema) a une colonne simple DEFAULT 0 (dérive).
--
-- OBJECTIF : remplacer le calcul GENERATED par un trigger TTC, pour que
--   line_total = round2(quantity × unit_price × (1 − clamp(discount_percent,0,100)/100))
--   quelle que soit la source de l'insert (Edge, backfill, correction manuelle).
--
-- AVANT D'APPLIQUER (OBLIGATOIRE) :
--   1) Valider sur STAGING (projet fsonhwzqkxbpltbwkgvz) avec accès autorisé.
--   2) CAPTURER l'expression GENERATED originale (inconnue, hors dépôt) pour le
--      rollback :  SELECT pg_get_constraintdef(oid) FROM pg_constraint ...
--                  ou  SELECT adbin FROM pg_attrdef ... / information_schema.columns
--      sans cette capture, le rollback ne peut pas restaurer l'expression live.
--   3) Décider du TRAITEMENT DES LIGNES EXISTANTES (backfill) : cette migration
--      ne corrige que les INSERT/UPDATE futurs ; les ventes existantes gardent
--      l'ancien line_total. Utiliser 02/04 pour identifier les écarts, puis un
--      backfill autorisé et transactionnel (hors périmètre de ce fichier).
--
-- IDEMPOTENTE : oui (DO ... IF EXISTS, DROP TRIGGER IF EXISTS, CREATE OR REPLACE).
-- ============================================================

\set ON_ERROR_STOP on
BEGIN;

-- 1) Si la colonne est GENERATED (cas live), retirer l'expression pour que le
--    trigger puisse écrire line_total. No-op si la colonne est simple (cas local).
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'sale_items'
      AND column_name = 'line_total' AND is_generated = 'ALWAYS'
  ) THEN
    ALTER TABLE public.sale_items ALTER COLUMN line_total DROP EXPRESSION;
  END IF;
END $$;

-- 2) Retirer tout DEFAULT contradictoire (no-op si absent).
ALTER TABLE public.sale_items ALTER COLUMN line_total DROP DEFAULT;

-- 3) Fonction de calcul TTC — miroir exact de sale_financials.ts (computeSaleFinancials)
--    et de calculations.dart. line_total = TTC net après remise de ligne (TVA NON ajoutée).
CREATE OR REPLACE FUNCTION fn_sale_item_line_total_ttc() RETURNS trigger AS $$
BEGIN
  NEW.line_total := ROUND(
        NEW.quantity * NEW.unit_price
        * (1 - LEAST(GREATEST(COALESCE(NEW.discount_percent, 0), 0), 100) / 100.0)
      , 2);
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- 4) Trigger BEFORE INSERT OR UPDATE sur les colonnes qui influencent line_total.
DROP TRIGGER IF EXISTS trg_sale_item_line_total_ttc ON public.sale_items;
CREATE TRIGGER trg_sale_item_line_total_ttc
  BEFORE INSERT OR UPDATE OF quantity, unit_price, discount_percent
  ON public.sale_items
  FOR EACH ROW EXECUTE FUNCTION fn_sale_item_line_total_ttc();

COMMIT;

-- VÉRIFICATION POST-APPLICATION (à exécuter séparément, lecture seule) :
--   INSERT d'une ligne test (qty 2 × 100, remise 0) -> line_total attendu 200.00
--   INSERT d'une ligne test (qty 1 × 100, remise 100%) -> line_total attendu 0.00
--   INSERT d'une ligne test (qty 2 × 50, remise 10%) -> line_total attendu 90.00
--   (puis ROLLBACK de la vérification — ne pas persister de données de test)
