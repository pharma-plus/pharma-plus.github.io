-- ============================================================================
-- 20261223140000_session2_pharmacy_isolation_rls.sql
-- Session 2 : Isolation stricte des pharmacies sur les tables utilisateur.
-- VERSION CORRIGEE -- Aucune sous-requete sur public.users dans les politiques
-- RLS. Toutes les resolutions d'identite passent par des fonctions
-- SECURITY DEFINER qui contourment RLS (proprietaire = role avec BYPASSRLS).
--
-- Objectifs :
--   * Un utilisateur de pharmacie A ne voit/ecrit que ses propres donnees.
--   * Un utilisateur ordinaire ne peut pas s'auto-promouvoir is_super_admin.
--   * Un utilisateur ordinaire ne peut pas changer son pharmacy_id.
--   * Le Super Admin conserve ses acces legitimes.
--   * Aucune recursivite RLS : pas de sous-requete sur public.users dans les
--     politiques ; utilisation de fonctions SECURITY DEFINER.
-- ============================================================================

BEGIN;

-- ----------------------------------------------------------------------------
-- 1. Fonctions auxiliaires SECURITY DEFINER
--    S'exécutent avec les privilegies du propriétaire. Si le propriétaire
--    est postgres/service_role (BYPASSRLS), elles contournent RLS et ne
--    provoquent aucune récursion sur public.users.
-- ============================================================================

-- Résout le pharmacy_id de l'utilisateur authentifié (auth.uid()).
-- Retourne NULL si aucun utilisateur valide n'est trouvé.
CREATE OR REPLACE FUNCTION public.fn_current_user_pharmacy_id()
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_temp, public
AS $$
DECLARE
    v_pharmacy_id uuid;
BEGIN
    SELECT u.pharmacy_id INTO v_pharmacy_id
    FROM public.users u
    WHERE u.id = auth.uid();
    RETURN v_pharmacy_id;
END;
$$;

REVOKE ALL ON FUNCTION public.fn_current_user_pharmacy_id() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.fn_current_user_pharmacy_id() TO anon, authenticated;

-- Détermine si l'utilisateur authentifié est Super Admin.
-- Source de vérité : public.users.is_super_admin.
CREATE OR REPLACE FUNCTION public.fn_current_user_is_super_admin()
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_temp, public
AS $$
DECLARE
    v_is_super_admin boolean;
BEGIN
    SELECT u.is_super_admin INTO v_is_super_admin
    FROM public.users u
    WHERE u.id = auth.uid();
    RETURN COALESCE(v_is_super_admin, false);
END;
$$;

REVOKE ALL ON FUNCTION public.fn_current_user_is_super_admin() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.fn_current_user_is_super_admin() TO anon, authenticated;

-- Retourne la liste des role_id appartenant à la pharmacie de l'utilisateur
-- connecté. Utilisé pour filtrer role_permissions sans sous-requête sur roles
// (qui a sa propre politique RLS).
CREATE OR REPLACE FUNCTION public.fn_role_ids_in_current_pharmacy()
RETURNS uuid[]
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_temp, public
AS $$
DECLARE
    v_pharmacy_id uuid;
    v_role_ids uuid[];
BEGIN
    SELECT pharmacy_id INTO v_pharmacy_id
    FROM public.users
    WHERE id = auth.uid();

    IF v_pharmacy_id IS NULL THEN
        RETURN ARRAY[]::uuid[];
    END IF;

    SELECT ARRAY_AGG(r.id) INTO v_role_ids
    FROM public.roles r
    WHERE r.pharmacy_id = v_pharmacy_id;

    RETURN COALESCE(v_role_ids, ARRAY[]::uuid[]);
END;
$$;

REVOKE ALL ON FUNCTION public.fn_role_ids_in_current_pharmacy() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.fn_role_ids_in_current_pharmacy() TO anon, authenticated;

-- ----------------------------------------------------------------------------
-- 2. Table public.users : isolation par pharmacie
-- ----------------------------------------------------------------------------
ALTER TABLE public.users ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'users'
          AND policyname = 'users_pharmacy_isolation'
    ) THEN
        DROP POLICY "users_pharmacy_isolation" ON public.users;
    END IF;
END $$;

CREATE POLICY "users_pharmacy_isolation_select" ON public.users
    FOR SELECT
    TO authenticated
    USING (
        pharmacy_id = public.fn_current_user_pharmacy_id()
        OR public.fn_current_user_is_super_admin()
    );

CREATE POLICY "users_pharmacy_isolation_insert" ON public.users
    FOR INSERT
    TO authenticated
    WITH CHECK (
        pharmacy_id = public.fn_current_user_pharmacy_id()
        AND NOT public.fn_current_user_is_super_admin()
    );

CREATE POLICY "users_pharmacy_isolation_update" ON public.users
    FOR UPDATE
    TO authenticated
    USING (
        pharmacy_id = public.fn_current_user_pharmacy_id()
        OR public.fn_current_user_is_super_admin()
    )
    WITH CHECK (
        -- Un utilisateur ordinaire ne peut pas changer son pharmacy_id
        -- ni s'auto-promouvoir super_admin.
        (
            public.fn_current_user_is_super_admin()
            OR (
                pharmacy_id = public.fn_current_user_pharmacy_id()
                AND NEW.pharmacy_id = OLD.pharmacy_id
                AND NEW.is_super_admin = OLD.is_super_admin
            )
        )
    );

CREATE POLICY "users_pharmacy_isolation_delete" ON public.users
    FOR DELETE
    TO authenticated
    USING (
        pharmacy_id = public.fn_current_user_pharmacy_id()
        OR public.fn_current_user_is_super_admin()
    );

-- ----------------------------------------------------------------------------
-- 3. Table public.user_sessions : isolation par pharmacie (via pharmacy_id)
-- ----------------------------------------------------------------------------
ALTER TABLE public.user_sessions ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'user_sessions'
          AND policyname = 'user_sessions_pharmacy_isolation'
    ) THEN
        DROP POLICY "user_sessions_pharmacy_isolation" ON public.user_sessions;
    END IF;
END $$;

CREATE POLICY "user_sessions_pharmacy_isolation_select" ON public.user_sessions
    FOR SELECT
    TO authenticated
    USING (
        pharmacy_id = public.fn_current_user_pharmacy_id()
        OR public.fn_current_user_is_super_admin()
    );

CREATE POLICY "user_sessions_pharmacy_isolation_insert" ON public.user_sessions
    FOR INSERT
    TO authenticated
    WITH CHECK (
        pharmacy_id = public.fn_current_user_pharmacy_id()
        OR public.fn_current_user_is_super_admin()
    );

CREATE POLICY "user_sessions_pharmacy_isolation_update" ON public.user_sessions
    FOR UPDATE
    TO authenticated
    USING (
        pharmacy_id = public.fn_current_user_pharmacy_id()
        OR public.fn_current_user_is_super_admin()
    )
    WITH CHECK (
        pharmacy_id = public.fn_current_user_pharmacy_id()
        OR public.fn_current_user_is_super_admin()
    );

CREATE POLICY "user_sessions_pharmacy_isolation_delete" ON public.user_sessions
    FOR DELETE
    TO authenticated
    USING (
        pharmacy_id = public.fn_current_user_pharmacy_id()
        OR public.fn_current_user_is_super_admin()
    );

-- ----------------------------------------------------------------------------
-- 4. Table public.audit_logs : isolation par pharmacie (colonne directe)
-- ----------------------------------------------------------------------------
ALTER TABLE public.audit_logs ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'audit_logs'
          AND policyname = 'audit_logs_pharmacy_isolation'
    ) THEN
        DROP POLICY "audit_logs_pharmacy_isolation" ON public.audit_logs;
    END IF;
END $$;

CREATE POLICY "audit_logs_pharmacy_isolation_select" ON public.audit_logs
    FOR SELECT
    TO authenticated
    USING (
        pharmacy_id = public.fn_current_user_pharmacy_id()
        OR public.fn_current_user_is_super_admin()
    );

CREATE POLICY "audit_logs_pharmacy_isolation_insert" ON public.audit_logs
    FOR INSERT
    TO authenticated
    WITH CHECK (
        pharmacy_id = public.fn_current_user_pharmacy_id()
        OR public.fn_current_user_is_super_admin()
    );

-- audit_logs est en append-only : pas de UPDATE/DELETE pour les utilisateurs ordinaires.
-- Les politiques UPDATE/DELETE ne sont pas créées (accès réservé au système
-- et au Super Admin via des voies dédiées, pas via cette politique).

-- ----------------------------------------------------------------------------
-- 5. Table public.roles : isolation par pharmacie (colonne directe)
-- ----------------------------------------------------------------------------
ALTER TABLE public.roles ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'roles'
          AND policyname = 'roles_pharmacy_isolation'
    ) THEN
        DROP POLICY "roles_pharmacy_isolation" ON public.roles;
    END IF;
END $$;

CREATE POLICY "roles_pharmacy_isolation_select" ON public.roles
    FOR SELECT
    TO authenticated
    USING (
        pharmacy_id = public.fn_current_user_pharmacy_id()
        OR public.fn_current_user_is_super_admin()
    );

CREATE POLICY "roles_pharmacy_isolation_insert" ON public.roles
    FOR INSERT
    TO authenticated
    WITH CHECK (
        pharmacy_id = public.fn_current_user_pharmacy_id()
        AND NOT public.fn_current_user_is_super_admin()
    );

CREATE POLICY "roles_pharmacy_isolation_update" ON public.roles
    FOR UPDATE
    TO authenticated
    USING (
        pharmacy_id = public.fn_current_user_pharmacy_id()
        OR public.fn_current_user_is_super_admin()
    )
    WITH CHECK (
        public.fn_current_user_is_super_admin()
        OR (
            pharmacy_id = public.fn_current_user_pharmacy_id()
            AND NEW.pharmacy_id = OLD.pharmacy_id
        )
    );

CREATE POLICY "roles_pharmacy_isolation_delete" ON public.roles
    FOR DELETE
    TO authenticated
    USING (
        pharmacy_id = public.fn_current_user_pharmacy_id()
        OR public.fn_current_user_is_super_admin()
    );

-- ----------------------------------------------------------------------------
-- 6. Table public.role_permissions : isolation par pharmacie via jointure roles
-- ----------------------------------------------------------------------------
ALTER TABLE public.role_permissions ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'role_permissions'
          AND policyname = 'role_permissions_pharmacy_isolation'
    ) THEN
        DROP POLICY "role_permissions_pharmacy_isolation" ON public.role_permissions;
    END IF;
END $$;

CREATE POLICY "role_permissions_pharmacy_isolation_select" ON public.role_permissions
    FOR SELECT
    TO authenticated
    USING (
        role_id = ANY(public.fn_role_ids_in_current_pharmacy())
        OR public.fn_current_user_is_super_admin()
    );

CREATE POLICY "role_permissions_pharmacy_isolation_insert" ON public.role_permissions
    FOR INSERT
    TO authenticated
    WITH CHECK (
        role_id = ANY(public.fn_role_ids_in_current_pharmacy())
        AND NOT public.fn_current_user_is_super_admin()
    );

CREATE POLICY "role_permissions_pharmacy_isolation_update" ON public.role_permissions
    FOR UPDATE
    TO authenticated
    USING (
        role_id = ANY(public.fn_role_ids_in_current_pharmacy())
        OR public.fn_current_user_is_super_admin()
    )
    WITH CHECK (
        public.fn_current_user_is_super_admin()
        OR (
            role_id = ANY(public.fn_role_ids_in_current_pharmacy())
        )
    );

CREATE POLICY "role_permissions_pharmacy_isolation_delete" ON public.role_permissions
    FOR DELETE
    TO authenticated
    USING (
        role_id = ANY(public.fn_role_ids_in_current_pharmacy())
        OR public.fn_current_user_is_super_admin()
    );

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
--   Restaurer les anciennes politiques si elles existaient avant.
--   Les fonctions SECURITY DEFINER restent utilisables par d'autres politiques.
--   Ne pas désactiver aveuglément RLS : vérifier d'abord l'état initial.
-- ============================================================================