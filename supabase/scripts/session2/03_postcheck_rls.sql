-- ============================================================================
-- SESSION 2 — POSTCONTRÔLE RLS
-- Exécuter après application de la migration sur le staging.
-- Vérifie que les politiques sont en place, que RLS est activé,
-- et qu'aucune politique dangereuse ne subsiste.
-- ============================================================================

-- A. État RLS sur les cinq tables
SELECT
    c.relname AS table_name,
    c.relrowsecurity AS rls_enabled,
    c.relforcerowsecurity AS force_rls,
    pg_get_userbyid(c.relowner) AS owner
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public'
  AND c.relname IN (
    'users',
    'user_sessions',
    'audit_logs',
    'roles',
    'role_permissions'
  )
ORDER BY c.relname;

-- B. Politiques actives sur les cinq tables
SELECT
    schemaname,
    tablename,
    policyname,
    permissive,
    roles,
    cmd,
    qual,
    with_check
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

-- C. Fonctions SECURITY DEFINER présentes
SELECT
    n.nspname,
    p.proname,
    pg_get_function_identity_arguments(p.oid) AS arguments,
    pg_get_userbyid(p.proowner) AS owner,
    p.prosecdef AS security_definer,
    p.proconfig
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN (
    'fn_current_user_pharmacy_id',
    'fn_current_user_is_super_admin',
    'fn_role_ids_in_current_pharmacy'
  )
ORDER BY p.proname;

-- D. Privilèges EXECUTE sur les fonctions
SELECT
    n.nspname,
    p.proname,
    pg_get_function_identity_arguments(p.oid) AS arguments,
    pg_get_userbyid(p.proowner) AS owner,
    p.prosecdef AS security_definer
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN (
    'fn_current_user_pharmacy_id',
    'fn_current_user_is_super_admin',
    'fn_role_ids_in_current_pharmacy'
  )
ORDER BY p.proname;

-- D2. Vérifier qui a EXECUTE sur ces fonctions
SELECT
    n.nspname,
    p.proname,
    r.rolname AS grantee,
    r.rolname AS grantee_role,
    pg_get_function_identity_arguments(p.oid) AS arguments
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
JOIN pg_authid r ON r.oid = ANY(p.proacl)
WHERE n.nspname = 'public'
  AND p.proname IN (
    'fn_current_user_pharmacy_id',
    'fn_current_user_is_super_admin',
    'fn_role_ids_in_current_pharmacy'
  )
ORDER BY p.proname, r.rolname;

-- E. Vérifier qu'aucune politique dangereuse (sans restriction pharmacy_id)
-- n'existe sur les tables concernées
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
  AND (
    qual IS NULL
    OR qual NOT ILIKE '%pharmacy_id%'
    OR qual NOT LIKE '%fn_current_user%'
  )
ORDER BY tablename, policyname;

-- F. Vérifier qu'aucune politique n'autorise UPDATE de is_super_admin ou pharmacy_id
-- par un utilisateur ordinaire (vérification qualitative des qual/with_check)
SELECT
    schemaname,
    tablename,
    policyname,
    cmd,
    qual,
    with_check
FROM pg_policies
WHERE schemaname = 'public'
  AND tablename = 'users'
  AND cmd IN ('UPDATE', 'INSERT')
ORDER BY policyname, cmd;

-- G. Nombre total de politiques par table
SELECT
    tablename,
    count(*) AS policy_count
FROM pg_policies
WHERE schemaname = 'public'
  AND tablename IN (
    'users',
    'user_sessions',
    'audit_logs',
    'roles',
    'role_permissions'
  )
GROUP BY tablename
ORDER BY tablename;