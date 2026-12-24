-- ============================================================================
-- SESSION 2 — PRÉCONTRÔLE RLS
-- LECTURE SEULE — AUCUNE MODIFICATION
-- Exécuter sur le staging avant d'appliquer la migration.
-- ============================================================================

-- A. Colonnes et types des tables concernées
SELECT
    table_name,
    column_name,
    data_type,
    udt_name,
    is_nullable
FROM information_schema.columns
WHERE table_schema = 'public'
  AND table_name IN (
    'users',
    'user_sessions',
    'audit_logs',
    'roles',
    'role_permissions'
  )
ORDER BY table_name, ordinal_position;

-- B. Contraintes et relations (clés étrangères)
SELECT
    tc.table_name,
    tc.constraint_name,
    tc.constraint_type,
    kcu.column_name,
    ccu.table_name AS foreign_table,
    ccu.column_name AS foreign_column
FROM information_schema.table_constraints tc
LEFT JOIN information_schema.key_column_usage kcu
    ON tc.constraint_name = kcu.constraint_name
   AND tc.constraint_schema = kcu.constraint_schema
LEFT JOIN information_schema.constraint_column_usage ccu
    ON tc.constraint_name = ccu.constraint_name
   AND tc.constraint_schema = ccu.constraint_schema
WHERE tc.constraint_schema = 'public'
  AND tc.table_name IN (
    'users',
    'user_sessions',
    'audit_logs',
    'roles',
    'role_permissions'
  )
ORDER BY tc.table_name, tc.constraint_name;

-- C. Toutes les politiques RLS existantes sur ces tables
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

-- D. État RLS, FORCE RLS et propriétaire des tables
SELECT
    n.nspname AS schema_name,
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

-- E. Fonctions existantes liées à la pharmacie ou au super admin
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
  AND (
    p.proname ILIKE '%super_admin%'
    OR p.proname ILIKE '%pharmacy%'
    OR p.proname ILIKE '%current_user%'
    OR p.proname ILIKE '%fn_%'
  )
ORDER BY p.proname;

-- F. Vérification des fonctions candidates (doivent exister après migration)
SELECT
    to_regprocedure('public.fn_current_user_pharmacy_id()') AS pharmacy_function,
    to_regprocedure('public.fn_current_user_is_super_admin()') AS super_admin_function,
    to_regprocedure('public.fn_role_ids_in_current_pharmacy()') AS role_function;

-- G. RLS activé sur toutes les tables concernées
SELECT
    c.relname AS table_name,
    c.relrowsecurity AS rls_enabled,
    c.relforcerowsecurity AS force_rls,
    pg_get_userbyid(c.relowner) AS owner
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public'
  AND c.relname = ANY(ARRAY[
    'users',
    'user_sessions',
    'audit_logs',
    'roles',
    'role_permissions'
  ])
ORDER BY c.relname;

-- H. Privilèges EXECUTE sur les fonctions candidates (avant migration)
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