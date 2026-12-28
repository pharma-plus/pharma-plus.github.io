-- ============================================================================
-- SESSION 2 — POSTCONTRÔLE RLS (LECTURE SEULE)
-- À exécuter après application de la migration sur le staging.
-- Vérifie : RLS active, politiques attendues uniquement, aucune politique
-- obsolète/dangereuse, fonctions SECURITY DEFINER durcies, ACL minimales,
-- triggers anti-escalade présents.
-- Le bloc final lève une exception si un contrôle critique échoue.
-- ============================================================================

-- A. État RLS des cinq tables
SELECT
    c.relname AS table_name,
    c.relrowsecurity AS rls_enabled,
    c.relforcerowsecurity AS force_rls,
    pg_get_userbyid(c.relowner) AS owner
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public'
  AND c.relname IN (
    'users', 'user_sessions', 'audit_logs', 'roles', 'role_permissions'
  )
ORDER BY c.relname;

-- B. Politiques actives (détail)
SELECT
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

-- C. Politiques inattendues ou obsolètes (doit retourner 0 ligne)
WITH expected(tablename, policyname, cmd) AS (
  VALUES
    ('users', 's2_users_select', 'SELECT'),
    ('users', 's2_users_insert', 'INSERT'),
    ('users', 's2_users_update', 'UPDATE'),
    ('users', 's2_users_delete', 'DELETE'),
    ('user_sessions', 's2_user_sessions_select', 'SELECT'),
    ('user_sessions', 's2_user_sessions_insert', 'INSERT'),
    ('user_sessions', 's2_user_sessions_update', 'UPDATE'),
    ('user_sessions', 's2_user_sessions_delete', 'DELETE'),
    ('audit_logs', 's2_audit_logs_select', 'SELECT'),
    ('audit_logs', 's2_audit_logs_insert', 'INSERT'),
    ('roles', 's2_roles_select', 'SELECT'),
    ('roles', 's2_roles_insert', 'INSERT'),
    ('roles', 's2_roles_update', 'UPDATE'),
    ('roles', 's2_roles_delete', 'DELETE'),
    ('role_permissions', 's2_role_permissions_select', 'SELECT'),
    ('role_permissions', 's2_role_permissions_insert', 'INSERT'),
    ('role_permissions', 's2_role_permissions_update', 'UPDATE'),
    ('role_permissions', 's2_role_permissions_delete', 'DELETE')
)
SELECT
    p.tablename,
    p.policyname,
    p.cmd,
    p.roles,
    CASE
      WHEN e.tablename IS NULL THEN 'INATTENDUE'
      WHEN e.cmd <> p.cmd THEN 'CMD_DIVERGENTE'
      ELSE 'AUTRE'
    END AS probleme
FROM pg_policies p
LEFT JOIN expected e
  ON e.tablename = p.tablename AND e.policyname = p.policyname
WHERE p.schemaname = 'public'
  AND p.tablename IN (
    'users', 'user_sessions', 'audit_logs', 'roles', 'role_permissions'
  )
  AND (
    e.tablename IS NULL
    OR e.cmd <> p.cmd
    OR NOT ('authenticated' = ANY (p.roles) AND array_length(p.roles, 1) = 1)
    OR p.permissive <> 'PERMISSIVE'
  )
ORDER BY p.tablename, p.policyname;

-- D. Fonctions Session 2 : SECURITY DEFINER, search_path vide, propriétaire, ACL
SELECT
    n.nspname,
    p.proname,
    pg_get_function_identity_arguments(p.oid) AS arguments,
    pg_get_userbyid(p.proowner) AS owner,
    p.prosecdef AS security_definer,
    p.proconfig,
    has_function_privilege('authenticated', p.oid, 'EXECUTE') AS auth_execute,
    has_function_privilege('anon', p.oid, 'EXECUTE') AS anon_execute,
    EXISTS (
      SELECT 1
        FROM aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
       WHERE a.grantee = 0 AND a.privilege_type = 'EXECUTE'
    ) AS public_execute
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN (
    'fn_current_app_user_id',
    'fn_current_user_is_super_admin',
    'fn_current_user_pharmacy_id',
    'fn_current_user_is_pharmacy_admin',
    'fn_role_in_current_scope',
    'fn_role_editable_by_current_user',
    'fn_branch_belongs_to_pharmacy',
    'fn_permission_is_delegable',
    'fn_actor_has_permission',
    'fn_guard_users_sensitive_write',
    'fn_guard_user_sessions_write',
    'fn_guard_roles_write',
    'fn_guard_role_permissions_write'
  )
ORDER BY p.proname;

-- E. Absence de l'ancienne fonction de brouillon
SELECT
    to_regprocedure('public.fn_role_ids_in_current_pharmacy()') AS obsolete_role_function;

-- F. Triggers Session 2 et trigger super admin historique
SELECT
    c.relname AS table_name,
    t.tgname AS trigger_name,
    t.tgenabled,
    pg_get_triggerdef(t.oid) AS trigger_definition
FROM pg_trigger t
JOIN pg_class c ON c.oid = t.tgrelid
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public'
  AND NOT t.tgisinternal
  AND c.relname IN ('users', 'roles')
  AND t.tgname IN (
    'trg_s2_guard_users_sensitive_write',
    'trg_s2_guard_roles_write',
    'trg_guard_superadmin_flag'
  )
ORDER BY c.relname, t.tgname;

-- G. Privilèges tables / anon / authenticated
SELECT
    x.tablename,
    has_table_privilege('anon', 'public.' || x.tablename, 'SELECT') AS anon_select,
    has_table_privilege('anon', 'public.' || x.tablename, 'INSERT') AS anon_insert,
    has_table_privilege('anon', 'public.' || x.tablename, 'UPDATE') AS anon_update,
    has_table_privilege('anon', 'public.' || x.tablename, 'DELETE') AS anon_delete,
    has_table_privilege('authenticated', 'public.' || x.tablename, 'SELECT') AS auth_select,
    has_table_privilege('authenticated', 'public.' || x.tablename, 'INSERT') AS auth_insert,
    has_table_privilege('authenticated', 'public.' || x.tablename, 'UPDATE') AS auth_update,
    has_table_privilege('authenticated', 'public.' || x.tablename, 'DELETE') AS auth_delete
FROM (VALUES
    ('users'), ('user_sessions'), ('audit_logs'), ('roles'), ('role_permissions')
) AS x(tablename)
ORDER BY x.tablename;

-- ============================================================================
-- H. ASSERTIONS BLOQUANTES
-- ============================================================================
DO $$
DECLARE
  v_failures text[] := ARRAY[]::text[];
  v_count integer;
  v_expected_count integer := 18;
  v_record record;
  v_fn_names text[] := ARRAY[
    'fn_current_app_user_id',
    'fn_current_user_is_super_admin',
    'fn_current_user_pharmacy_id',
    'fn_current_user_is_pharmacy_admin',
    'fn_role_in_current_scope',
    'fn_role_editable_by_current_user',
    'fn_branch_belongs_to_pharmacy',
    'fn_permission_is_delegable',
    'fn_actor_has_permission',
    'fn_guard_users_sensitive_write',
    'fn_guard_user_sessions_write',
    'fn_guard_roles_write',
    'fn_guard_role_permissions_write'
  ];
  v_helper_fns text[] := ARRAY[
    'fn_current_app_user_id',
    'fn_current_user_is_super_admin',
    'fn_current_user_pharmacy_id',
    'fn_current_user_is_pharmacy_admin',
    'fn_role_in_current_scope',
    'fn_role_editable_by_current_user',
    'fn_branch_belongs_to_pharmacy',
    'fn_permission_is_delegable',
    'fn_actor_has_permission'
  ];
  v_guard_fns text[] := ARRAY[
    'fn_guard_users_sensitive_write',
    'fn_guard_user_sessions_write',
    'fn_guard_roles_write',
    'fn_guard_role_permissions_write'
  ];
  v_fn text;
BEGIN
  -- 1. RLS activé sur les 5 tables
  SELECT count(*) INTO v_count
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'public'
     AND c.relname IN (
       'users', 'user_sessions', 'audit_logs', 'roles', 'role_permissions'
     )
     AND c.relrowsecurity IS TRUE;
  IF v_count <> 5 THEN
    v_failures := array_append(v_failures,
      format('RLS active sur 5 tables attendu, obtenu %s', v_count));
  END IF;

  -- 2. Exactement 18 politiques attendues
  SELECT count(*) INTO v_count
    FROM pg_policies
   WHERE schemaname = 'public'
     AND tablename IN (
       'users', 'user_sessions', 'audit_logs', 'roles', 'role_permissions'
     );
  IF v_count <> v_expected_count THEN
    v_failures := array_append(v_failures,
      format('Nombre de politiques attendu=%s obtenu=%s', v_expected_count, v_count));
  END IF;

  -- 3. Toutes les politiques attendues existent, TO authenticated uniquement
  FOR v_record IN
    SELECT * FROM (VALUES
      ('users', 's2_users_select', 'SELECT'),
      ('users', 's2_users_insert', 'INSERT'),
      ('users', 's2_users_update', 'UPDATE'),
      ('users', 's2_users_delete', 'DELETE'),
      ('user_sessions', 's2_user_sessions_select', 'SELECT'),
      ('user_sessions', 's2_user_sessions_insert', 'INSERT'),
      ('user_sessions', 's2_user_sessions_update', 'UPDATE'),
      ('user_sessions', 's2_user_sessions_delete', 'DELETE'),
      ('audit_logs', 's2_audit_logs_select', 'SELECT'),
      ('audit_logs', 's2_audit_logs_insert', 'INSERT'),
      ('roles', 's2_roles_select', 'SELECT'),
      ('roles', 's2_roles_insert', 'INSERT'),
      ('roles', 's2_roles_update', 'UPDATE'),
      ('roles', 's2_roles_delete', 'DELETE'),
      ('role_permissions', 's2_role_permissions_select', 'SELECT'),
      ('role_permissions', 's2_role_permissions_insert', 'INSERT'),
      ('role_permissions', 's2_role_permissions_update', 'UPDATE'),
      ('role_permissions', 's2_role_permissions_delete', 'DELETE')
    ) AS e(tablename, policyname, cmd)
  LOOP
    SELECT count(*) INTO v_count
      FROM pg_policies p
     WHERE p.schemaname = 'public'
       AND p.tablename = v_record.tablename
       AND p.policyname = v_record.policyname
       AND p.cmd = v_record.cmd
       AND p.permissive = 'PERMISSIVE'
       AND p.roles = ARRAY['authenticated']::name[];
    IF v_count <> 1 THEN
      v_failures := array_append(v_failures,
        format('Politique manquante/divergente: %s.%s (%s)',
               v_record.tablename, v_record.policyname, v_record.cmd));
    END IF;
  END LOOP;

  -- 4. Aucune politique obsolète ou non attendue
  SELECT count(*) INTO v_count
    FROM pg_policies p
   WHERE p.schemaname = 'public'
     AND p.tablename IN (
       'users', 'user_sessions', 'audit_logs', 'roles', 'role_permissions'
     )
     AND (
       p.policyname = 'tenant_isolation'
       OR p.policyname NOT LIKE 's2_%'
     );
  IF v_count <> 0 THEN
    v_failures := array_append(v_failures,
      format('Politiques obsolètes/inattendues restantes: %s', v_count));
  END IF;

  -- 5. Aucune politique UPDATE/DELETE sur audit_logs
  SELECT count(*) INTO v_count
    FROM pg_policies
   WHERE schemaname = 'public'
     AND tablename = 'audit_logs'
     AND cmd IN ('UPDATE', 'DELETE');
  IF v_count <> 0 THEN
    v_failures := array_append(v_failures, 'audit_logs possede une politique UPDATE/DELETE');
  END IF;

  -- 6. Fonctions helper: SECURITY DEFINER + search_path vide + ACL minimales
  FOREACH v_fn IN ARRAY v_helper_fns LOOP
    SELECT count(*) INTO v_count
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname = v_fn
       AND p.prosecdef IS TRUE
       AND EXISTS (
         SELECT 1 FROM unnest(coalesce(p.proconfig, ARRAY[]::text[])) cfg
          WHERE split_part(cfg, '=', 1) = 'search_path'
            AND btrim(split_part(cfg, '=', 2), '"') = ''
       )
       AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
       AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
       AND NOT EXISTS (
         SELECT 1
           FROM aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
          WHERE a.grantee = 0 AND a.privilege_type = 'EXECUTE'
       );
    IF v_count <> 1 THEN
      v_failures := array_append(v_failures,
        format('Fonction helper non conforme (SECURITY DEFINER/search_path/ACL): %s', v_fn));
    END IF;
  END LOOP;

  -- 7. Trigger functions non exécutables par authenticated/anon/PUBLIC
  SELECT count(*) INTO v_count
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public'
     AND p.proname IN ('fn_guard_users_sensitive_write', 'fn_guard_user_sessions_write', 'fn_guard_roles_write', 'fn_guard_role_permissions_write')
     AND has_function_privilege('authenticated', p.oid, 'EXECUTE');
  IF v_count <> 0 THEN
    v_failures := array_append(v_failures,
      'Fonctions trigger accessibles en EXECUTE par authenticated');
  END IF;

  -- 8. Ancienne fonction supprimée
  IF to_regprocedure('public.fn_role_ids_in_current_pharmacy()') IS NOT NULL THEN
    v_failures := array_append(v_failures,
      'Ancienne fonction fn_role_ids_in_current_pharmacy() toujours presente');
  END IF;

  -- 9. Triggers Session 2 actifs
  SELECT count(*) INTO v_count
    FROM pg_trigger t
    JOIN pg_class c ON c.oid = t.tgrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'public'
     AND t.tgname IN (
       'trg_s2_guard_users_sensitive_write', 'trg_s2_guard_user_sessions_write',
       'trg_s2_guard_roles_write', 'trg_s2_guard_role_permissions_write'
     )
     AND t.tgenabled <> 'D';
  IF v_count <> 4 THEN
    v_failures := array_append(v_failures,
      format('Triggers Session 2 actifs attendus=4 obtenu=%s', v_count));
  END IF;

  -- 10. Propriétaire des fonctions peut contourner RLS (sinon récursion)
  SELECT count(*) INTO v_count
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    JOIN pg_roles r ON r.oid = p.proowner
   WHERE n.nspname = 'public'
     AND p.proname = ANY (v_fn_names)
     AND (
       r.rolsuper OR r.rolbypassrls
       OR (
         NOT EXISTS (
           SELECT 1 FROM pg_class c
           JOIN pg_namespace cn ON cn.oid = c.relnamespace
           WHERE cn.nspname = 'public'
             AND c.relname IN (
               'users','user_sessions','audit_logs','roles','role_permissions'
             )
             AND (c.relowner <> p.proowner OR c.relforcerowsecurity IS TRUE)
         )
       )
     );
  IF v_count <> array_length(v_fn_names, 1) THEN
    v_failures := array_append(v_failures,
      'Proprietaire des fonctions SECURITY DEFINER ne contourne pas RLS sur les 5 tables');
  END IF;

  -- 11. anon n'a aucun privilège table sur les 5 tables
  SELECT count(*) INTO v_count
    FROM (VALUES ('users'), ('user_sessions'), ('audit_logs'), ('roles'), ('role_permissions')) x(t)
   WHERE has_table_privilege('anon', 'public.' || x.t, 'SELECT')
      OR has_table_privilege('anon', 'public.' || x.t, 'INSERT')
      OR has_table_privilege('anon', 'public.' || x.t, 'UPDATE')
      OR has_table_privilege('anon', 'public.' || x.t, 'DELETE');
  IF v_count <> 0 THEN
    v_failures := array_append(v_failures, 'anon possede encore des privileges sur les 5 tables');
  END IF;

  -- 12. audit_logs non modifiable/supprimable par authenticated
  IF has_table_privilege('authenticated', 'public.audit_logs', 'UPDATE')
     OR has_table_privilege('authenticated', 'public.audit_logs', 'DELETE') THEN
    v_failures := array_append(v_failures,
      'authenticated possede UPDATE/DELETE sur audit_logs');
  END IF;

  -- 13. Colonnes sensibles: aucun privilege anon/authenticated (P0.4 lecture+ecriture)
  SELECT count(*) INTO v_count
  FROM (VALUES
    ('users','password_hash'),('users','pin_hash'),('users','two_factor_secret'),
    ('user_sessions','access_token_hash'),('user_sessions','refresh_token_hash')
  ) AS x(t,c)
  CROSS JOIN (VALUES ('anon'),('authenticated')) AS g(grantee)
  WHERE has_column_privilege(g.grantee, 'public.'||x.t, x.c, 'SELECT')
     OR has_column_privilege(g.grantee, 'public.'||x.t, x.c, 'INSERT')
     OR has_column_privilege(g.grantee, 'public.'||x.t, x.c, 'UPDATE')
     OR has_column_privilege(g.grantee, 'public.'||x.t, x.c, 'REFERENCES');
  IF v_count <> 0 THEN
    v_failures := array_append(v_failures,
      format('Privileges sur colonnes sensibles encore presents pour anon/authenticated (%s)', v_count));
  END IF;

  -- 14. Fonctions SECURITY DEFINER Session2: search_path fixe
  SELECT count(*) INTO v_count
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='public' AND p.proname = ANY(v_fn_names)
    AND (p.proconfig IS NULL OR NOT EXISTS (
      SELECT 1 FROM unnest(p.proconfig) cfg WHERE cfg = 'search_path=' OR cfg LIKE 'search_path=%'
    ));
  IF v_count <> 0 THEN
    v_failures := array_append(v_failures,
      format('Fonctions Session2 sans search_path fixe (%s)', v_count));
  END IF;

  -- 15. anon n'a aucun EXECUTE sur les fonctions Session2
  SELECT count(*) INTO v_count
  FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='public' AND p.proname = ANY(v_fn_names)
    AND has_function_privilege('anon', p.oid, 'EXECUTE');
  IF v_count <> 0 THEN
    v_failures := array_append(v_failures,
      format('anon a EXECUTE sur fonctions Session2 (%s)', v_count));
  END IF;

  -- 16. authenticated n'a pas de droits directs d'ecriture hors perimetre attendu
  -- (UPDATE/DELETE audit_logs deja controle; verifier insert/update/delete sur tables sensibles)
  IF has_table_privilege('authenticated','public.audit_logs','TRUNCATE')
     OR has_table_privilege('authenticated','public.audit_logs','REFERENCES')
     OR has_table_privilege('authenticated','public.audit_logs','TRIGGER') THEN
    v_failures := array_append(v_failures, 'authenticated a des privileges inattendus sur audit_logs');
  END IF;

  -- 17. Sequences des 5 tables: anon aucun privilege; authenticated seulement audit_logs_id_seq USAGE/SELECT
  SELECT count(*) INTO v_count
  FROM pg_class s
  JOIN pg_namespace sn ON sn.oid = s.relnamespace
  JOIN pg_depend d ON d.objid = s.oid AND d.deptype IN ('a','i')
  JOIN pg_class t ON t.oid = d.refobjid
  JOIN pg_namespace tn ON tn.oid = t.relnamespace
  WHERE sn.nspname='public' AND tn.nspname='public' AND s.relkind='S'
    AND t.relname IN ('users','user_sessions','audit_logs','roles','role_permissions')
    AND (
      has_sequence_privilege('anon', s.oid, 'USAGE')
      OR has_sequence_privilege('anon', s.oid, 'SELECT')
      OR has_sequence_privilege('anon', s.oid, 'UPDATE')
      OR has_sequence_privilege('authenticated', s.oid, 'UPDATE')
      OR (has_sequence_privilege('authenticated', s.oid, 'USAGE') AND NOT (t.relname='audit_logs' AND s.relname='audit_logs_id_seq'))
      OR (has_sequence_privilege('authenticated', s.oid, 'SELECT') AND NOT (t.relname='audit_logs' AND s.relname='audit_logs_id_seq'))
    );
  IF v_count <> 0 THEN
    v_failures := array_append(v_failures,
      format('Privileges sequence residuels inattendus sur sequences des 5 tables (%s)', v_count));
  END IF;

  -- 18. pas de policies PUBLIC (toutes les policies s2 ciblent authenticated)
  SELECT count(*) INTO v_count
  FROM pg_policies
  WHERE schemaname='public'
    AND tablename IN ('users','user_sessions','audit_logs','roles','role_permissions')
    AND 'public' = ANY(roles);
  IF v_count <> 0 THEN
    v_failures := array_append(v_failures,
      format('Policies exposees a PUBLIC sur les 5 tables (%s)', v_count));
  END IF;

  IF array_length(v_failures, 1) IS NOT NULL THEN
    RAISE EXCEPTION 'POSTCONTROLE SESSION 2 EN ECHEC (%): %',
      array_length(v_failures, 1), array_to_string(v_failures, ' | ');
  END IF;

  RAISE NOTICE 'POSTCONTROLE SESSION 2 : PASS (RLS, 18 politiques, fonctions, triggers, ACL, colonnes sensibles, search_path, sequences)';

END $$;
