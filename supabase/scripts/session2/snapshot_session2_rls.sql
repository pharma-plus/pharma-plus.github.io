-- ============================================================================
-- SESSION 2 ? SNAPSHOT AVANT MIGRATION RLS (LECTURE SEULE)
-- ============================================================================
-- ? ex?cuter AVANT toute application de la migration Session 2.
-- Conserver la sortie compl?te (CSV/texte) comme preuve de l'?tat initial.
-- Ne modifie aucune donn?e.
-- ============================================================================
pset pager off
echo '=== SNAPSHOT META ==='
SELECT now() AS snapshot_at, current_database() AS db, current_user AS role, version();
echo '=== TABLES RLS ==='
SELECT n.nspname, c.relname, c.relrowsecurity, c.relforcerowsecurity, pg_get_userbyid(c.relowner) AS owner
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname='public' AND c.relname IN ('users','user_sessions','audit_logs','roles','role_permissions')
ORDER BY 1,2;
echo '=== POLICIES ==='
SELECT schemaname, tablename, policyname, permissive, roles, cmd, qual, with_check
FROM pg_policies WHERE schemaname='public'
AND tablename IN ('users','user_sessions','audit_logs','roles','role_permissions')
ORDER BY tablename, policyname;
echo '=== FUNCTIONS ==='
SELECT n.nspname, p.proname, pg_get_function_identity_arguments(p.oid) AS args,
       pg_get_userbyid(p.proowner) AS owner, p.prosecdef, p.proconfig, pg_get_functiondef(p.oid) AS def
FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
WHERE n.nspname='public' AND (
  p.proname LIKE 'fn_current_user%' OR p.proname LIKE 'fn_role_%' OR p.proname LIKE 'fn_guard_%'
  OR p.proname LIKE 'fn_branch_%' OR p.proname LIKE 'fn_permission_%' OR p.proname LIKE 'fn_actor_%'
  OR p.proname = 'fn_apply_tenant_rls' OR p.proname = 'guard_superadmin_flag'
)
ORDER BY p.proname, args;
echo '=== TRIGGERS ==='
SELECT c.relname, t.tgname, pg_get_triggerdef(t.oid) AS def, t.tgenabled
FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname='public' AND NOT t.tgisinternal
AND c.relname IN ('users','user_sessions','audit_logs','roles','role_permissions')
ORDER BY c.relname, t.tgname;
echo '=== TABLE PRIVILEGES ==='
SELECT table_name, grantee, privilege_type, is_grantable
FROM information_schema.role_table_grants
WHERE table_schema='public' AND table_name IN ('users','user_sessions','audit_logs','roles','role_permissions')
ORDER BY table_name, grantee, privilege_type;
echo '=== COLUMN PRIVILEGES ==='
SELECT table_name, column_name, grantee, privilege_type
FROM information_schema.column_privileges
WHERE table_schema='public' AND table_name IN ('users','user_sessions','audit_logs','roles','role_permissions')
ORDER BY table_name, column_name, grantee, privilege_type;
echo '=== SEQUENCE PRIVILEGES ==='
SELECT table_schema, table_name AS sequence_name, grantee, privilege_type
FROM information_schema.role_usage_grants
WHERE object_schema='public' AND object_type='SEQUENCE'
ORDER BY table_name, grantee, privilege_type;
echo '=== FUNCTION PRIVILEGES ==='
SELECT routine_schema, routine_name, grantee, privilege_type
FROM information_schema.role_routine_grants
WHERE routine_schema='public'
ORDER BY routine_name, grantee, privilege_type;
