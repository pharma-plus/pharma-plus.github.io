-- ============================================================================
-- SESSION 2 ? RESTAURATION EXACTE (depuis snapshot baseline schema 001+002)
-- ============================================================================
-- Objet: restaurer l'etat PRE-MIGRATION des 5 tables Session 2 apres application
-- de 20261223140000_session2_pharmacy_isolation_rls.sql.
--
-- SOURCE SNAPSHOT (capture locale isolee, schema 001_extensions + 002_core):
--   users:          RLS=on FORCE=off owner=postgres | policy tenant_isolation ALL PUBLIC USING/WITH CHECK (pharmacy_id = current_setting('app.pharmacy_id',true)::uuid)
--   user_sessions:  RLS=on FORCE=off owner=postgres | policy tenant_isolation ALL PUBLIC USING/WITH CHECK (pharmacy_id = current_setting('app.pharmacy_id',true)::uuid)
--   audit_logs:     RLS=off FORCE=off owner=postgres | no policies
--   roles:          RLS=off FORCE=off owner=postgres | no policies
--   role_permissions: RLS=off FORCE=off owner=postgres | no policies
--   No S2 functions/triggers. No explicit anon/authenticated/service_role grants.
--
-- AVERTISSEMENT CIBLE REELLE (staging/prod): executer snapshot_session2_rls.sql
-- AVANT migration sur la cible reelle et adapter ce script aux policies/ACL/fonctions
-- reellement capturees. Ne jamais desactiver RLS.
-- ============================================================================
BEGIN;

-- 1) Supprimer policies s2_*
DO $$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT policyname, tablename
    FROM pg_policies
    WHERE schemaname='public'
      AND tablename IN ('users','user_sessions','audit_logs','roles','role_permissions')
      AND policyname LIKE 's2_%'
  LOOP
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', r.policyname, r.tablename);
  END LOOP;
END $$;

-- 2) Supprimer triggers s2
DROP TRIGGER IF EXISTS trg_s2_guard_users_sensitive_write ON public.users;
DROP TRIGGER IF EXISTS trg_s2_guard_user_sessions_write ON public.user_sessions;
DROP TRIGGER IF EXISTS trg_s2_guard_roles_write ON public.roles;
DROP TRIGGER IF EXISTS trg_s2_guard_role_permissions_write ON public.role_permissions;

-- 3) Retirer grants ajoutes par migration
REVOKE ALL PRIVILEGES ON TABLE public.users, public.user_sessions, public.audit_logs, public.roles, public.role_permissions FROM anon, authenticated;
DO $$
DECLARE v_seq regclass; v_tbl regclass;
BEGIN
  FOR v_tbl IN
    SELECT c.oid::regclass FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='public' AND c.relname IN ('users','user_sessions','audit_logs','roles','role_permissions')
  LOOP
    FOR v_seq IN
      SELECT s.oid::regclass FROM pg_depend d JOIN pg_class s ON s.oid=d.objid
      WHERE d.refobjid=v_tbl AND d.deptype IN ('a','i') AND s.relkind='S'
    LOOP
      EXECUTE format('REVOKE ALL PRIVILEGES ON SEQUENCE %s FROM anon, authenticated', v_seq);
    END LOOP;
  END LOOP;
END $$;

-- 4) Supprimer fonctions s2 (apres retrait dependances)
DROP FUNCTION IF EXISTS public.fn_guard_role_permissions_write();
DROP FUNCTION IF EXISTS public.fn_guard_user_sessions_write();
DROP FUNCTION IF EXISTS public.fn_guard_roles_write();
DROP FUNCTION IF EXISTS public.fn_guard_users_sensitive_write();
DROP FUNCTION IF EXISTS public.fn_actor_has_permission(text);
DROP FUNCTION IF EXISTS public.fn_permission_is_delegable(text);
DROP FUNCTION IF EXISTS public.fn_branch_belongs_to_pharmacy(uuid, uuid);
DROP FUNCTION IF EXISTS public.fn_role_editable_by_current_user(uuid);
DROP FUNCTION IF EXISTS public.fn_role_in_current_scope(uuid);
DROP FUNCTION IF EXISTS public.fn_current_user_is_pharmacy_admin();
DROP FUNCTION IF EXISTS public.fn_current_user_pharmacy_id();
DROP FUNCTION IF EXISTS public.fn_current_user_is_super_admin();
DROP FUNCTION IF EXISTS public.fn_current_app_user_id();

-- 5) Restaurer etat RLS baseline (snapshot)
ALTER TABLE public.users ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.users NO FORCE ROW LEVEL SECURITY;
ALTER TABLE public.user_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_sessions NO FORCE ROW LEVEL SECURITY;
ALTER TABLE public.audit_logs DISABLE ROW LEVEL SECURITY;
ALTER TABLE public.audit_logs NO FORCE ROW LEVEL SECURITY;
ALTER TABLE public.roles DISABLE ROW LEVEL SECURITY;
ALTER TABLE public.roles NO FORCE ROW LEVEL SECURITY;
ALTER TABLE public.role_permissions DISABLE ROW LEVEL SECURITY;
ALTER TABLE public.role_permissions NO FORCE ROW LEVEL SECURITY;

-- 6) Recr?er policies baseline (snapshot)
DROP POLICY IF EXISTS tenant_isolation ON public.users;
CREATE POLICY tenant_isolation ON public.users
  FOR ALL TO public
  USING (pharmacy_id = (current_setting('app.pharmacy_id'::text, true))::uuid)
  WITH CHECK (pharmacy_id = (current_setting('app.pharmacy_id'::text, true))::uuid);

DROP POLICY IF EXISTS tenant_isolation ON public.user_sessions;
CREATE POLICY tenant_isolation ON public.user_sessions
  FOR ALL TO public
  USING (pharmacy_id = (current_setting('app.pharmacy_id'::text, true))::uuid)
  WITH CHECK (pharmacy_id = (current_setting('app.pharmacy_id'::text, true))::uuid);

COMMIT;

-- Verification post-restauration (a comparer au snapshot pre-migration)
SELECT relname, relrowsecurity, relforcerowsecurity
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname='public' AND c.relname IN ('users','user_sessions','audit_logs','roles','role_permissions')
ORDER BY 1;
SELECT tablename, policyname, cmd, roles
FROM pg_policies WHERE schemaname='public'
  AND tablename IN ('users','user_sessions','audit_logs','roles','role_permissions')
ORDER BY 1,2;
