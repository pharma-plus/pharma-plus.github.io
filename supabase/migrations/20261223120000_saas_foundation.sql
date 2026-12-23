-- ============================================================================
-- 20261223120000_saas_foundation.sql
-- Super Admin SaaS — Fondation (Mission Session 1, étape 1 : architecture et
-- sécurité).
--
-- Création :
--   * public.saas_plans                     — offres configurables
--                                             (STANDARD / SILVER / GOLD)
--   * public.subscription_requests          — demandes de souscription publiques
--                                             (numéro de dossier unique SUB-AAAA-NNNNN)
--   * public.subscription_request_events    — historique des décisions/évenements
--                                             d'une demande (append-only)
--   * public.subscription_request_documents — métadonnées des documents privés
--   * public.saas_payments                  — historique des paiements SaaS
--                                             (preuve réelle obligatoire pour 'paid')
--   * bucket storage 'saas-documents'       — espace privé (10 Mo, formats
--                                             image/jpeg, image/png, application/pdf)
--   * séquence saas_dossier_seq + RPC fn_next_saas_dossier_number()
--                                             (SECURITY DEFINER, service_role seul)
--
-- Extensions de cycle de vie :
--   * pharmacies.status  += 'archived'      (archivage restaurable, distinct de
--                                            'suspended' et 'deleted')
--   * licenses.type      += 'silver','gold' (+ licenses.renewed_at — déjà écrit
--     par l'Edge en prod, absent du DDL — et licenses.subscription_request_id)
--
-- Sécurité :
--   * toutes les nouvelles tables ont RLS ACTIVÉ et AUCUNE policy pour
--     anon/authenticated (déni par défaut) ; accès via la fonction Edge
--     (service_role) uniquement ;
--   * ACL explicites : REVOKE PUBLIC/anon/authenticated, GRANT service_role ;
--   * RPC de numérotation réservée à service_role ;
--   * bucket privé sans policy publique.
--
-- Tarifs : le seed reprend EXCLUSIVEMENT les tarifs commerciaux existants
-- (backend/src/modules/superadmin/service.js : BASIC 499/4990 MAD,
-- GOLD 1299/12990 MAD). Aucun tarif inventé : l'offre SILVER est créée avec
-- prix NULL et is_public=false ; le tarif est fixé par le Super Admin
-- (interface configurable) avant tout affichage public.
--
-- Migration défensive et idempotente (IF NOT EXISTS, remplacement dynamique
-- des CHECK constraints pour résister aux dérives de nommage en prod).
-- ============================================================================

BEGIN;

-- ----------------------------------------------------------------------------
-- 1. Offres configurables (tarifs, fonctionnalités, limites éditables depuis
--    le Super Admin — aucun tarif codé en dur dans le code applicatif)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.saas_plans (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  code          text NOT NULL UNIQUE,
  name          text NOT NULL,
  description   text,
  price_monthly numeric(12,2) CHECK (price_monthly IS NULL OR price_monthly >= 0),
  price_annual  numeric(12,2) CHECK (price_annual  IS NULL OR price_annual  >= 0),
  currency      text NOT NULL DEFAULT 'MAD',
  max_users     integer CHECK (max_users   IS NULL OR max_users   > 0),
  max_branches  integer CHECK (max_branches IS NULL OR max_branches > 0),
  features      jsonb NOT NULL DEFAULT '[]'::jsonb,
  limits        jsonb NOT NULL DEFAULT '{}'::jsonb,
  conditions    text,
  is_active     boolean NOT NULL DEFAULT true,
  is_public     boolean NOT NULL DEFAULT false,
  sort_order    integer NOT NULL DEFAULT 0,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.saas_plans ENABLE ROW LEVEL SECURITY;

-- ----------------------------------------------------------------------------
-- 2. Demandes de souscription publiques (dossiers)
--    RÈGLE ABSOLUE : une demande approuvée ne crée PAS automatiquement un
--    compte actif — la création de compte est une opération distincte et
--    manuelle du Super Admin (tracée dans subscription_request_events).
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.subscription_requests (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  dossier_number  text NOT NULL UNIQUE,
  status          text NOT NULL DEFAULT 'pending'
                  CHECK (status IN ('pending','corrections_requested','approved','rejected')),
  admin_info      jsonb NOT NULL DEFAULT '{}'::jsonb,
  pharmacy_info   jsonb NOT NULL DEFAULT '{}'::jsonb,
  plan_id         uuid REFERENCES public.saas_plans(id),
  billing_cycle   text CHECK (billing_cycle IS NULL OR billing_cycle IN ('monthly','annual')),
  decision_reason text,
  reviewed_by     uuid REFERENCES public.users(id) ON DELETE SET NULL,
  reviewed_at     timestamptz,
  pharmacy_id     uuid REFERENCES public.pharmacies(id) ON DELETE SET NULL,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_saas_requests_status
  ON public.subscription_requests(status, created_at DESC);
ALTER TABLE public.subscription_requests ENABLE ROW LEVEL SECURITY;

-- ----------------------------------------------------------------------------
-- 3. Événements d'une demande (append-only, historique des décisions)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.subscription_request_events (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  request_id    uuid NOT NULL REFERENCES public.subscription_requests(id) ON DELETE CASCADE,
  event         text NOT NULL CHECK (event IN
                ('submitted','viewed','corrections_requested','approved','rejected','account_created','note')),
  old_status    text,
  new_status    text,
  actor_user_id uuid,
  actor_label   text,
  comment       text,
  created_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_saas_events_request
  ON public.subscription_request_events(request_id, created_at);
ALTER TABLE public.subscription_request_events ENABLE ROW LEVEL SECURITY;

-- ----------------------------------------------------------------------------
-- 4. Documents justificatifs d'une demande (métadonnées ; les fichiers
--    vivent dans le bucket privé 'saas-documents')
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.subscription_request_documents (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  request_id      uuid NOT NULL REFERENCES public.subscription_requests(id) ON DELETE CASCADE,
  doc_type        text NOT NULL CHECK (doc_type IN ('id_proof','authorization','other')),
  storage_bucket  text NOT NULL DEFAULT 'saas-documents',
  storage_path    text NOT NULL,
  file_name       text NOT NULL,
  mime_type       text,
  size_bytes      integer CHECK (size_bytes IS NULL OR size_bytes >= 0),
  checksum_sha256 text,
  status          text NOT NULL DEFAULT 'pending'
                  CHECK (status IN ('pending','validated','rejected')),
  uploaded_at     timestamptz NOT NULL DEFAULT now(),
  validated_by    uuid REFERENCES public.users(id) ON DELETE SET NULL,
  validated_at    timestamptz
);
CREATE INDEX IF NOT EXISTS idx_saas_docs_request
  ON public.subscription_request_documents(request_id);
ALTER TABLE public.subscription_request_documents ENABLE ROW LEVEL SECURITY;

-- ----------------------------------------------------------------------------
-- 5. Historique des paiements SaaS
--    Aucun paiement fictif : le statut 'paid' exige une reference de preuve
--    réelle (contrainte ci-dessous). Encaissement enregistré uniquement par
--    le Super Admin avec justificatif.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.saas_payments (
  id                      uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  pharmacy_id             uuid REFERENCES public.pharmacies(id) ON DELETE SET NULL,
  subscription_request_id uuid REFERENCES public.subscription_requests(id) ON DELETE SET NULL,
  license_id              uuid REFERENCES public.licenses(id) ON DELETE SET NULL,
  plan_id                 uuid REFERENCES public.saas_plans(id),
  amount                  numeric(12,2) NOT NULL CHECK (amount >= 0),
  currency                text NOT NULL DEFAULT 'MAD',
  method                  text NOT NULL DEFAULT 'other'
                          CHECK (method IN ('cash','bank_transfer','card','cheque','mobile_money','other')),
  status                  text NOT NULL DEFAULT 'pending'
                          CHECK (status IN ('pending','paid','failed','refunded','waived')),
  paid_at                 timestamptz,
  payment_reference       text,
  notes                   text,
  recorded_by             uuid REFERENCES public.users(id) ON DELETE SET NULL,
  created_at              timestamptz NOT NULL DEFAULT now(),
  updated_at              timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT saas_paid_requires_reference CHECK (
    status <> 'paid'
    OR (payment_reference IS NOT NULL AND length(trim(payment_reference)) > 0)
  )
);
CREATE INDEX IF NOT EXISTS idx_saas_payments_pharmacy
  ON public.saas_payments(pharmacy_id, created_at DESC);
ALTER TABLE public.saas_payments ENABLE ROW LEVEL SECURITY;

-- ----------------------------------------------------------------------------
-- 6. Bucket privé des documents de souscription
--    Contrôles au niveau Storage : taille max 10 Mo, liste blanche de formats.
--    Aucune policy anon/authenticated => déni par défaut ; téléchargements via
--    URLs signées générées par l'Edge pour le Super Admin uniquement.
-- ----------------------------------------------------------------------------
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('saas-documents', 'saas-documents', false, 10485760,
        ARRAY['image/jpeg','image/png','application/pdf'])
ON CONFLICT (id) DO NOTHING;

-- ----------------------------------------------------------------------------
-- 7. Numérotation unique des dossiers (RPC SECURITY DEFINER, service_role seul)
-- ----------------------------------------------------------------------------
CREATE SEQUENCE IF NOT EXISTS public.saas_dossier_seq START 1;

CREATE OR REPLACE FUNCTION public.fn_next_saas_dossier_number()
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  RETURN 'SUB-'
    || to_char((now() AT TIME ZONE 'Africa/Casablanca'), 'YYYY')
    || '-'
    || lpad(nextval('public.saas_dossier_seq')::text, 5, '0');
END;
$$;

REVOKE ALL ON FUNCTION public.fn_next_saas_dossier_number()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.fn_next_saas_dossier_number() TO service_role;

-- ----------------------------------------------------------------------------
-- 8. Cycle de vie pharmacie : status += 'archived'
--    (suspended = bloque l'accès sans supprimer ; archived = inactif mais
--    restaurable ; deleted = distinct, protégé et audité)
--    Remplacement dynamique de la contrainte (robuste aux dérives de nommage).
-- ----------------------------------------------------------------------------
DO $$
DECLARE
  v_attnum integer;
  c        record;
BEGIN
  SELECT attnum INTO v_attnum
    FROM pg_attribute
   WHERE attrelid = 'public.pharmacies'::regclass
     AND attname = 'status' AND NOT attisdropped;
  IF v_attnum IS NULL THEN
    RETURN;
  END IF;
  FOR c IN
    SELECT conname FROM pg_constraint
     WHERE conrelid = 'public.pharmacies'::regclass
       AND contype = 'c' AND conkey = ARRAY[v_attnum]
  LOOP
    EXECUTE format('ALTER TABLE public.pharmacies DROP CONSTRAINT %I', c.conname);
  END LOOP;
  ALTER TABLE public.pharmacies
    ADD CONSTRAINT pharmacies_status_check
    CHECK (status IN ('trial','active','suspended','archived','deleted'));
END $$;

-- ----------------------------------------------------------------------------
-- 9. Licences : types += 'silver','gold' + colonnes manquantes
--    (renewed_at : déjà écrit par l'Edge /licenses/{id}/renew en prod ;
--     subscription_request_id : traçabilité demande -> licence)
-- ----------------------------------------------------------------------------
ALTER TABLE public.licenses ADD COLUMN IF NOT EXISTS renewed_at timestamptz;
ALTER TABLE public.licenses ADD COLUMN IF NOT EXISTS subscription_request_id uuid
  REFERENCES public.subscription_requests(id) ON DELETE SET NULL;

DO $$
DECLARE
  v_attnum integer;
  c        record;
BEGIN
  SELECT attnum INTO v_attnum
    FROM pg_attribute
   WHERE attrelid = 'public.licenses'::regclass
     AND attname = 'type' AND NOT attisdropped;
  IF v_attnum IS NULL THEN
    RETURN;
  END IF;
  FOR c IN
    SELECT conname FROM pg_constraint
     WHERE conrelid = 'public.licenses'::regclass
       AND contype = 'c' AND conkey = ARRAY[v_attnum]
  LOOP
    EXECUTE format('ALTER TABLE public.licenses DROP CONSTRAINT %I', c.conname);
  END LOOP;
  ALTER TABLE public.licenses
    ADD CONSTRAINT licenses_type_check
    CHECK (type IN ('trial','standard','professional','enterprise','silver','gold'));
END $$;

-- ----------------------------------------------------------------------------
-- 10. Seed — tarifs commerciaux EXISTANTS uniquement (rien d'inventé) :
--     STANDARD = tarif BASIC   (499 MAD/mois, 4990 MAD/an, 3 utilisateurs,
--                               1 succursale, fonctionnalités limitées)
--     GOLD     = tarif GOLD    (1299 MAD/mois, 12990 MAD/an, 20 utilisateurs,
--                               10 succursales, offre complète)
--     SILVER   = tarif à fixer par le Super Admin (NULL, is_public=false :
--                non affichée publiquement tant que le tarif n'est pas configuré)
INSERT INTO public.saas_plans
  (code, name, description, price_monthly, price_annual, currency,
   max_users, max_branches, features, limits, conditions, is_active, is_public, sort_order)
VALUES
  ('standard', 'STANDARD', 'Offre d''entrée pour officine indépendante',
   499, 4990, 'MAD', 3, 1,
   '["catalog:view","sales:view","sales:create","stock:view","customers:view","reports:view","settings:view"]'::jsonb,
   '{"locked":["stock:create","stock:edit","purchases:create","purchases:edit","employees:create","employees:edit","users:create","users:edit","catalog:create","catalog:edit","whatsapp:send","chatbot:send","ai:use","reports:export","multi_branch"]}'::jsonb,
   'Tarif annuel : 2 mois offerts. Renouvellement annuel.',
   true, true, 1),
  ('silver', 'SILVER', 'Offre intermédiaire — tarif à configurer par le Super Admin',
   NULL, NULL, 'MAD', NULL, NULL,
   '[]'::jsonb, '{}'::jsonb, NULL,
   true, false, 2),
  ('gold', 'GOLD', 'Offre complète pour groupe et grande officine',
   1299, 12990, 'MAD', 20, 10,
   '["catalog:view","catalog:create","catalog:edit","sales:view","sales:create","sales:edit","stock:view","stock:create","stock:edit","customers:view","customers:create","customers:edit","purchases:view","purchases:create","purchases:edit","suppliers:view","suppliers:create","suppliers:edit","employees:view","employees:create","employees:edit","users:view","users:create","users:edit","reports:view","reports:export","settings:view","settings:edit","whatsapp:view","whatsapp:send","chatbot:view","chatbot:send","ai:use","multi_branch"]'::jsonb,
   '{}'::jsonb,
   'Tarif annuel : 2 mois offerts. Renouvellement annuel.',
   true, true, 3)
ON CONFLICT (code) DO NOTHING;

-- ----------------------------------------------------------------------------
-- 11. Triggers updated_at (réutilisation de update_updated_at_column()
--     créée par la migration 20261027000000_superadmin_crm_tables.sql)
-- ----------------------------------------------------------------------------
DO $$
BEGIN
  IF to_regprocedure('public.update_updated_at_column()') IS NOT NULL THEN
    EXECUTE $trg$
      DROP TRIGGER IF EXISTS trg_saas_plans_updated ON public.saas_plans;
      CREATE TRIGGER trg_saas_plans_updated BEFORE UPDATE ON public.saas_plans
      FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();
      DROP TRIGGER IF EXISTS trg_saas_requests_updated ON public.subscription_requests;
      CREATE TRIGGER trg_saas_requests_updated BEFORE UPDATE ON public.subscription_requests
      FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();
      DROP TRIGGER IF EXISTS trg_saas_payments_updated ON public.saas_payments;
      CREATE TRIGGER trg_saas_payments_updated BEFORE UPDATE ON public.saas_payments
      FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();
    $trg$;
  END IF;
END $$;

-- ----------------------------------------------------------------------------
-- 12. ACL explicites : nouvelles tables réservées à service_role
-- ----------------------------------------------------------------------------
REVOKE ALL ON TABLE public.saas_plans, public.subscription_requests,
  public.subscription_request_events, public.subscription_request_documents,
  public.saas_payments FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.saas_plans, public.subscription_requests,
  public.subscription_request_events, public.subscription_request_documents,
  public.saas_payments TO service_role;

COMMIT;