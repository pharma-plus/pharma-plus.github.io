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

-- Les policies des deux tables référencent fn_catalog_image_pharmacy_id() :
-- les tables (et leurs policies) doivent être supprimées AVANT la fonction.
DROP TABLE IF EXISTS public.catalog_image_runs;
DROP TABLE IF EXISTS public.catalog_image_history;

DROP FUNCTION IF EXISTS public.fn_catalog_image_pharmacy_id();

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
