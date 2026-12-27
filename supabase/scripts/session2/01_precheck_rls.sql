-- ============================================================================
-- SESSION 2 — PRÉCONTRÔLE RLS (LECTURE SEULE, AUCUNE MODIFICATION)
-- À exécuter sur le STAGING avant d'appliquer :
--   supabase/migrations/20261223140000_session2_pharmacy_isolation_rls.sql
--
-- IMPORTANT : ne jamais exécuter ce diagnostic comme substitut de tests sur la
-- production. Le staging Supabase (fsonhwzqkxbpltbwkgvz) doit être actif pour
-- dérouler 02_test_rls_isolation.sql sous rôle authenticated.
-- ============================================================================

-- A. Contexte d'exécution
SELECT
    current_database() AS database_name,
    current_user AS current_role,
    session_user AS session_role,
    version() AS postgres_version;

-- B. Rôles clés et capacité de contournement RLS
SELECT
    r.rolname,
    r.rolsuper,
    r.rolbypassrls,
    r.rolcanlogin,
    pg_has_role(current_user, r.rolname, 'USAGE') AS current_user_has_role
FROM pg_roles r
WHERE r.rolname IN (
    current_user, 'postgres', 'supabase_admin', 'service_role',
    'authenticated', 'anon'
)
ORDER BY r.rolname;

-- C. Colonnes et types des cinq tables concernées
SELECT
    c.table_name,
    c.ordinal_position,
    c.column_name,
    c.data_type,
    c.udt_name,
    c.is_nullable,
    c.column_default
FROM information_schema.columns c
WHERE c.table_schema = 'public'
  AND c.table_name IN (
    'users', 'user_sessions', 'audit_logs', 'roles', 'role_permissions'
  )
ORDER BY c.table_name, c.ordinal_position;

-- D. Contraintes et clés étrangères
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
    'users', 'user_sessions', 'audit_logs', 'roles', 'role_permissions'
  )
ORDER BY tc.table_name, tc.constraint_name, kcu.ordinal_position;

-- E. Toutes les politiques RLS actuellement présentes sur les cinq tables
SELECT
    p.schemaname,
    p.tablename,
    p.policyname,
    p.permissive,
    p.roles,
    p.cmd,
    p.qual,
    p.with_check
FROM pg_policies p
WHERE p.schemaname = 'public'
  AND p.tablename IN (
    'users', 'user_sessions', 'audit_logs', 'roles', 'role_permissions'
  )
ORDER BY p.tablename, p.policyname;

-- F. Inventaire ciblé des politiques obsolètes/dangereuses à retirer
SELECT
    p.tablename,
    p.policyname,
    p.cmd,
    p.roles,
    CASE
        WHEN p.policyname = 'tenant_isolation' THEN 'LEGACY_TENANT_ISOLATION'
        WHEN p.cmd = 'ALL' THEN 'FOR_ALL_A_REMPLACER'
        WHEN coalesce(p.qual, '') ILIKE '%app.pharmacy_id%'
          OR coalesce(p.with_check, '') ILIKE '%app.pharmacy_id%' THEN 'LEGACY_APP_PHARMACY_ID'
        WHEN p.policyname LIKE 's2_%' THEN 'SESSION2_EXISTANT'
        WHEN p.policyname LIKE '%_pharmacy_isolation%' THEN 'ANCIEN_BROUILLON_SESSION2'
        ELSE 'AUTRE'
    END AS classification
FROM pg_policies p
WHERE p.schemaname = 'public'
  AND p.tablename IN (
    'users', 'user_sessions', 'audit_logs', 'roles', 'role_permissions'
  )
ORDER BY p.tablename, p.policyname;

-- G. État RLS, FORCE RLS et propriétaire des tables
SELECT
    n.nspname AS schema_name,
    c.relname AS table_name,
    c.relrowsecurity AS rls_enabled,
    c.relforcerowsecurity AS force_rls,
    pg_get_userbyid(c.relowner) AS owner,
    c.relkind
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public'
  AND c.relname IN (
    'users', 'user_sessions', 'audit_logs', 'roles', 'role_permissions'
  )
ORDER BY c.relname;

-- H. Fonctions existantes liées (identité, tenant, garde super admin)
SELECT
    n.nspname,
    p.proname,
    pg_get_function_identity_arguments(p.oid) AS arguments,
    pg_get_userbyid(p.proowner) AS owner,
    p.prosecdef AS security_definer,
    p.provolatile,
    p.proconfig,
    p.proacl
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND (
    p.proname LIKE 'fn_current_user%'
    OR p.proname LIKE 'fn_role_%'
    OR p.proname LIKE 'fn_guard_%'
    OR p.proname IN ('fn_apply_tenant_rls', 'guard_superadmin_flag')
    OR p.proname LIKE 'fn_session2%'
  )
ORDER BY p.proname;

-- I. Dépendances éventuelles vers l'ancienne fonction de brouillon
SELECT
    c.relname AS table_name,
    pol.polname,
    pg_get_expr(pol.polqual, pol.polrelid) AS qual,
    pg_get_expr(pol.polwithcheck, pol.polrelid) AS with_check
FROM pg_policy pol
JOIN pg_class c ON c.oid = pol.polrelid
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public'
  AND c.relname IN (
    'users', 'user_sessions', 'audit_logs', 'roles', 'role_permissions'
  )
  AND (
    pg_get_expr(pol.polqual, pol.polrelid) ILIKE '%fn_role_ids_in_current_pharmacy%'
    OR pg_get_expr(pol.polwithcheck, pol.polrelid) ILIKE '%fn_role_ids_in_current_pharmacy%'
    OR pg_get_expr(pol.polqual, pol.polrelid) ILIKE '%fn_current_user_%'
    OR pg_get_expr(pol.polwithcheck, pol.polrelid) ILIKE '%fn_current_user_%'
  )
ORDER BY c.relname, pol.polname;

-- J. Privilèges de tables pour anon / authenticated
SELECT
    t.tablename,
    has_table_privilege('anon', 'public.' || t.tablename, 'SELECT') AS anon_select,
    has_table_privilege('anon', 'public.' || t.tablename, 'INSERT') AS anon_insert,
    has_table_privilege('anon', 'public.' || t.tablename, 'UPDATE') AS anon_update,
    has_table_privilege('anon', 'public.' || t.tablename, 'DELETE') AS anon_delete,
    has_table_privilege('authenticated', 'public.' || t.tablename, 'SELECT') AS auth_select,
    has_table_privilege('authenticated', 'public.' || t.tablename, 'INSERT') AS auth_insert,
    has_table_privilege('authenticated', 'public.' || t.tablename, 'UPDATE') AS auth_update,
    has_table_privilege('authenticated', 'public.' || t.tablename, 'DELETE') AS auth_delete
FROM (VALUES
    ('users'), ('user_sessions'), ('audit_logs'), ('roles'), ('role_permissions')
) AS t(tablename)
ORDER BY t.tablename;

-- K. Volumétrie et états des comptes / pharmacies (aucune donnée nominative)
SELECT
    'users_total' AS metric, count(*)::text AS value FROM public.users
UNION ALL
SELECT 'users_active', count(*)::text FROM public.users WHERE status = 'active'
UNION ALL
SELECT 'users_inactive_or_locked', count(*)::text FROM public.users WHERE status <> 'active'
UNION ALL
SELECT 'users_super_admin', count(*)::text FROM public.users WHERE is_super_admin IS TRUE
UNION ALL
SELECT 'users_sans_pharmacie', count(*)::text FROM public.users WHERE pharmacy_id IS NULL
UNION ALL
SELECT 'users_sans_role', count(*)::text FROM public.users WHERE role_id IS NULL
UNION ALL
SELECT 'pharmacies_total', count(*)::text FROM public.pharmacies
UNION ALL
SELECT 'pharmacies_actives_ou_trial', count(*)::text FROM public.pharmacies WHERE status IN ('active', 'trial')
UNION ALL
SELECT 'pharmacies_suspendues_archivees_supprimees', count(*)::text FROM public.pharmacies WHERE status NOT IN ('active', 'trial')
UNION ALL
SELECT 'roles_globaux_systeme', count(*)::text FROM public.roles WHERE pharmacy_id IS NULL AND is_system IS TRUE
UNION ALL
SELECT 'roles_pharmacie', count(*)::text FROM public.roles WHERE pharmacy_id IS NOT NULL
UNION ALL
SELECT 'role_permissions_total', count(*)::text FROM public.role_permissions
UNION ALL
SELECT 'sessions_total', count(*)::text FROM public.user_sessions
UNION ALL
SELECT 'audit_logs_total', count(*)::text FROM public.audit_logs;

-- L. Écarts auth.users <-> public.users (résolution identité id puis email)
DO $$
DECLARE
  v_auth_exists boolean;
  v_by_id bigint := 0;
  v_by_email bigint := 0;
  v_unmapped bigint := 0;
BEGIN
  SELECT to_regclass('auth.users') IS NOT NULL INTO v_auth_exists;
  IF v_auth_exists THEN
    EXECUTE $q$
      SELECT count(*) FROM auth.users au
       WHERE EXISTS (SELECT 1 FROM public.users u WHERE u.id = au.id)
    $q$ INTO v_by_id;
    EXECUTE $q$
      SELECT count(*) FROM auth.users au
       WHERE lower(coalesce(au.email, '')) <> ''
         AND EXISTS (
           SELECT 1 FROM public.users u
            WHERE lower(u.email::text) = lower(au.email)
         )
    $q$ INTO v_by_email;
    EXECUTE $q$
      SELECT count(*) FROM auth.users au
       WHERE NOT EXISTS (SELECT 1 FROM public.users u WHERE u.id = au.id)
         AND NOT (
           lower(coalesce(au.email, '')) <> ''
           AND EXISTS (
             SELECT 1 FROM public.users u
              WHERE lower(u.email::text) = lower(au.email)
           )
         )
    $q$ INTO v_unmapped;
    RAISE NOTICE 'auth.users: mapped_by_id=%, mapped_by_email=%, unmapped=%',
      v_by_id, v_by_email, v_unmapped;
  ELSE
    RAISE NOTICE 'auth.users absent (base non Supabase ?)';
  END IF;
END $$;

-- M. Politiques RLS : synthèse par table (nombre attendu après migration)
SELECT
    tablename,
    count(*) AS policy_count
FROM pg_policies
WHERE schemaname = 'public'
  AND tablename IN (
    'users', 'user_sessions', 'audit_logs', 'roles', 'role_permissions'
  )
GROUP BY tablename
ORDER BY tablename;


-- M. pg_auth_members (h?ritages de r?les effectifs)
SELECT r.rolname AS role_name, m.rolname AS member_of, a.admin_option, a.inherit_option
FROM pg_auth_members a
JOIN pg_roles r ON r.oid = a.member
JOIN pg_roles m ON m.oid = a.roleid
WHERE r.rolname IN ('anon','authenticated','service_role','postgres','supabase_admin','authenticator')
   OR m.rolname IN ('anon','authenticated','service_role','postgres','supabase_admin','authenticator')
ORDER BY 1,2;

-- N. pg_class (tables + s?quences concern?es, propri?taires/options)
SELECT n.nspname, c.relname, c.relkind, pg_get_userbyid(c.relowner) AS owner,
       c.relrowsecurity, c.relforcerowsecurity, c.relacl
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname='public' AND (
  c.relname IN ('users','user_sessions','audit_logs','roles','role_permissions')
  OR c.relkind='S'
)
ORDER BY c.relkind, c.relname;

-- O. pg_proc (fonctions Session2/identit?) + ACL
SELECT n.nspname, p.proname, pg_get_function_identity_arguments(p.oid) AS args,
       pg_get_userbyid(p.proowner) AS owner, p.prosecdef, p.proconfig, p.proacl
FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
WHERE n.nspname='public' AND (
  p.proname LIKE 'fn_current_user%' OR p.proname LIKE 'fn_role_%' OR p.proname LIKE 'fn_guard_%'
  OR p.proname LIKE 'fn_branch_%' OR p.proname LIKE 'fn_permission_%' OR p.proname LIKE 'fn_actor_%'
  OR p.proname IN ('fn_apply_tenant_rls','guard_superadmin_flag')
)
ORDER BY p.proname, args;

-- P. pg_policy (politiques brutes)
SELECT pol.polname, c.relname AS table_name, pg_get_userbyid(c.relowner) AS table_owner,
       pol.polcmd, pol.polroles::regrole[] AS roles,
       pg_get_expr(pol.polqual, pol.polrelid) AS using_expr,
       pg_get_expr(pol.polwithcheck, pol.polrelid) AS check_expr
FROM pg_policy pol
JOIN pg_class c ON c.oid=pol.polrelid
JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname='public' AND c.relname IN ('users','user_sessions','audit_logs','roles','role_permissions')
ORDER BY c.relname, pol.polname;

-- Q. pg_default_acl (ACL par d?faut)
SELECT pg_get_userbyid(d.defaclrole) AS object_owner,
       n.nspname AS schema,
       d.defaclobjtype,
       d.defaclacl
FROM pg_default_acl d
LEFT JOIN pg_namespace n ON n.oid = d.defaclnamespace
ORDER BY 1,2,3;

-- R. information_schema.column_privileges (toutes colonnes 5 tables)
SELECT table_name, column_name, grantee, privilege_type, is_grantable
FROM information_schema.column_privileges
WHERE table_schema='public'
  AND table_name IN ('users','user_sessions','audit_logs','roles','role_permissions')
ORDER BY table_name, column_name, grantee, privilege_type;

-- S. Privil?ges effectifs tables (anon/authenticated/service_role/postgres)
SELECT t.tablename, g.grantee,
  has_table_privilege(g.grantee, 'public.'||t.tablename, 'SELECT') AS sel,
  has_table_privilege(g.grantee, 'public.'||t.tablename, 'INSERT') AS ins,
  has_table_privilege(g.grantee, 'public.'||t.tablename, 'UPDATE') AS upd,
  has_table_privilege(g.grantee, 'public.'||t.tablename, 'DELETE') AS del
FROM (VALUES ('users'),('user_sessions'),('audit_logs'),('roles'),('role_permissions')) AS t(tablename)
CROSS JOIN (VALUES ('anon'),('authenticated'),('service_role'),('postgres')) AS g(grantee)
ORDER BY t.tablename, g.grantee;

-- T. Privil?ges effectifs colonnes sensibles (chaque colonne explicitement)
SELECT x.table_name, x.column_name, g.grantee,
  has_column_privilege(g.grantee, 'public.'||x.table_name, x.column_name, 'SELECT') AS sel,
  has_column_privilege(g.grantee, 'public.'||x.table_name, x.column_name, 'UPDATE') AS upd
FROM (VALUES
  ('users','password_hash'),('users','pin_hash'),('users','two_factor_secret'),
  ('users','is_super_admin'),('users','pharmacy_id'),('users','role_id'),('users','status'),('users','email'),
  ('user_sessions','access_token_hash'),('user_sessions','refresh_token_hash'),
  ('user_sessions','user_id'),('user_sessions','pharmacy_id'),('user_sessions','revoked_at')
) AS x(table_name,column_name)
CROSS JOIN (VALUES ('anon'),('authenticated'),('service_role'),('postgres')) AS g(grantee)
ORDER BY x.table_name, x.column_name, g.grantee;

-- U. Privil?ges fonctions Session2 (has_function_privilege)
SELECT p.proname, pg_get_function_identity_arguments(p.oid) AS args, g.grantee,
  has_function_privilege(g.grantee, p.oid, 'EXECUTE') AS can_execute
FROM pg_proc p
JOIN pg_namespace n ON n.oid=p.pronamespace
CROSS JOIN (VALUES ('anon'),('authenticated'),('service_role'),('postgres')) AS g(grantee)
WHERE n.nspname='public' AND (
  p.proname LIKE 'fn_current_user%' OR p.proname LIKE 'fn_role_%' OR p.proname LIKE 'fn_guard_%'
  OR p.proname LIKE 'fn_branch_%' OR p.proname LIKE 'fn_permission_%' OR p.proname LIKE 'fn_actor_%'
)
ORDER BY p.proname, args, g.grantee;

-- V. Privil?ges s?quences (chaque s?quence s?par?ment)
SELECT n.nspname, c.relname AS sequence_name, g.grantee,
  has_sequence_privilege(g.grantee, c.oid, 'USAGE') AS can_usage,
  has_sequence_privilege(g.grantee, c.oid, 'SELECT') AS can_select,
  has_sequence_privilege(g.grantee, c.oid, 'UPDATE') AS can_update
FROM pg_class c
JOIN pg_namespace n ON n.oid=c.relnamespace
CROSS JOIN (VALUES ('anon'),('authenticated'),('service_role'),('postgres')) AS g(grantee)
WHERE n.nspname='public' AND c.relkind='S'
ORDER BY c.relname, g.grantee;

-- W. Synth?se risques r?siduels (lecture seule)
SELECT
  'TABLES_SANS_RLS' AS check_name,
  count(*)::text AS value
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname='public' AND c.relkind='r' AND c.relrowsecurity=false
  AND c.relname IN ('users','user_sessions','audit_logs','roles','role_permissions')
UNION ALL
SELECT 'POLICIES_NON_S2_SUR_TABLES_CIBLES', count(*)::text
FROM pg_policies
WHERE schemaname='public'
  AND tablename IN ('users','user_sessions','audit_logs','roles','role_permissions')
  AND policyname NOT LIKE 's2_%';
