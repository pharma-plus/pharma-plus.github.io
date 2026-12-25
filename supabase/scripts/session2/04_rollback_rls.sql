-- ============================================================================
-- SESSION 2 — ROLLBACK CIBLÉ DE LA MIGRATION RLS
-- ============================================================================
-- Retire UNIQUEMENT les objets créés par :
--   supabase/migrations/20261223140000_session2_pharmacy_isolation_rls.sql
--   (politiques s2_*, triggers trg_s2_*, fonctions fn_* Session 2).
--
-- NE DÉSACTIVE PAS RLS : les cinq tables restent sous RLS active, sans
-- politique Session 2 => déni par défaut pour anon/authenticated (aucune
-- réouverture de l'ancien modèle `tenant_isolation` vulnérable).
-- Aucun DROP CASCADE, aucune donnée supprimée.
--
-- Les politiques historiques supprimées par la migration (tenant_isolation,
-- *_pharmacy_isolation*, FOR ALL) ne sont PAS restaurées automatiquement :
-- les restaurer exigerait une décision explicite et le snapshot de sauvegarde
-- session2-backups/rls-20261224-112526.
-- Les durcissements de privilèges (anon révoqué, audit_logs append-only)
-- restent en place volontairement.
-- ============================================================================

BEGIN;

-- 1. Triggers Session 2
DROP TRIGGER IF EXISTS trg_s2_guard_users_sensitive_write ON public.users;
DROP TRIGGER IF EXISTS trg_s2_guard_user_sessions_write ON public.user_sessions;
DROP TRIGGER IF EXISTS trg_s2_guard_roles_write ON public.roles;
DROP TRIGGER IF EXISTS trg_s2_guard_role_permissions_write ON public.role_permissions;

-- 2. Politiques Session 2 (liste nominative, sans CASCADE)
DROP POLICY IF EXISTS s2_users_select ON public.users;
DROP POLICY IF EXISTS s2_users_insert ON public.users;
DROP POLICY IF EXISTS s2_users_update ON public.users;
DROP POLICY IF EXISTS s2_users_delete ON public.users;

DROP POLICY IF EXISTS s2_user_sessions_select ON public.user_sessions;
DROP POLICY IF EXISTS s2_user_sessions_insert ON public.user_sessions;
DROP POLICY IF EXISTS s2_user_sessions_update ON public.user_sessions;
DROP POLICY IF EXISTS s2_user_sessions_delete ON public.user_sessions;

DROP POLICY IF EXISTS s2_audit_logs_select ON public.audit_logs;
DROP POLICY IF EXISTS s2_audit_logs_insert ON public.audit_logs;

DROP POLICY IF EXISTS s2_roles_select ON public.roles;
DROP POLICY IF EXISTS s2_roles_insert ON public.roles;
DROP POLICY IF EXISTS s2_roles_update ON public.roles;
DROP POLICY IF EXISTS s2_roles_delete ON public.roles;

DROP POLICY IF EXISTS s2_role_permissions_select ON public.role_permissions;
DROP POLICY IF EXISTS s2_role_permissions_insert ON public.role_permissions;
DROP POLICY IF EXISTS s2_role_permissions_update ON public.role_permissions;
DROP POLICY IF EXISTS s2_role_permissions_delete ON public.role_permissions;

-- 3. Fonctions Session 2 (signatures exactes, sans CASCADE)
DROP FUNCTION IF EXISTS public.fn_guard_role_permissions_write();
DROP FUNCTION IF EXISTS public.fn_guard_user_sessions_write();
DROP FUNCTION IF EXISTS public.fn_guard_users_sensitive_write();
DROP FUNCTION IF EXISTS public.fn_guard_roles_write();
DROP FUNCTION IF EXISTS public.fn_actor_has_permission(text);
DROP FUNCTION IF EXISTS public.fn_permission_is_delegable(text);
DROP FUNCTION IF EXISTS public.fn_branch_belongs_to_pharmacy(uuid, uuid);
DROP FUNCTION IF EXISTS public.fn_role_editable_by_current_user(uuid);
DROP FUNCTION IF EXISTS public.fn_role_in_current_scope(uuid);
DROP FUNCTION IF EXISTS public.fn_current_user_is_pharmacy_admin();
DROP FUNCTION IF EXISTS public.fn_current_user_pharmacy_id();
DROP FUNCTION IF EXISTS public.fn_current_user_is_super_admin();
DROP FUNCTION IF EXISTS public.fn_current_app_user_id();

-- 4. RLS reste active (déni par défaut, aucune réouverture)
ALTER TABLE public.users ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.roles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.role_permissions ENABLE ROW LEVEL SECURITY;

COMMIT;

-- ============================================================================
-- VÉRIFICATION POST-ROLLBACK
-- ============================================================================
SELECT
    c.relname AS table_name,
    c.relrowsecurity AS rls_enabled,
    c.relforcerowsecurity AS force_rls
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public'
  AND c.relname IN (
    'users', 'user_sessions', 'audit_logs', 'roles', 'role_permissions'
  )
ORDER BY c.relname;

SELECT tablename, policyname, cmd
FROM pg_policies
WHERE schemaname = 'public'
  AND tablename IN (
    'users', 'user_sessions', 'audit_logs', 'roles', 'role_permissions'
  )
ORDER BY tablename, policyname;
