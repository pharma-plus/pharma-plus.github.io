-- ============================================================
-- !!! ROLLBACK PRÉPARÉ — NE PAS EXÉCUTER SANS AUTORISATION !!!
-- SESSION 1 — Rollback de la migration 08 (fn_sale_item_line_total_ttc)
-- ------------------------------------------------------------
-- LIMITE IMPORTANTE :
--   L'expression GENERATED ALWAYS originale de sale_items.line_total (créée hors
--   dépôt le 20/12/2026) n'est PAS connue avec certitude dans le dépôt. Ce
--   rollback retire le trigger/fonction et restaure un DEFAULT 0, mais il ne peut
--   PAS restaurer l'expression GENERATED live.
--   -> AVANT d'appliquer 08, CAPTURER l'expression originale (voir 08, étape 2).
--   -> Si la colonne était GENERATED en live et que le rollback est nécessaire,
--      le propriétaire/DBA doit rétablir MANUELLEMENT l'expression capturée :
--        ALTER TABLE public.sale_items ALTER COLUMN line_total
--          ADD GENERATED ALWAYS AS (<expression_originale_capturée>) STORED;
--
-- Ce rollback est sûr et idempotent pour le cas "colonne simple" (schéma local).
-- ============================================================

\set ON_ERROR_STOP on
BEGIN;

-- 1) Retirer le trigger et la fonction introduits par 08.
DROP TRIGGER IF EXISTS trg_sale_item_line_total_ttc ON public.sale_items;
DROP FUNCTION IF EXISTS fn_sale_item_line_total_ttc();

-- 2) Restaurer un DEFAULT 0 (état du schéma local). No-op fonctionnel si la
--    colonne doit redevenir GENERATED (voir limite ci-dessus).
ALTER TABLE public.sale_items ALTER COLUMN line_total SET DEFAULT 0;

COMMIT;

-- VÉRIFICATION POST-ROLLBACK (lecture seule) :
--   SELECT tgname FROM pg_trigger WHERE tgrelid='sale_items'::regclass AND NOT tgisinternal;
--     -> trg_sale_item_line_total_ttc doit être ABSENT.
--   SELECT column_default, is_generated FROM information_schema.columns
--     WHERE table_name='sale_items' AND column_name='line_total';
--     -> local : default=0, is_generated=NEVER. live : rétablir GENERATED si capture dispo.
