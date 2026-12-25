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
DO $$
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
END $$;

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
DO $$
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
END $$;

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
AS $$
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
$$;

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
AS $$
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
END $$;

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
AS $$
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
$$;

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
