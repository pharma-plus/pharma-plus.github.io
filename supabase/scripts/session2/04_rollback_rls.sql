-- ============================================================================
-- SESSION 2 — ROLLBACK RLS
-- Restaure l'état précédent des politiques RLS sur les cinq tables.
-- NE DÉSACTIVE PAS AVEUGLEMENT RLS.
-- Ne supprime pas de données.
-- Ne utilise PAS DROP CASCADE.
-- ============================================================================

BEGIN;

-- ----------------------------------------------------------------------------
-- 1. Supprimer les politiques de la migration 20261223140000
-- ============================================================================

-- public.users : supprimer les 5 politiques créées par la migration
DO $$
BEGIN
    -- Les politiques suivantes ont été créées par la migration.
    -- On les supprime uniquement si elles existent.
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'users'
          AND policyname = 'users_pharmacy_isolation_select'
    ) THEN
        DROP POLICY "users_pharmacy_isolation_select" ON public.users;
    END IF;
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'users'
          AND policyname = 'users_pharmacy_isolation_insert'
    ) THEN
        DROP POLICY "users_pharmacy_isolation_insert" ON public.users;
    END IF;
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'users'
          AND policyname = 'users_pharmacy_isolation_update'
    ) THEN
        DROP POLICY "users_pharmacy_isolation_update" ON public.users;
    END IF;
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'users'
          AND policyname = 'users_pharmacy_isolation_delete'
    ) THEN
        DROP POLICY "users_pharmacy_isolation_delete" ON public.users;
    END IF;
END $$;

-- public.user_sessions : supprimer les 5 politiques
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'user_sessions'
          AND policyname = 'user_sessions_pharmacy_isolation_select'
    ) THEN
        DROP POLICY "user_sessions_pharmacy_isolation_select" ON public.user_sessions;
    END IF;
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'user_sessions'
          AND policyname = 'user_sessions_pharmacy_isolation_insert'
    ) THEN
        DROP POLICY "user_sessions_pharmacy_isolation_insert" ON public.user_sessions;
    END IF;
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'user_sessions'
          AND policyname = 'user_sessions_pharmacy_isolation_update'
    ) THEN
        DROP POLICY "user_sessions_pharmacy_isolation_update" ON public.user_sessions;
    END IF;
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'user_sessions'
          AND policyname = 'user_sessions_pharmacy_isolation_delete'
    ) THEN
        DROP POLICY "user_sessions_pharmacy_isolation_delete" ON public.user_sessions;
    END IF;
END $$;

-- public.audit_logs : supprimer les 2 politiques (SELECT et INSERT)
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'audit_logs'
          AND policyname = 'audit_logs_pharmacy_isolation_select'
    ) THEN
        DROP POLICY "audit_logs_pharmacy_isolation_select" ON public.audit_logs;
    END IF;
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'audit_logs'
          AND policyname = 'audit_logs_pharmacy_isolation_insert'
    ) THEN
        DROP POLICY "audit_logs_pharmacy_isolation_insert" ON public.audit_logs;
    END IF;
END $$;

-- public.roles : supprimer les 5 politiques
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'roles'
          AND policyname = 'roles_pharmacy_isolation_select'
    ) THEN
        DROP POLICY "roles_pharmacy_isolation_select" ON public.roles;
    END IF;
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'roles'
          AND policyname = 'roles_pharmacy_isolation_insert'
    ) THEN
        DROP POLICY "roles_pharmacy_isolation_insert" ON public.roles;
    END IF;
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'roles'
          AND policyname = 'roles_pharmacy_isolation_update'
    ) THEN
        DROP POLICY "roles_pharmacy_isolation_update" ON public.roles;
    END IF;
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'roles'
          AND policyname = 'roles_pharmacy_isolation_delete'
    ) THEN
        DROP POLICY "roles_pharmacy_isolation_delete" ON public.roles;
    END IF;
END $$;

-- public.role_permissions : supprimer les 5 politiques
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'role_permissions'
          AND policyname = 'role_permissions_pharmacy_isolation_select'
    ) THEN
        DROP POLICY "role_permissions_pharmacy_isolation_select" ON public.role_permissions;
    END IF;
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'role_permissions'
          AND policyname = 'role_permissions_pharmacy_isolation_insert'
    ) THEN
        DROP POLICY "role_permissions_pharmacy_isolation_insert" ON public.role_permissions;
    END IF;
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'role_permissions'
          AND policyname = 'role_permissions_pharmacy_isolation_update'
    ) THEN
        DROP POLICY "role_permissions_pharmacy_isolation_update" ON public.role_permissions;
    END IF;
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'role_permissions'
          AND policyname = 'role_permissions_pharmacy_isolation_delete'
    ) THEN
        DROP POLICY "role_permissions_pharmacy_isolation_delete" ON public.role_permissions;
    END IF;
END $$;

-- ----------------------------------------------------------------------------
-- 2. Supprimer les fonctions SECURITY DEFINER créées par la migration
-- ----------------------------------------------------------------------------
DROP FUNCTION IF EXISTS public.fn_role_ids_in_current_pharmacy();
DROP FUNCTION IF EXISTS public.fn_current_user_is_super_admin();
DROP FUNCTION IF EXISTS public.fn_current_user_pharmacy_id();

-- ----------------------------------------------------------------------------
-- 3. Vérification post-rollback
-- ============================================================================

SELECT
    schemaname,
    tablename,
    policyname,
    roles,
    cmd,
    qual
FROM pg_policies
WHERE schemaname = 'public'
  AND tablename IN (
    'users',
    'user_sessions',
    'audit_logs',
    'roles',
    'role_permissions'
  )
ORDER BY tablename, policyname;

COMMIT;

-- ============================================================================
-- NOTE : Si des politiques existaient avant la migration de Session 2,
-- elles doivent être restaurées manuellement à partir de la sauvegarde.
-- Ce script ne restaure que l'état "sans politiques de Session 2".
-- ============================================================================