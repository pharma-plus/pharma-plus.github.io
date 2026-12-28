-- ============================================================================
-- 20261223140000_session2_pharmacy_isolation_rls.sql
-- Session 2 — Isolation stricte multi-pharmacies (RLS)
--
-- Tables couvertes : public.users, public.user_sessions, public.audit_logs,
--                    public.roles, public.role_permissions
--
-- Principes :
--   * RLS active sur les cinq tables, politiques DISTINCTES par commande
--     (SELECT / INSERT / UPDATE / DELETE), toutes réservées à `authenticated`.
--   * Aucune sous-requête directe sur public.users/roles dans une politique :
--     la résolution d'identité passe par des fonctions SECURITY DEFINER
--     (search_path = '') détenues par un propriétaire qui contourne RLS
--     (BYPASSRLS/superuser ou propriétaire des tables sans FORCE RLS).
--   * L'identité est résolue comme l'Edge pharma-api : claim `sub` (auth.uid)
--     puis email vérifié du JWT, avec refus en cas d'incohérence
--     (IDENTITY_MISMATCH), de compte non actif, ou de pharmacie non active.
--   * Les colonnes sensibles (is_super_admin, pharmacy_id, role_id, status,
--     password_hash, pin_hash, two_factor_secret, ...) sont protégées par des
--     triggers dédiés (une politique RLS ne peut pas lire NEW/OLD).
--   * Les rôles système globaux (pharmacy_id IS NULL AND is_system = TRUE)
--     restent lisibles par les utilisateurs actifs ; leurs écritures sont
--     réservées au Super Admin.
--   * Suppression ciblée des politiques obsolètes (tenant_isolation,
--     *_pharmacy_isolation*, FOR ALL, ou basées sur app.pharmacy_id).
--   * EXECUTE des fonctions : authenticated uniquement (jamais PUBLIC/anon).
--
-- Prérequis : 20261223120000_saas_foundation.sql (pharmacies.status inclut
--              'archived') et schéma core (database/schema/002_core.sql).
-- NON APPLIQUEE en production à ce stade (staging requis pour les tests réels).
-- ============================================================================

BEGIN;

-- ----------------------------------------------------------------------------
-- 0. Précontrôles bloquants (schéma et privilèges du propriétaire)
-- ----------------------------------------------------------------------------
DO $$
DECLARE
  v_tbl text;
  v_col text;
  v_missing text := '';
  v_owner_ok boolean := true;
  v_force_rls boolean := false;
  v_rolsuper boolean := false;
  v_rolbypassrls boolean := false;
  v_rec record;
BEGIN
  FOREACH v_tbl IN ARRAY ARRAY[
    'users', 'user_sessions', 'audit_logs', 'roles', 'role_permissions'
  ] LOOP
    IF to_regclass(format('public.%I', v_tbl)) IS NULL THEN
      v_missing := v_missing || format(' table=%s', v_tbl);
    END IF;
  END LOOP;

  FOREACH v_col IN ARRAY ARRAY[
    'users.id', 'users.pharmacy_id', 'users.branch_id', 'users.role_id',
    'users.status', 'users.is_super_admin', 'users.email',
    'users.password_hash', 'users.pin_hash', 'users.two_factor_enabled',
    'users.two_factor_secret', 'users.failed_attempts', 'users.locked_until',
    'users.must_change_password',
    'user_sessions.id', 'user_sessions.user_id', 'user_sessions.pharmacy_id',
    'audit_logs.id', 'audit_logs.pharmacy_id', 'audit_logs.user_id',
    'roles.id', 'roles.pharmacy_id', 'roles.code', 'roles.is_system',
    'role_permissions.role_id', 'role_permissions.permission_code'
  ] LOOP
    IF NOT EXISTS (
      SELECT 1
      FROM information_schema.columns c
      WHERE c.table_schema = 'public'
        AND format('%s.%s', c.table_name, c.column_name) = v_col
    ) THEN
      v_missing := v_missing || format(' column=%s', v_col);
    END IF;
  END LOOP;

  IF v_missing <> '' THEN
    RAISE EXCEPTION 'Session2 RLS prérequis manquants:%', v_missing;
  END IF;

  IF to_regprocedure('auth.uid()') IS NULL
     OR to_regprocedure('auth.jwt()') IS NULL THEN
    RAISE EXCEPTION 'Session2 RLS : fonctions auth.uid()/auth.jwt() absentes';
  END IF;

  -- Le propriétaire des fonctions (current_user) sera propriétaire des
  -- fonctions créées ci-dessous : il doit pouvoir contourner RLS.
  SELECT r.rolsuper, r.rolbypassrls
    INTO v_rolsuper, v_rolbypassrls
    FROM pg_roles r
   WHERE r.rolname = current_user;

  FOR v_rec IN
    SELECT c.relname, c.relforcerowsecurity,
           pg_get_userbyid(c.relowner) AS owner
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public'
       AND c.relname IN (
         'users', 'user_sessions', 'audit_logs', 'roles', 'role_permissions'
       )
  LOOP
    IF v_rec.owner <> current_user::text THEN
      v_owner_ok := false;
    END IF;
    IF v_rec.relforcerowsecurity THEN
      v_force_rls := true;
    END IF;
  END LOOP;

  IF NOT (coalesce(v_rolsuper, false) OR coalesce(v_rolbypassrls, false)) THEN
    IF NOT v_owner_ok OR v_force_rls THEN
      RAISE EXCEPTION
        'Session2 RLS : le proprietaire des fonctions (%) doit avoir BYPASSRLS/superuser ou etre proprietaire des 5 tables sans FORCE RLS',
        current_user;
    END IF;
  END IF;
END $$;

-- ----------------------------------------------------------------------------
-- 1. Fonctions d'identité et de périmètre (SECURITY DEFINER, search_path = '')
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.fn_current_app_user_id()
RETURNS uuid
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_sub_text text;
  v_sub uuid;
  v_email text;
  v_email_verified_text text;
  v_email_verified boolean;
  v_by_id public.users%ROWTYPE;
  v_by_email public.users%ROWTYPE;
  v_profile public.users%ROWTYPE;
BEGIN
  -- Identite Auth (source primaire): sub / auth.uid()
  v_sub_text := nullif(pg_catalog.btrim(coalesce(auth.jwt() ->> 'sub', '')), '');
  IF v_sub_text IS NOT NULL
     AND v_sub_text ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
    v_sub := v_sub_text::uuid;
  END IF;
  IF v_sub IS NULL THEN
    v_sub := auth.uid();
  END IF;

  v_email := pg_catalog.lower(
    nullif(pg_catalog.btrim(coalesce(auth.jwt() ->> 'email', '')), '')
  );
  v_email_verified_text := pg_catalog.lower(
    nullif(pg_catalog.btrim(coalesce(auth.jwt() ->> 'email_verified', '')), '')
  );
  v_email_verified := v_email_verified_text IN ('true', 't', '1', 'yes')
    OR nullif(pg_catalog.btrim(coalesce(auth.jwt() ->> 'email_confirmed_at', '')), '') IS NOT NULL;

  IF v_sub IS NOT NULL THEN
    SELECT u.* INTO v_by_id
      FROM public.users u
     WHERE u.id = v_sub
     LIMIT 1;
  END IF;

  -- Fallback email uniquement quand l'email JWT est explicitement verifie.
  IF v_email IS NOT NULL AND v_email_verified THEN
    SELECT u.* INTO v_by_email
      FROM public.users u
     WHERE pg_catalog.lower(u.email::text) = v_email
     LIMIT 1;
  END IF;

  IF v_by_id.id IS NOT NULL
     AND v_by_email.id IS NOT NULL
     AND v_by_id.id <> v_by_email.id THEN
    RETURN NULL; -- incoherence id/email
  END IF;

  IF v_by_id.id IS NOT NULL THEN
    v_profile := v_by_id;
  ELSIF v_by_email.id IS NOT NULL THEN
    v_profile := v_by_email;
  ELSE
    RETURN NULL;
  END IF;

  -- Email du profil doit correspondre au JWT quand un email est present.
  IF v_email IS NOT NULL
     AND pg_catalog.lower(coalesce(v_profile.email::text, '')) <> v_email THEN
    RETURN NULL;
  END IF;

  -- Si resolution par email uniquement, exiger email verifie.
  IF v_by_id.id IS NULL AND v_by_email.id IS NOT NULL AND NOT v_email_verified THEN
    RETURN NULL;
  END IF;

  -- Tout compte non actif (inactive/locked) est refuse.
  IF coalesce(v_profile.status, '') <> 'active' THEN
    RETURN NULL;
  END IF;

  -- Compte non super-admin sans pharmacie active/trial: refus.
  IF v_profile.is_super_admin IS NOT TRUE THEN
    IF v_profile.pharmacy_id IS NULL THEN
      RETURN NULL;
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM public.pharmacies p
       WHERE p.id = v_profile.pharmacy_id
         AND p.status IN ('active', 'trial')
    ) THEN
      RETURN NULL;
    END IF;
  END IF;

  RETURN v_profile.id;
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_current_user_is_super_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT coalesce(
    (
      SELECT u.is_super_admin IS TRUE
        FROM public.users u
       WHERE u.id = public.fn_current_app_user_id()
       LIMIT 1
    ),
    false
  );
$$;

CREATE OR REPLACE FUNCTION public.fn_current_user_pharmacy_id()
RETURNS uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT u.pharmacy_id
    FROM public.users u
    JOIN public.pharmacies p ON p.id = u.pharmacy_id
   WHERE u.id = public.fn_current_app_user_id()
     AND u.pharmacy_id IS NOT NULL
     AND p.status IN ('active', 'trial')
   LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION public.fn_current_user_is_pharmacy_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT CASE
    WHEN public.fn_current_user_is_super_admin() THEN true
    WHEN public.fn_current_user_pharmacy_id() IS NULL THEN false
    ELSE EXISTS (
      SELECT 1
        FROM public.users u
        JOIN public.roles r ON r.id = u.role_id
       WHERE u.id = public.fn_current_app_user_id()
         AND u.pharmacy_id = public.fn_current_user_pharmacy_id()
         AND pg_catalog.lower(r.code) = 'pharmacy_admin'
         AND (
           r.pharmacy_id IS NULL
           OR r.pharmacy_id = public.fn_current_user_pharmacy_id()
         )
    )
  END;
$$;

CREATE OR REPLACE FUNCTION public.fn_role_in_current_scope(p_role_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
      FROM public.roles r
     WHERE r.id = p_role_id
       AND public.fn_current_user_pharmacy_id() IS NOT NULL
       AND (
         (
           r.pharmacy_id IS NOT NULL
           AND r.pharmacy_id = public.fn_current_user_pharmacy_id()
         )
         OR (
           r.pharmacy_id IS NULL
           AND r.is_system IS TRUE
         )
       )
  );
$$;

CREATE OR REPLACE FUNCTION public.fn_role_editable_by_current_user(p_role_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
      FROM public.roles r
     WHERE r.id = p_role_id
       AND public.fn_current_user_pharmacy_id() IS NOT NULL
       AND r.pharmacy_id IS NOT NULL
       AND r.pharmacy_id = public.fn_current_user_pharmacy_id()
       AND r.is_system IS NOT TRUE
  );
$$;

CREATE OR REPLACE FUNCTION public.fn_branch_belongs_to_pharmacy(
  p_branch_id uuid,
  p_pharmacy_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
      FROM public.branches b
     WHERE b.id = p_branch_id
       AND b.pharmacy_id = p_pharmacy_id
  );
$$;

--############################################################################
-- NE PAS UTILISER NEW/OLD DANS UNE POLITIQUE RLS : la protection des champs
-- sensibles est portée par les triggers ci-dessous.
--############################################################################
CREATE OR REPLACE FUNCTION public.fn_guard_users_sensitive_write()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_actor_id uuid;
  v_is_super_admin boolean;
  v_is_pharmacy_admin boolean;
  v_role_pharmacy_id uuid;
  v_role_code text;
BEGIN
  -- Les écritures serveur (Edge service_role, migrations, postgres) passent.
  IF current_user NOT IN ('authenticated', 'anon') THEN
    RETURN NEW;
  END IF;

  v_actor_id := public.fn_current_app_user_id();
  IF v_actor_id IS NULL THEN
    RAISE EXCEPTION 'Session2 RLS : identite applicative absente ou inactive'
      USING ERRCODE = '42501';
  END IF;

  v_is_super_admin := public.fn_current_user_is_super_admin();
  IF v_is_super_admin THEN
    RETURN NEW;
  END IF;

  v_is_pharmacy_admin := public.fn_current_user_is_pharmacy_admin();

  IF TG_OP = 'INSERT' THEN
    IF NOT v_is_pharmacy_admin THEN
      RAISE EXCEPTION 'Session2 RLS : creation utilisateur reservee au pharmacien administrateur'
        USING ERRCODE = '42501';
    END IF;
    IF NEW.is_super_admin IS TRUE THEN
      RAISE EXCEPTION 'Session2 RLS : is_super_admin interdit hors Super Admin'
        USING ERRCODE = '42501';
    END IF;
    IF NEW.pharmacy_id IS DISTINCT FROM public.fn_current_user_pharmacy_id() THEN
      RAISE EXCEPTION 'Session2 RLS : pharmacie cible differente de la pharmacie courante'
        USING ERRCODE = '42501';
    END IF;
    -- Secrets d'authentification: jamais ecrits en direct par un client authentifie.
    IF NEW.password_hash IS NOT NULL
       OR NEW.pin_hash IS NOT NULL
       OR NEW.two_factor_secret IS NOT NULL THEN
      RAISE EXCEPTION 'Session2 RLS : ecriture directe de secret utilisateur interdite'
        USING ERRCODE = '42501';
    END IF;
  ELSE
    IF NEW.id IS DISTINCT FROM OLD.id THEN
      RAISE EXCEPTION 'Session2 RLS : modification de l''identifiant utilisateur interdite'
        USING ERRCODE = '42501';
    END IF;
    IF NEW.is_super_admin IS DISTINCT FROM OLD.is_super_admin THEN
      RAISE EXCEPTION 'Session2 RLS : modification de is_super_admin interdite'
        USING ERRCODE = '42501';
    END IF;
    IF NEW.pharmacy_id IS DISTINCT FROM OLD.pharmacy_id THEN
      RAISE EXCEPTION 'Session2 RLS : modification de pharmacy_id interdite'
        USING ERRCODE = '42501';
    END IF;

    IF v_is_pharmacy_admin THEN
      -- Le pharmacien administrateur ne peut pas modifier un compte hors de
      -- sa pharmacie (RLS l'en empêche aussi) ni un compte Super Admin.
      IF OLD.pharmacy_id IS DISTINCT FROM public.fn_current_user_pharmacy_id()
         OR OLD.is_super_admin IS TRUE THEN
        RAISE EXCEPTION 'Session2 RLS : compte hors périmètre'
          USING ERRCODE = '42501';
      END IF;
      -- Les secrets/identifiants d'authentification restent gérés côté
      -- serveur (Edge service_role) : jamais modifiables en direct.
      IF NEW.password_hash IS DISTINCT FROM OLD.password_hash
         OR NEW.pin_hash IS DISTINCT FROM OLD.pin_hash
         OR NEW.two_factor_enabled IS DISTINCT FROM OLD.two_factor_enabled
         OR NEW.two_factor_secret IS DISTINCT FROM OLD.two_factor_secret
         OR NEW.failed_attempts IS DISTINCT FROM OLD.failed_attempts
         OR NEW.locked_until IS DISTINCT FROM OLD.locked_until
         OR NEW.must_change_password IS DISTINCT FROM OLD.must_change_password
         OR NEW.email IS DISTINCT FROM OLD.email THEN
        RAISE EXCEPTION 'Session2 RLS : modification de champ sensible interdite'
          USING ERRCODE = '42501';
      END IF;
      IF NEW.status IS DISTINCT FROM OLD.status
         AND NEW.status NOT IN ('active', 'inactive', 'locked') THEN
        RAISE EXCEPTION 'Session2 RLS : statut utilisateur invalide'
          USING ERRCODE = '22023';
      END IF;
    ELSE
      -- Utilisateur ordinaire : uniquement son propre profil et uniquement
      -- les champs non sensibles.
      IF OLD.id IS DISTINCT FROM v_actor_id THEN
        RAISE EXCEPTION 'Session2 RLS : modification d''un autre utilisateur interdite'
          USING ERRCODE = '42501';
      END IF;
      IF NEW.role_id IS DISTINCT FROM OLD.role_id
         OR NEW.branch_id IS DISTINCT FROM OLD.branch_id
         OR NEW.status IS DISTINCT FROM OLD.status
         OR NEW.email IS DISTINCT FROM OLD.email
         OR NEW.password_hash IS DISTINCT FROM OLD.password_hash
         OR NEW.pin_hash IS DISTINCT FROM OLD.pin_hash
         OR NEW.two_factor_enabled IS DISTINCT FROM OLD.two_factor_enabled
         OR NEW.two_factor_secret IS DISTINCT FROM OLD.two_factor_secret
         OR NEW.failed_attempts IS DISTINCT FROM OLD.failed_attempts
         OR NEW.locked_until IS DISTINCT FROM OLD.locked_until
         OR NEW.must_change_password IS DISTINCT FROM OLD.must_change_password
         OR NEW.is_super_admin IS DISTINCT FROM OLD.is_super_admin THEN
        RAISE EXCEPTION 'Session2 RLS : modification de champ sensible interdite'
          USING ERRCODE = '42501';
      END IF;
    END IF;
  END IF;

  -- Contr?le branch_id : la succursale doit appartenir ? la m?me pharmacie.
  IF NEW.branch_id IS NOT NULL
     AND (TG_OP = 'INSERT' OR NEW.branch_id IS DISTINCT FROM OLD.branch_id) THEN
    IF NOT EXISTS (
      SELECT 1
        FROM public.branches b
       WHERE b.id = NEW.branch_id
         AND b.pharmacy_id = NEW.pharmacy_id
    ) THEN
      RAISE EXCEPTION 'Session2 RLS : branch_id hors pharmacie cible'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  -- Contrôle du rôle attribué (insertion ou changement de role_id) :
  -- jamais le rôle super_admin, et rôle global système ou de la même pharmacie.
  IF NEW.role_id IS NOT NULL
     AND (TG_OP = 'INSERT' OR NEW.role_id IS DISTINCT FROM OLD.role_id) THEN
    SELECT r.pharmacy_id, r.code
      INTO v_role_pharmacy_id, v_role_code
      FROM public.roles r
     WHERE r.id = NEW.role_id
     LIMIT 1;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Session2 RLS : role_id inconnu'
        USING ERRCODE = '23503';
    END IF;
    IF pg_catalog.lower(v_role_code) = 'super_admin' THEN
      RAISE EXCEPTION 'Session2 RLS : attribution du role super_admin interdite'
        USING ERRCODE = '42501';
    END IF;
    IF v_role_pharmacy_id IS NOT NULL
       AND v_role_pharmacy_id IS DISTINCT FROM NEW.pharmacy_id THEN
      RAISE EXCEPTION 'Session2 RLS : role appartenant a une autre pharmacie'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_guard_user_sessions_write()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_actor_id uuid;
BEGIN
  IF current_user NOT IN ('authenticated', 'anon') THEN
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
  END IF;
  v_actor_id := public.fn_current_app_user_id();
  IF v_actor_id IS NULL THEN
    RAISE EXCEPTION 'Session2 RLS : identite applicative absente ou inactive' USING ERRCODE = '42501';
  END IF;
  IF public.fn_current_user_is_super_admin() THEN
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
  END IF;
  IF TG_OP = 'INSERT' THEN
    RAISE EXCEPTION 'Session2 RLS : creation de session reservee au serveur' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'UPDATE' THEN
    IF OLD.user_id IS DISTINCT FROM v_actor_id AND NOT public.fn_current_user_is_pharmacy_admin() THEN
      RAISE EXCEPTION 'Session2 RLS : modification de session interdite' USING ERRCODE = '42501';
    END IF;
    IF OLD.pharmacy_id IS DISTINCT FROM public.fn_current_user_pharmacy_id() THEN
      RAISE EXCEPTION 'Session2 RLS : session hors perimetre' USING ERRCODE = '42501';
    END IF;
    IF NEW.id IS DISTINCT FROM OLD.id OR NEW.user_id IS DISTINCT FROM OLD.user_id OR NEW.pharmacy_id IS DISTINCT FROM OLD.pharmacy_id
       OR NEW.access_token_hash IS DISTINCT FROM OLD.access_token_hash OR NEW.refresh_token_hash IS DISTINCT FROM OLD.refresh_token_hash
       OR NEW.created_at IS DISTINCT FROM OLD.created_at OR NEW.expires_at IS DISTINCT FROM OLD.expires_at
       OR NEW.ip_address IS DISTINCT FROM OLD.ip_address OR NEW.user_agent IS DISTINCT FROM OLD.user_agent
       OR NEW.device_name IS DISTINCT FROM OLD.device_name OR NEW.device_type IS DISTINCT FROM OLD.device_type THEN
      RAISE EXCEPTION 'Session2 RLS : modification de champ session sensible interdite' USING ERRCODE = '42501';
    END IF;
    IF OLD.revoked_at IS NOT NULL AND NEW.revoked_at IS DISTINCT FROM OLD.revoked_at THEN
      RAISE EXCEPTION 'Session2 RLS : reactivation de session interdite' USING ERRCODE = '42501';
    END IF;
    IF NEW.revoked_at IS DISTINCT FROM OLD.revoked_at AND NOT (OLD.revoked_at IS NULL AND NEW.revoked_at IS NOT NULL) THEN
      RAISE EXCEPTION 'Session2 RLS : transition revoked_at invalide' USING ERRCODE = '42501';
    END IF;
  END IF;
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'Session2 RLS : suppression de session reservee au serveur' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.fn_guard_roles_write()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_actor_id uuid;
  v_is_pharmacy_admin boolean;
  v_code text;
  v_system_codes constant text[] := ARRAY[
    'super_admin', 'pharmacy_admin', 'pharmacist', 'assistant', 'cashier',
    'stock_manager', 'accountant', 'employee', 'trainee', 'doctor'
  ];
BEGIN
  IF current_user NOT IN ('authenticated', 'anon') THEN
    IF TG_OP = 'DELETE' THEN
      RETURN OLD;
    END IF;
    RETURN NEW;
  END IF;

  v_actor_id := public.fn_current_app_user_id();
  IF v_actor_id IS NULL THEN
    RAISE EXCEPTION 'Session2 RLS : identite applicative absente ou inactive'
      USING ERRCODE = '42501';
  END IF;

  IF public.fn_current_user_is_super_admin() THEN
    IF TG_OP = 'DELETE' THEN
      RETURN OLD;
    END IF;
    RETURN NEW;
  END IF;

  v_is_pharmacy_admin := public.fn_current_user_is_pharmacy_admin();
  IF NOT v_is_pharmacy_admin THEN
    RAISE EXCEPTION 'Session2 RLS : ecriture des roles reservee au pharmacien administrateur'
      USING ERRCODE = '42501';
  END IF;

  IF TG_OP = 'DELETE' THEN
    IF OLD.is_system IS TRUE
       OR OLD.pharmacy_id IS DISTINCT FROM public.fn_current_user_pharmacy_id() THEN
      RAISE EXCEPTION 'Session2 RLS : suppression de role systeme ou hors pharmacie interdite'
        USING ERRCODE = '42501';
    END IF;
    RETURN OLD;
  END IF;

  IF TG_OP = 'UPDATE' THEN
    IF NEW.id IS DISTINCT FROM OLD.id THEN
      RAISE EXCEPTION 'Session2 RLS : modification de l''identifiant de role interdite'
        USING ERRCODE = '42501';
    END IF;
    IF OLD.is_system IS TRUE
       OR OLD.pharmacy_id IS DISTINCT FROM public.fn_current_user_pharmacy_id() THEN
      RAISE EXCEPTION 'Session2 RLS : role systeme ou hors pharmacie non modifiable'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  v_code := pg_catalog.lower(coalesce(NEW.code, ''));
  IF NEW.is_system IS TRUE THEN
    RAISE EXCEPTION 'Session2 RLS : creation/modification de role systeme interdite'
      USING ERRCODE = '42501';
  END IF;
  IF v_code = ANY (v_system_codes) THEN
    RAISE EXCEPTION 'Session2 RLS : code de role systeme reserve (%)', v_code
      USING ERRCODE = '42501';
  END IF;
  IF NEW.pharmacy_id IS DISTINCT FROM public.fn_current_user_pharmacy_id() THEN
    RAISE EXCEPTION 'Session2 RLS : role cible hors pharmacie courante'
      USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$$;


CREATE OR REPLACE FUNCTION public.fn_permission_is_delegable(p_permission_code text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.permissions p
     WHERE p.code = p_permission_code
       AND pg_catalog.lower(coalesce(p.module, '')) NOT IN ('superadmin', 'saas', 'platform', 'billing', 'subscription', 'subscriptions')
       AND pg_catalog.lower(p.code) NOT LIKE 'superadmin.%'
       AND pg_catalog.lower(p.code) NOT LIKE 'saas.%'
       AND pg_catalog.lower(p.code) NOT LIKE 'platform.%'
       AND pg_catalog.lower(p.code) NOT LIKE 'billing.%'
       AND pg_catalog.lower(p.code) NOT LIKE 'subscription.%'
  );
$$;

CREATE OR REPLACE FUNCTION public.fn_actor_has_permission(p_permission_code text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT CASE
    WHEN public.fn_current_user_is_super_admin() THEN EXISTS (SELECT 1 FROM public.permissions p WHERE p.code = p_permission_code)
    ELSE EXISTS (
      SELECT 1 FROM public.users u
      JOIN public.role_permissions rp ON rp.role_id = u.role_id
      WHERE u.id = public.fn_current_app_user_id() AND rp.permission_code = p_permission_code
    )
  END;
$$;

CREATE OR REPLACE FUNCTION public.fn_guard_role_permissions_write()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_actor_id uuid;
  v_target_role_id uuid;
  v_target_permission text;
BEGIN
  IF current_user NOT IN ('authenticated', 'anon') THEN
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
  END IF;
  v_actor_id := public.fn_current_app_user_id();
  IF v_actor_id IS NULL THEN
    RAISE EXCEPTION 'Session2 RLS : identite applicative absente ou inactive' USING ERRCODE = '42501';
  END IF;
  IF public.fn_current_user_is_super_admin() THEN
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
  END IF;
  v_target_role_id := CASE WHEN TG_OP = 'DELETE' THEN OLD.role_id ELSE NEW.role_id END;
  v_target_permission := CASE WHEN TG_OP = 'DELETE' THEN OLD.permission_code ELSE NEW.permission_code END;
  IF NOT public.fn_current_user_is_pharmacy_admin() THEN
    RAISE EXCEPTION 'Session2 RLS : gestion des permissions reservee au pharmacien administrateur' USING ERRCODE = '42501';
  END IF;
  IF NOT public.fn_role_editable_by_current_user(v_target_role_id) THEN
    RAISE EXCEPTION 'Session2 RLS : role cible hors perimetre ou systeme' USING ERRCODE = '42501';
  END IF;
  IF NOT public.fn_permission_is_delegable(v_target_permission) THEN
    RAISE EXCEPTION 'Session2 RLS : permission non delegable aux roles pharmacie (%)', v_target_permission USING ERRCODE = '42501';
  END IF;
  IF NOT public.fn_actor_has_permission(v_target_permission) THEN
    RAISE EXCEPTION 'Session2 RLS : permission non detenue par l''acteur (%)', v_target_permission USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$$;

-- ----------------------------------------------------------------------------
-- 2. RLS active + retrait ciblé des politiques obsolètes
-- ----------------------------------------------------------------------------
ALTER TABLE public.users ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.roles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.role_permissions ENABLE ROW LEVEL SECURITY;

DO $$
DECLARE
  r record;
BEGIN
  FOR r IN
    SELECT p.tablename, p.policyname
      FROM pg_policies p
     WHERE p.schemaname = 'public'
       AND p.tablename IN (
         'users', 'user_sessions', 'audit_logs', 'roles', 'role_permissions'
       )
       AND (
         p.policyname LIKE 's2_%'
         OR p.policyname = 'tenant_isolation'
         OR p.policyname LIKE '%_pharmacy_isolation%'
         OR p.cmd = 'ALL'
         OR coalesce(p.qual, '') ILIKE '%app.pharmacy_id%'
         OR coalesce(p.with_check, '') ILIKE '%app.pharmacy_id%'
       )
  LOOP
    EXECUTE format('DROP POLICY %I ON public.%I', r.policyname, r.tablename);
  END LOOP;
END $$;

-- Fonction obsolète du brouillon Session 2 (plus référencée après le drop
-- ciblé ci-dessus). DROP sans CASCADE : échoue si une dépendance subsiste.
DROP FUNCTION IF EXISTS public.fn_role_ids_in_current_pharmacy();

-- ----------------------------------------------------------------------------
-- 3. Politiques public.users
-- ----------------------------------------------------------------------------
CREATE POLICY s2_users_select ON public.users
  FOR SELECT
  TO authenticated
  USING (
    public.fn_current_user_is_super_admin()
    OR (
      public.fn_current_user_pharmacy_id() IS NOT NULL
      AND pharmacy_id = public.fn_current_user_pharmacy_id()
    )
  );

CREATE POLICY s2_users_insert ON public.users
  FOR INSERT
  TO authenticated
  WITH CHECK (
    public.fn_current_user_is_super_admin()
    OR (
      public.fn_current_user_is_pharmacy_admin()
      AND public.fn_current_user_pharmacy_id() IS NOT NULL
      AND pharmacy_id = public.fn_current_user_pharmacy_id()
      AND is_super_admin IS NOT TRUE
    )
  );

CREATE POLICY s2_users_update ON public.users
  FOR UPDATE
  TO authenticated
  USING (
    public.fn_current_user_is_super_admin()
    OR (
      public.fn_current_user_pharmacy_id() IS NOT NULL
      AND pharmacy_id = public.fn_current_user_pharmacy_id()
      AND (
        public.fn_current_user_is_pharmacy_admin()
        OR id = public.fn_current_app_user_id()
      )
    )
  )
  WITH CHECK (
    public.fn_current_user_is_super_admin()
    OR (
      public.fn_current_user_pharmacy_id() IS NOT NULL
      AND pharmacy_id = public.fn_current_user_pharmacy_id()
      AND is_super_admin IS NOT TRUE
      AND (
        public.fn_current_user_is_pharmacy_admin()
        OR id = public.fn_current_app_user_id()
      )
    )
  );

CREATE POLICY s2_users_delete ON public.users
  FOR DELETE
  TO authenticated
  USING (
    public.fn_current_user_is_super_admin()
    OR (
      public.fn_current_user_is_pharmacy_admin()
      AND public.fn_current_user_pharmacy_id() IS NOT NULL
      AND pharmacy_id = public.fn_current_user_pharmacy_id()
      AND id <> public.fn_current_app_user_id()
      AND is_super_admin IS NOT TRUE
    )
  );

-- ----------------------------------------------------------------------------
-- 4. Politiques public.user_sessions
-- ----------------------------------------------------------------------------
CREATE POLICY s2_user_sessions_select ON public.user_sessions
  FOR SELECT
  TO authenticated
  USING (
    public.fn_current_user_is_super_admin()
    OR (
      public.fn_current_user_pharmacy_id() IS NOT NULL
      AND pharmacy_id = public.fn_current_user_pharmacy_id()
      AND (
        public.fn_current_user_is_pharmacy_admin()
        OR user_id = public.fn_current_app_user_id()
      )
    )
  );

CREATE POLICY s2_user_sessions_insert ON public.user_sessions
  FOR INSERT
  TO authenticated
  WITH CHECK (
    public.fn_current_user_is_super_admin()
    OR (
      public.fn_current_user_pharmacy_id() IS NOT NULL
      AND pharmacy_id = public.fn_current_user_pharmacy_id()
      AND (
        public.fn_current_user_is_pharmacy_admin()
        OR user_id = public.fn_current_app_user_id()
      )
    )
  );

CREATE POLICY s2_user_sessions_update ON public.user_sessions
  FOR UPDATE
  TO authenticated
  USING (
    public.fn_current_user_is_super_admin()
    OR (
      public.fn_current_user_pharmacy_id() IS NOT NULL
      AND pharmacy_id = public.fn_current_user_pharmacy_id()
      AND (
        public.fn_current_user_is_pharmacy_admin()
        OR user_id = public.fn_current_app_user_id()
      )
    )
  )
  WITH CHECK (
    public.fn_current_user_is_super_admin()
    OR (
      public.fn_current_user_pharmacy_id() IS NOT NULL
      AND pharmacy_id = public.fn_current_user_pharmacy_id()
      AND (
        public.fn_current_user_is_pharmacy_admin()
        OR user_id = public.fn_current_app_user_id()
      )
    )
  );

CREATE POLICY s2_user_sessions_delete ON public.user_sessions
  FOR DELETE
  TO authenticated
  USING (
    public.fn_current_user_is_super_admin()
    OR (
      public.fn_current_user_pharmacy_id() IS NOT NULL
      AND pharmacy_id = public.fn_current_user_pharmacy_id()
      AND (
        public.fn_current_user_is_pharmacy_admin()
        OR user_id = public.fn_current_app_user_id()
      )
    )
  );

-- ----------------------------------------------------------------------------
-- 5. Politiques public.audit_logs (append-only : SELECT + INSERT seulement)
--    Aucune politique UPDATE/DELETE -> refus par défaut pour authenticated.
-- ----------------------------------------------------------------------------
CREATE POLICY s2_audit_logs_select ON public.audit_logs
  FOR SELECT
  TO authenticated
  USING (
    public.fn_current_user_is_super_admin()
    OR (
      public.fn_current_user_pharmacy_id() IS NOT NULL
      AND pharmacy_id = public.fn_current_user_pharmacy_id()
      AND (
        public.fn_current_user_is_pharmacy_admin()
        OR user_id = public.fn_current_app_user_id()
      )
    )
  );

CREATE POLICY s2_audit_logs_insert ON public.audit_logs
  FOR INSERT
  TO authenticated
  WITH CHECK (
    public.fn_current_user_is_super_admin()
    OR (
      public.fn_current_user_pharmacy_id() IS NOT NULL
      AND pharmacy_id = public.fn_current_user_pharmacy_id()
      AND user_id = public.fn_current_app_user_id()
    )
  );

-- ----------------------------------------------------------------------------
-- 6. Politiques public.roles (rôles globaux système lisibles, écriture
--    réservée au Super Admin / pharmacien administrateur sur sa pharmacie)
-- ----------------------------------------------------------------------------
CREATE POLICY s2_roles_select ON public.roles
  FOR SELECT
  TO authenticated
  USING (
    public.fn_current_user_is_super_admin()
    OR (
      public.fn_current_user_pharmacy_id() IS NOT NULL
      AND (
        pharmacy_id = public.fn_current_user_pharmacy_id()
        OR (pharmacy_id IS NULL AND is_system IS TRUE)
      )
    )
  );

CREATE POLICY s2_roles_insert ON public.roles
  FOR INSERT
  TO authenticated
  WITH CHECK (
    public.fn_current_user_is_super_admin()
    OR (
      public.fn_current_user_is_pharmacy_admin()
      AND public.fn_current_user_pharmacy_id() IS NOT NULL
      AND pharmacy_id = public.fn_current_user_pharmacy_id()
      AND is_system IS NOT TRUE
    )
  );

CREATE POLICY s2_roles_update ON public.roles
  FOR UPDATE
  TO authenticated
  USING (
    public.fn_current_user_is_super_admin()
    OR (
      public.fn_current_user_is_pharmacy_admin()
      AND public.fn_current_user_pharmacy_id() IS NOT NULL
      AND pharmacy_id = public.fn_current_user_pharmacy_id()
      AND is_system IS NOT TRUE
    )
  )
  WITH CHECK (
    public.fn_current_user_is_super_admin()
    OR (
      public.fn_current_user_is_pharmacy_admin()
      AND public.fn_current_user_pharmacy_id() IS NOT NULL
      AND pharmacy_id = public.fn_current_user_pharmacy_id()
      AND is_system IS NOT TRUE
    )
  );

CREATE POLICY s2_roles_delete ON public.roles
  FOR DELETE
  TO authenticated
  USING (
    public.fn_current_user_is_super_admin()
    OR (
      public.fn_current_user_is_pharmacy_admin()
      AND public.fn_current_user_pharmacy_id() IS NOT NULL
      AND pharmacy_id = public.fn_current_user_pharmacy_id()
      AND is_system IS NOT TRUE
    )
  );

-- ----------------------------------------------------------------------------
-- 7. Politiques public.role_permissions
-- ----------------------------------------------------------------------------
CREATE POLICY s2_role_permissions_select ON public.role_permissions
  FOR SELECT
  TO authenticated
  USING (
    public.fn_current_user_is_super_admin()
    OR public.fn_role_in_current_scope(role_id)
  );

CREATE POLICY s2_role_permissions_insert ON public.role_permissions
  FOR INSERT
  TO authenticated
  WITH CHECK (
    public.fn_current_user_is_super_admin()
    OR (
      public.fn_current_user_is_pharmacy_admin()
      AND public.fn_role_editable_by_current_user(role_id)
    )
  );

CREATE POLICY s2_role_permissions_update ON public.role_permissions
  FOR UPDATE
  TO authenticated
  USING (
    public.fn_current_user_is_super_admin()
    OR (
      public.fn_current_user_is_pharmacy_admin()
      AND public.fn_role_editable_by_current_user(role_id)
    )
  )
  WITH CHECK (
    public.fn_current_user_is_super_admin()
    OR (
      public.fn_current_user_is_pharmacy_admin()
      AND public.fn_role_editable_by_current_user(role_id)
    )
  );

CREATE POLICY s2_role_permissions_delete ON public.role_permissions
  FOR DELETE
  TO authenticated
  USING (
    public.fn_current_user_is_super_admin()
    OR (
      public.fn_current_user_is_pharmacy_admin()
      AND public.fn_role_editable_by_current_user(role_id)
    )
  );

-- ----------------------------------------------------------------------------
-- 8. Triggers de protection des champs sensibles / rôles
-- ----------------------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_s2_guard_users_sensitive_write ON public.users;
CREATE TRIGGER trg_s2_guard_users_sensitive_write
  BEFORE INSERT OR UPDATE ON public.users
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_guard_users_sensitive_write();

DROP TRIGGER IF EXISTS trg_s2_guard_user_sessions_write ON public.user_sessions;
CREATE TRIGGER trg_s2_guard_user_sessions_write
  BEFORE INSERT OR UPDATE OR DELETE ON public.user_sessions
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_guard_user_sessions_write();

DROP TRIGGER IF EXISTS trg_s2_guard_role_permissions_write ON public.role_permissions;
CREATE TRIGGER trg_s2_guard_role_permissions_write
  BEFORE INSERT OR UPDATE OR DELETE ON public.role_permissions
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_guard_role_permissions_write();

DROP TRIGGER IF EXISTS trg_s2_guard_roles_write ON public.roles;
CREATE TRIGGER trg_s2_guard_roles_write
  BEFORE INSERT OR UPDATE OR DELETE ON public.roles
  FOR EACH ROW
  EXECUTE FUNCTION public.fn_guard_roles_write();

-- ----------------------------------------------------------------------------
-- 9. Privilèges tables et fonctions (moindre privilège)
-- ----------------------------------------------------------------------------
REVOKE ALL ON TABLE public.users, public.user_sessions, public.audit_logs,
  public.roles, public.role_permissions FROM PUBLIC, anon, authenticated;

-- Journal d'audit strictement append-only pour les utilisateurs applicatifs.
REVOKE UPDATE, DELETE, TRUNCATE ON TABLE public.audit_logs
  FROM authenticated;

-- Privilèges explicites pour authenticated (RLS reste le filtre).
GRANT SELECT (
  id, pharmacy_id, branch_id, role_id, first_name, last_name, email, phone,
  photo_url, status, must_change_password, two_factor_enabled,
  failed_attempts, locked_until, last_login_at, is_super_admin,
  created_at, updated_at, revision
) ON TABLE public.users TO authenticated;
GRANT INSERT (
  id, pharmacy_id, branch_id, role_id, first_name, last_name, email, phone,
  photo_url, status, must_change_password, two_factor_enabled,
  failed_attempts, locked_until, last_login_at, is_super_admin,
  created_at, updated_at, revision
) ON TABLE public.users TO authenticated;
GRANT UPDATE (
  id, pharmacy_id, branch_id, role_id, first_name, last_name, email, phone,
  photo_url, status, must_change_password, two_factor_enabled,
  failed_attempts, locked_until, last_login_at, is_super_admin,
  created_at, updated_at, revision
) ON TABLE public.users TO authenticated;
GRANT DELETE ON TABLE public.users TO authenticated;

GRANT SELECT (
  id, user_id, pharmacy_id, device_name, device_type, ip_address, user_agent,
  created_at, expires_at, revoked_at, last_used_at
) ON TABLE public.user_sessions TO authenticated;
GRANT INSERT (
  id, user_id, pharmacy_id, device_name, device_type, ip_address, user_agent,
  created_at, expires_at, revoked_at, last_used_at
) ON TABLE public.user_sessions TO authenticated;
GRANT UPDATE (
  id, user_id, pharmacy_id, device_name, device_type, ip_address, user_agent,
  created_at, expires_at, revoked_at, last_used_at
) ON TABLE public.user_sessions TO authenticated;
GRANT DELETE ON TABLE public.user_sessions TO authenticated;

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.roles, public.role_permissions TO authenticated;
GRANT SELECT, INSERT ON TABLE public.audit_logs TO authenticated;
REVOKE SELECT (password_hash, pin_hash, two_factor_secret) ON TABLE public.users FROM PUBLIC, anon, authenticated;
REVOKE SELECT (access_token_hash, refresh_token_hash) ON TABLE public.user_sessions FROM PUBLIC, anon, authenticated;

DO $$
DECLARE
  v_seq regclass;
  v_tbl regclass;
BEGIN
  FOR v_tbl IN
    SELECT c.oid::regclass
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public'
       AND c.relname IN (
         'users', 'user_sessions', 'audit_logs', 'roles', 'role_permissions'
       )
  LOOP
    FOR v_seq IN
      SELECT s.oid::regclass
        FROM pg_depend d
        JOIN pg_class s ON s.oid = d.objid
       WHERE d.refobjid = v_tbl
         AND d.deptype IN ('a', 'i')
         AND s.relkind = 'S'
    LOOP
      EXECUTE format('REVOKE ALL ON SEQUENCE %s FROM PUBLIC, anon, authenticated', v_seq);
      EXECUTE format('GRANT USAGE, SELECT ON SEQUENCE %s TO authenticated', v_seq);
      IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
        EXECUTE format('GRANT USAGE, SELECT, UPDATE ON SEQUENCE %s TO service_role', v_seq);
      END IF;
    END LOOP;
  END LOOP;
END $$;

-- Le serveur Edge (service_role) doit conserver ses accès malgré le REVOKE
-- PUBLIC/anon : la RLS ne s'applique pas à service_role (BYPASSRLS).
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
    GRANT ALL PRIVILEGES ON TABLE
      public.users, public.user_sessions, public.audit_logs,
      public.roles, public.role_permissions
      TO service_role;
    IF to_regclass('public.audit_logs_id_seq') IS NOT NULL THEN
      GRANT USAGE, SELECT ON SEQUENCE public.audit_logs_id_seq
        TO service_role;
    END IF;
  END IF;
END $$;

REVOKE ALL ON FUNCTION public.fn_current_app_user_id() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fn_current_user_is_super_admin() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fn_current_user_pharmacy_id() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fn_current_user_is_pharmacy_admin() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fn_role_in_current_scope(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fn_role_editable_by_current_user(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fn_branch_belongs_to_pharmacy(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fn_permission_is_delegable(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fn_actor_has_permission(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.fn_guard_users_sensitive_write() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fn_guard_user_sessions_write() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fn_guard_roles_write() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fn_guard_role_permissions_write() FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.fn_current_app_user_id() TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_current_user_is_super_admin() TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_current_user_pharmacy_id() TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_current_user_is_pharmacy_admin() TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_role_in_current_scope(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_role_editable_by_current_user(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_branch_belongs_to_pharmacy(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_permission_is_delegable(text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_actor_has_permission(text) TO authenticated;

COMMIT;

-- ============================================================================
-- VÉRIFICATION RAPIDE (lecture seule)
-- ============================================================================
SELECT schemaname, tablename, policyname, roles, cmd
  FROM pg_policies
 WHERE schemaname = 'public'
   AND tablename IN (
     'users', 'user_sessions', 'audit_logs', 'roles', 'role_permissions'
   )
 ORDER BY tablename, policyname;
