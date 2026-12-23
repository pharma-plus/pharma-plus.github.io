-- ============================================================================
-- 20261223140000_session2_pharmacy_isolation_rls.sql
-- Session 2 : Isolation stricte des pharmacies sur les tables users,
-- user_sessions et audit_logs.
--
-- RLS est active sur ces trois tables. Les politiques restreignent l'acces
-- aux lignes de la pharmacie de l'utilisateur authentifie (auth.uid()).
-- L'Edge Function utilise le service_role (BYPASSRLS) et reste donc
-- fonctionnelle ; ces policies sont une defense en profondeur contre un
-- acces direct avec une cle anon/authenticated.
--
-- Politique generale :
--   - service_role : acces total (deja BYPASSRLS, non impacte par RLS)
--   * anon / authenticated : lecture/ecriture restreinte a la pharmacie
--     de l'utilisateur connecte, via auth.uid() -> public.users.pharmacy_id
--
-- Idempotente : utilise CREATE POLICY IF NOT EXISTS et
-- ALTER TABLE ... ENABLE ROW LEVEL SECURITY (sans recreer si deja active).
-- ============================================================================

BEGIN;

-- ----------------------------------------------------------------------------
-- 1. Table public.users : isolation par pharmacie
-- ----------------------------------------------------------------------------
ALTER TABLE public.users ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'users'
      AND policyname = 'users_pharmacy_isolation'
  ) THEN
    CREATE POLICY "users_pharmacy_isolation" ON public.users
      FOR ALL
      TO authenticated
      USING (
        pharmacy_id = (
          SELECT u2.pharmacy_id
          FROM public.users u2
          WHERE u2.id = auth.uid()
        )
      );
  END IF;
END $$;

-- ----------------------------------------------------------------------------
-- 2. Table public.user_sessions : isolation par pharmacie (via user_id)
-- ----------------------------------------------------------------------------
ALTER TABLE public.user_sessions ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'user_sessions'
      AND policyname = 'user_sessions_pharmacy_isolation'
  ) THEN
    CREATE POLICY "user_sessions_pharmacy_isolation" ON public.user_sessions
      FOR ALL
      TO authenticated
      USING (
        user_id = (
          SELECT u2.id
          FROM public.users u2
          WHERE u2.id = auth.uid()
        )
      );
  END IF;
END $$;

-- ----------------------------------------------------------------------------
-- 3. Table public.audit_logs : isolation par pharmacie (colonne directe)
-- ----------------------------------------------------------------------------
ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'audit_logs'
      AND policyname = 'audit_logs_pharmacy_isolation'
  ) THEN
    CREATE POLICY "audit_logs_pharmacy_isolation" ON public.audit_logs
      FOR ALL
      TO authenticated
      USING (
        pharmacy_id = (
          SELECT u2.pharmacy_id
          FROM public.users u2
          WHERE u2.id = auth.uid()
        )
      );
  END IF;
END $$;

-- ============================================================================
-- 4. Table public.roles : isolation par pharmacie (colonne directe)
-- ============================================================================
ALTER TABLE public.roles ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'roles'
      AND policyname = 'roles_pharmacy_isolation'
  ) THEN
    CREATE POLICY "roles_pharmacy_isolation" ON public.roles
      FOR ALL
      TO authenticated
      USING (
        pharmacy_id = (
          SELECT u2.pharmacy_id
          FROM public.users u2
          WHERE u2.id = auth.uid()
        )
      );
  END IF;
END $$;

-- ============================================================================
-- 5. Table public.role_permissions : isolation par pharmacie via jointure roles
-- ============================================================================
ALTER TABLE public.role_permissions ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'role_permissions'
      AND policyname = 'role_permissions_pharmacy_isolation'
  ) THEN
    CREATE POLICY "role_permissions_pharmacy_isolation" ON public.role_permissions
      FOR ALL
      TO authenticated
      USING (
        role_id IN (
          SELECT r.id
          FROM public.roles r
          WHERE r.pharmacy_id = (
            SELECT u2.pharmacy_id
            FROM public.users u2
            WHERE u2.id = auth.uid()
          )
        )
      );
  END IF;
END $$;

COMMIT;

-- ============================================================================
-- VERIFICATION : lister les politiques actives sur ces tables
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
  AND tablename IN ('users', 'user_sessions', 'audit_logs', 'roles', 'role_permissions')
ORDER BY tablename, policyname;

-- ============================================================================
-- PLAN DE RETOUR ARRIERE (reversibilite) :
--   DROP POLICY "users_pharmacy_isolation" ON public.users;
--   DROP POLICY "user_sessions_pharmacy_isolation" ON public.user_sessions;
--   DROP POLICY "audit_logs_pharmacy_isolation" ON public.audit_logs;
--   DROP POLICY "roles_pharmacy_isolation" ON public.roles;
--   DROP POLICY "role_permissions_pharmacy_isolation" ON public.role_permissions;
--   ALTER TABLE public.users DISABLE ROW LEVEL SECURITY;
--   ALTER TABLE public.user_sessions DISABLE ROW LEVEL SECURITY;
--   ALTER TABLE public.audit_logs DISABLE ROW LEVEL SECURITY;
--   ALTER TABLE public.roles DISABLE ROW LEVEL SECURITY;
--   ALTER TABLE public.role_permissions DISABLE ROW LEVEL SECURITY;
-- ============================================================================
