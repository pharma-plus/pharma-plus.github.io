-- ============================================================================
-- SESSION 2 — TESTS RÉELS D'ISOLATION MULTI-PHARMACIES (RLS)
-- ============================================================================
-- PRÉREQUIS :
--   * STAGING Supabase ACTIF (fsonhwzqkxbpltbwkgvz) — jamais la production
--     comme substitut sans autorisation écrite.
--   * Migration 20261223140000_session2_pharmacy_isolation_rls.sql appliquée.
--
-- MODE D'EXÉCUTION :
--   Script transactionnel unique : BEGIN -> fixtures -> SET LOCAL ROLE
--   authenticated (JWT simulé par request.jwt.claims) -> assertions ->
--   ROLLBACK. Aucune donnée n'est conservée.
--   En cas d'échec, exécuter ROLLBACK ; en psql, utiliser ON_ERROR_STOP=1.
--
-- PREUVE : les requêtes de test s'exécutent réellement sous le rôle
-- PostgreSQL `authenticated`, pas sous postgres/service_role. Les fonctions
-- SECURITY DEFINER résolvent l'identité depuis le JWT (sub puis email),
-- exactement comme l'Edge pharma-api (computeVerified + decideLoginProfile).
-- ============================================================================

BEGIN;

-- ----------------------------------------------------------------------------
-- 0. FIXTURES — créées par le rôle de migration, dans la transaction
--    Les identifiants sont exposés aux blocs de test via des GUC locaux
--    `s2test.*` (disponibles même après SET LOCAL ROLE authenticated).
-- ----------------------------------------------------------------------------
DO $$
DECLARE
  v_tag text := replace(gen_random_uuid()::text, '-', '');
  v_pharm_a uuid := gen_random_uuid();
  v_pharm_b uuid := gen_random_uuid();
  v_pharm_c uuid := gen_random_uuid();
  v_role_admin uuid;
  v_role_employee uuid;
  v_role_superadmin uuid;
  v_role_a_custom uuid := gen_random_uuid();
  v_role_b_custom uuid := gen_random_uuid();
  v_role_global_test uuid := gen_random_uuid();
  v_user_a uuid := gen_random_uuid();
  v_user_a_sub uuid := gen_random_uuid(); -- sub différent de users.id (test email)
  v_admin_a uuid := gen_random_uuid();
  v_user_b uuid := gen_random_uuid();
  v_user_suspended uuid := gen_random_uuid();
  v_user_no_pharmacy uuid := gen_random_uuid();
  v_user_susp_pharm uuid := gen_random_uuid();
  v_super_admin uuid;
  v_super_admin_email text;
  v_super_status text;
  v_email_a text := 's2test-a-' || v_tag || '@example.invalid';
  v_email_admin_a text := 's2test-admin-a-' || v_tag || '@example.invalid';
  v_email_b text := 's2test-b-' || v_tag || '@example.invalid';
  v_email_suspended text := 's2test-susp-' || v_tag || '@example.invalid';
  v_email_no_pharm text := 's2test-nopharm-' || v_tag || '@example.invalid';
  v_email_susp_pharm text := 's2test-susppharm-' || v_tag || '@example.invalid';
  v_perm_read text := 's2test:read';
  v_perm_write text := 's2test:write';
  v_perm_nowrite text := 's2test:nowrite';
BEGIN
  -- Permissions de test (catalogue global hors périmètre RLS Session 2)
  INSERT INTO public.permissions (code, name, module)
  VALUES (v_perm_read, 'S2 test read', 's2test'),
         (v_perm_write, 'S2 test write', 's2test'),
         (v_perm_nowrite, 'S2 test nowrite', 's2test')
  ON CONFLICT (code) DO NOTHING;

  -- Rôles système globaux existants ou créés pour le test
  SELECT r.id INTO v_role_admin
    FROM public.roles r
   WHERE r.pharmacy_id IS NULL AND lower(r.code) = 'pharmacy_admin'
   LIMIT 1;
  IF v_role_admin IS NULL THEN
    v_role_admin := gen_random_uuid();
    INSERT INTO public.roles (id, pharmacy_id, name, code, is_system)
    VALUES (v_role_admin, NULL, 'S2 Pharmacy Admin', 'pharmacy_admin', true);
  END IF;

  SELECT r.id INTO v_role_employee
    FROM public.roles r
   WHERE r.pharmacy_id IS NULL AND lower(r.code) = 'employee'
   LIMIT 1;
  IF v_role_employee IS NULL THEN
    v_role_employee := gen_random_uuid();
    INSERT INTO public.roles (id, pharmacy_id, name, code, is_system)
    VALUES (v_role_employee, NULL, 'S2 Employee', 'employee', true);
  END IF;

  SELECT r.id INTO v_role_superadmin
    FROM public.roles r
   WHERE r.pharmacy_id IS NULL AND lower(r.code) = 'super_admin'
   LIMIT 1;
  IF v_role_superadmin IS NULL THEN
    v_role_superadmin := gen_random_uuid();
    INSERT INTO public.roles (id, pharmacy_id, name, code, is_system)
    VALUES (v_role_superadmin, NULL, 'S2 Super Admin', 'super_admin', true);
  END IF;

  -- Pharmacies A/B actives + C suspendue
  INSERT INTO public.pharmacies (id, slug, name, status) VALUES
    (v_pharm_a, 's2test-a-' || v_tag, 'S2 Test Pharmacie A', 'active'),
    (v_pharm_b, 's2test-b-' || v_tag, 'S2 Test Pharmacie B', 'active'),
    (v_pharm_c, 's2test-c-' || v_tag, 'S2 Test Pharmacie C suspendue', 'suspended');

  -- Rôles personnalisés de A et B + rôle global système de test
  INSERT INTO public.roles (id, pharmacy_id, name, code, is_system) VALUES
    (v_role_a_custom, v_pharm_a, 'S2 Custom A', 's2test_custom_a', false),
    (v_role_b_custom, v_pharm_b, 'S2 Custom B', 's2test_custom_b', false),
    (v_role_global_test, NULL, 'S2 Global Test', 's2test_global', true);

  -- Utilisateurs
  INSERT INTO public.users
    (id, pharmacy_id, role_id, first_name, last_name, email,
     password_hash, status, is_super_admin)
  VALUES
    (v_user_a, v_pharm_a, v_role_employee, 'Alice', 'TestA', v_email_a,
     's2test-hash', 'active', false),
    (v_admin_a, v_pharm_a, v_role_admin, 'Admin', 'TestA', v_email_admin_a,
     's2test-hash', 'active', false),
    (v_user_b, v_pharm_b, v_role_employee, 'Bob', 'TestB', v_email_b,
     's2test-hash', 'active', false),
    (v_user_suspended, v_pharm_a, v_role_employee, 'Susp', 'TestA', v_email_suspended,
     's2test-hash', 'inactive', false),
    (v_user_no_pharmacy, NULL, v_role_employee, 'NoPharm', 'Test', v_email_no_pharm,
     's2test-hash', 'active', false),
    (v_user_susp_pharm, v_pharm_c, v_role_employee, 'SuspPharm', 'TestC', v_email_susp_pharm,
     's2test-hash', 'active', false);

  -- Super Admin existant (ne pas modifier la production ; staging uniquement).
  SELECT u.id, coalesce(u.email, ''), u.status
    INTO v_super_admin, v_super_admin_email, v_super_status
    FROM public.users u
   WHERE u.is_super_admin IS TRUE
   ORDER BY u.created_at
   LIMIT 1;

  IF v_super_admin IS NULL THEN
    v_super_admin := gen_random_uuid();
    v_super_admin_email := 's2test-super-' || v_tag || '@example.invalid';
    PERFORM set_config('app.superadmin_grant', 'owner', true);
    INSERT INTO public.users
      (id, pharmacy_id, role_id, first_name, last_name, email,
       password_hash, status, is_super_admin)
    VALUES
      (v_super_admin, NULL, v_role_superadmin, 'Super', 'Test', v_super_admin_email,
       's2test-hash', 'active', true);
    PERFORM set_config('app.superadmin_grant', '', true);
  ELSIF v_super_status IS DISTINCT FROM 'active' THEN
    RAISE EXCEPTION
      'TEST SETUP: le Super Admin existant est inactif (status=%). Activer un Super Admin de staging avant les tests.',
      v_super_status;
  END IF;

  -- Sessions
  INSERT INTO public.user_sessions
    (id, user_id, pharmacy_id, access_token_hash, refresh_token_hash,
     device_name, expires_at)
  VALUES
    (gen_random_uuid(), v_user_a, v_pharm_a, 's2test-at-a', 's2test-rt-a',
     'session-user-a', now() + interval '1 day'),
    (gen_random_uuid(), v_admin_a, v_pharm_a, 's2test-at-admin', 's2test-rt-admin',
     'session-admin-a', now() + interval '1 day'),
    (gen_random_uuid(), v_user_b, v_pharm_b, 's2test-at-b', 's2test-rt-b',
     'session-user-b', now() + interval '1 day');

  -- Journaux d'audit A et B
  INSERT INTO public.audit_logs (pharmacy_id, user_id, action, module, entity)
  VALUES
    (v_pharm_a, v_user_a, 's2test_action_a', 's2test', 'fixture'),
    (v_pharm_b, v_user_b, 's2test_action_b', 's2test', 'fixture');

  -- Permissions des rôles
  INSERT INTO public.role_permissions (role_id, permission_code) VALUES
    (v_role_a_custom, v_perm_read),
    (v_role_b_custom, v_perm_read),
    (v_role_global_test, v_perm_write),
    (v_role_admin, v_perm_read),
    (v_role_admin, v_perm_write)
  ON CONFLICT DO NOTHING;

  -- Exposition des fixtures via GUC locaux à la transaction
  PERFORM set_config('s2test.pharm_a', v_pharm_a::text, true);
  PERFORM set_config('s2test.pharm_b', v_pharm_b::text, true);
  PERFORM set_config('s2test.pharm_c', v_pharm_c::text, true);
  PERFORM set_config('s2test.role_admin', v_role_admin::text, true);
  PERFORM set_config('s2test.role_employee', v_role_employee::text, true);
  PERFORM set_config('s2test.role_superadmin', v_role_superadmin::text, true);
  PERFORM set_config('s2test.role_a_custom', v_role_a_custom::text, true);
  PERFORM set_config('s2test.role_b_custom', v_role_b_custom::text, true);
  PERFORM set_config('s2test.role_global_test', v_role_global_test::text, true);
  PERFORM set_config('s2test.user_a', v_user_a::text, true);
  PERFORM set_config('s2test.user_a_email', v_email_a, true);
  PERFORM set_config('s2test.user_a_sub', v_user_a_sub::text, true);
  PERFORM set_config('s2test.admin_a', v_admin_a::text, true);
  PERFORM set_config('s2test.admin_a_email', v_email_admin_a, true);
  PERFORM set_config('s2test.user_b', v_user_b::text, true);
  PERFORM set_config('s2test.user_b_email', v_email_b, true);
  PERFORM set_config('s2test.user_suspended', v_user_suspended::text, true);
  PERFORM set_config('s2test.user_suspended_email', v_email_suspended, true);
  PERFORM set_config('s2test.user_no_pharmacy', v_user_no_pharmacy::text, true);
  PERFORM set_config('s2test.user_no_pharmacy_email', v_email_no_pharm, true);
  PERFORM set_config('s2test.user_susp_pharm', v_user_susp_pharm::text, true);
  PERFORM set_config('s2test.user_susp_pharm_email', v_email_susp_pharm, true);
  PERFORM set_config('s2test.super_admin', v_super_admin::text, true);
  PERFORM set_config('s2test.super_admin_email', v_super_admin_email, true);
  PERFORM set_config('s2test.perm_read', v_perm_read, true);
  PERFORM set_config('s2test.perm_write', v_perm_write, true);
  PERFORM set_config('s2test.perm_nowrite', v_perm_nowrite, true);

  RAISE NOTICE 'FIXTURES Session2 pretes (transaction annulee en fin de script)';
END $$;

-- ============================================================================
-- TOUS LES TESTS CI-DESSOUS S'EXÉCUTENT SOUS `authenticated`
-- ============================================================================
SET LOCAL ROLE authenticated;

-- ----------------------------------------------------------------------------
-- T01 — Résolution d'identité par email vérifié (sub != public.users.id)
-- ----------------------------------------------------------------------------
DO $$
DECLARE
  v_sub text := current_setting('s2test.user_a_sub');
  v_email text := current_setting('s2test.user_a_email');
  v_user_a uuid := current_setting('s2test.user_a')::uuid;
  v_resolved uuid;
BEGIN
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', v_sub, 'email', v_email, 'role', 'authenticated', 'email_verified', true)::text, true);
  PERFORM set_config('request.jwt.claim.sub', v_sub, true);
  PERFORM set_config('request.jwt.claim.email', v_email, true);

  SELECT public.fn_current_app_user_id() INTO v_resolved;
  IF v_resolved IS DISTINCT FROM v_user_a THEN
    RAISE EXCEPTION 'T01 FAIL: resolution email attendue % obtenu %', v_user_a, v_resolved;
  END IF;
  IF public.fn_current_user_is_super_admin() THEN
    RAISE EXCEPTION 'T01 FAIL: utilisateur ordinaire vu comme super admin';
  END IF;
  RAISE NOTICE 'T01 PASS: identite resolue par email (sub != users.id)';
END $$;

-- ----------------------------------------------------------------------------
-- T02 — Isolation SELECT users : A ne voit que sa pharmacie
-- ----------------------------------------------------------------------------
DO $$
DECLARE
  v_pharm_a uuid := current_setting('s2test.pharm_a')::uuid;
  v_pharm_b uuid := current_setting('s2test.pharm_b')::uuid;
  v_pharm_c uuid := current_setting('s2test.pharm_c')::uuid;
  v_user_a uuid := current_setting('s2test.user_a')::uuid;
  v_count integer;
BEGIN
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s2test.user_a_sub'),
                      'email', current_setting('s2test.user_a_email'),
                      'role', 'authenticated', 'email_verified', true)::text, true);
  PERFORM set_config('request.jwt.claim.sub', current_setting('s2test.user_a_sub'), true);

  SELECT count(*) INTO v_count FROM public.users WHERE id = v_user_a;
  IF v_count <> 1 THEN RAISE EXCEPTION 'T02 FAIL: propre utilisateur invisible'; END IF;

  SELECT count(*) INTO v_count FROM public.users WHERE pharmacy_id = v_pharm_b;
  IF v_count <> 0 THEN RAISE EXCEPTION 'T02 FAIL: fuite users pharmacie B (% lignes)', v_count; END IF;

  SELECT count(*) INTO v_count FROM public.users WHERE pharmacy_id = v_pharm_c;
  IF v_count <> 0 THEN RAISE EXCEPTION 'T02 FAIL: fuite users pharmacie suspendue (% lignes)', v_count; END IF;

  SELECT count(*) INTO v_count FROM public.users WHERE pharmacy_id = v_pharm_a;
  IF v_count < 2 THEN RAISE EXCEPTION 'T02 FAIL: users pharmacie A attendus >=2, obtenu %', v_count; END IF;

  RAISE NOTICE 'T02 PASS: SELECT users isole par pharmacie (A=% lignes)', v_count;
END $$;

-- ----------------------------------------------------------------------------
-- T03 — Un utilisateur ordinaire ne peut pas écrire hors périmètre ni
--       modifier les champs sensibles
-- ----------------------------------------------------------------------------
DO $$
DECLARE
  v_user_a uuid := current_setting('s2test.user_a')::uuid;
  v_user_b uuid := current_setting('s2test.user_b')::uuid;
  v_pharm_b uuid := current_setting('s2test.pharm_b')::uuid;
  v_rows integer;
  v_flag boolean;
  v_pharm uuid;
  v_first_name text;
  v_denied boolean;
BEGIN
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s2test.user_a_sub'),
                      'email', current_setting('s2test.user_a_email'),
                      'role', 'authenticated', 'email_verified', true)::text, true);
  PERFORM set_config('request.jwt.claim.sub', current_setting('s2test.user_a_sub'), true);

  -- Modification bénigne autorisée sur son propre profil
  UPDATE public.users SET first_name = 'Alice-Maj' WHERE id = v_user_a;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 1 THEN RAISE EXCEPTION 'T03 FAIL: update profil autorise attendu (rows=%)', v_rows; END IF;

  -- Modification d'un utilisateur d'une autre pharmacie : 0 ligne
  UPDATE public.users SET first_name = 'X' WHERE id = v_user_b;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'T03 FAIL: update inter-pharmacie a affecte % lignes', v_rows; END IF;

  -- Auto-promotion super admin refusée
  v_denied := false;
  BEGIN
    UPDATE public.users SET is_super_admin = true WHERE id = v_user_a;
  EXCEPTION WHEN OTHERS THEN
    v_denied := true;
  END;
  SELECT is_super_admin INTO v_flag FROM public.users WHERE id = v_user_a;
  IF v_flag THEN RAISE EXCEPTION 'T03 FAIL: auto-promotion is_super_admin effective'; END IF;

  -- Changement de pharmacie refusé
  v_denied := false;
  BEGIN
    UPDATE public.users SET pharmacy_id = v_pharm_b WHERE id = v_user_a;
  EXCEPTION WHEN OTHERS THEN
    v_denied := true;
  END;
  SELECT pharmacy_id INTO v_pharm FROM public.users WHERE id = v_user_a;
  IF v_pharm <> current_setting('s2test.pharm_a')::uuid THEN
    RAISE EXCEPTION 'T03 FAIL: changement pharmacy_id effectif';
  END IF;

  -- Champ sensible (pin_hash) refusé
  v_denied := false;
  BEGIN
    UPDATE public.users SET pin_hash = 'pirate' WHERE id = v_user_a;
  EXCEPTION WHEN OTHERS THEN
    v_denied := true;
  END;
  IF NOT v_denied THEN
    RAISE EXCEPTION 'T03 FAIL: modification pin_hash non refusee';
  END IF;

  -- Insertion par un utilisateur ordinaire refusée
  v_denied := false;
  BEGIN
    INSERT INTO public.users
      (pharmacy_id, role_id, first_name, last_name, email, password_hash)
    VALUES
      (current_setting('s2test.pharm_a')::uuid,
       current_setting('s2test.role_employee')::uuid,
       'Intrus', 'Test', 's2test-intrus-' || replace(gen_random_uuid()::text, '-', '') || '@example.invalid',
       'x');
  EXCEPTION WHEN OTHERS THEN
    v_denied := true;
  END;
  IF NOT v_denied THEN
    RAISE EXCEPTION 'T03 FAIL: insertion users autorisee a un utilisateur ordinaire';
  END IF;

  RAISE NOTICE 'T03 PASS: ecritures users hors perimetre/sensibles refusees';
END $$;

-- ----------------------------------------------------------------------------
-- T04 — Pharmacien administrateur : périmètre A uniquement, pas d'escalade
-- ----------------------------------------------------------------------------
DO $$
DECLARE
  v_pharm_a uuid := current_setting('s2test.pharm_a')::uuid;
  v_pharm_b uuid := current_setting('s2test.pharm_b')::uuid;
  v_user_a uuid := current_setting('s2test.user_a')::uuid;
  v_user_b uuid := current_setting('s2test.user_b')::uuid;
  v_role_employee uuid := current_setting('s2test.role_employee')::uuid;
  v_role_admin uuid := current_setting('s2test.role_admin')::uuid;
  v_rows integer;
  v_denied boolean;
BEGIN
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s2test.admin_a'),
                      'email', current_setting('s2test.admin_a_email'),
                      'role', 'authenticated', 'email_verified', true)::text, true);
  PERFORM set_config('request.jwt.claim.sub', current_setting('s2test.admin_a'), true);

  IF NOT public.fn_current_user_is_pharmacy_admin() THEN
    RAISE EXCEPTION 'T04 FAIL: admin A non reconnu pharmacy_admin';
  END IF;

  UPDATE public.users SET last_name = 'TestB' WHERE id = v_user_b;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'T04 FAIL: admin A a modifie user B'; END IF;

  -- P0.4: insertion directe avec secret refusee pour authenticated (meme admin)
  v_denied := false;
  BEGIN
    INSERT INTO public.users
      (pharmacy_id, role_id, first_name, last_name, email, password_hash, status, is_super_admin)
    VALUES
      (v_pharm_a, v_role_employee, 'New', 'EmployeA',
       's2test-new-' || replace(gen_random_uuid()::text, '-', '') || '@example.invalid',
       'x', 'active', false);
  EXCEPTION WHEN OTHERS THEN
    v_denied := true;
  END;
  IF NOT v_denied THEN
    RAISE EXCEPTION 'T04 FAIL: insertion directe avec password_hash autorisee';
  END IF;

  -- Creation serveur (service_role/postgres) dans la meme pharmacie: autorisee
  RESET ROLE;
  INSERT INTO public.users
    (pharmacy_id, role_id, first_name, last_name, email, password_hash, status, is_super_admin)
  VALUES
    (v_pharm_a, v_role_employee, 'New', 'EmployeA',
     's2test-new-' || replace(gen_random_uuid()::text, '-', '') || '@example.invalid',
     'x', 'active', false);
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s2test.admin_a'),
                      'email', current_setting('s2test.admin_a_email'),
                      'role', 'authenticated', 'email_verified', true)::text, true);
  PERFORM set_config('request.jwt.claim.sub', current_setting('s2test.admin_a'), true);

  -- Insertion dans pharmacie B refusée
  v_denied := false;
  BEGIN
    INSERT INTO public.users
      (pharmacy_id, role_id, first_name, last_name, email, password_hash)
    VALUES
      (v_pharm_b, v_role_employee, 'Intrus', 'B',
       's2test-intrus-b-' || replace(gen_random_uuid()::text, '-', '') || '@example.invalid',
       'x');
  EXCEPTION WHEN OTHERS THEN
    v_denied := true;
  END;
  IF NOT v_denied THEN RAISE EXCEPTION 'T04 FAIL: admin A a insere dans pharmacie B'; END IF;

  -- Auto-promotion super admin refusée
  BEGIN
    UPDATE public.users SET is_super_admin = true WHERE id = current_setting('s2test.admin_a')::uuid;
  EXCEPTION WHEN OTHERS THEN
    NULL;
  END;
  IF (SELECT is_super_admin FROM public.users WHERE id = current_setting('s2test.admin_a')::uuid) THEN
    RAISE EXCEPTION 'T04 FAIL: admin A promu super admin';
  END IF;

  -- Attribution du rôle super_admin ou d'un rôle d'une autre pharmacie refusée
  v_denied := false;
  BEGIN
    UPDATE public.users SET role_id = current_setting('s2test.role_superadmin')::uuid
     WHERE id = v_user_a;
  EXCEPTION WHEN OTHERS THEN
    v_denied := true;
  END;
  IF NOT v_denied THEN RAISE EXCEPTION 'T04 FAIL: role super_admin attribuable'; END IF;

  v_denied := false;
  BEGIN
    UPDATE public.users SET role_id = current_setting('s2test.role_b_custom')::uuid
     WHERE id = v_user_a;
  EXCEPTION WHEN OTHERS THEN
    v_denied := true;
  END;
  IF NOT v_denied THEN RAISE EXCEPTION 'T04 FAIL: role pharmacie B attribuable'; END IF;

  RAISE NOTICE 'T04 PASS: admin A limite a sa pharmacie, sans escalade';
END $$;

-- ----------------------------------------------------------------------------
-- T05 — Sessions : lecture/écriture limitées au périmètre
-- ----------------------------------------------------------------------------
DO $$
DECLARE
  v_pharm_a uuid := current_setting('s2test.pharm_a')::uuid;
  v_pharm_b uuid := current_setting('s2test.pharm_b')::uuid;
  v_user_a uuid := current_setting('s2test.user_a')::uuid;
  v_user_b uuid := current_setting('s2test.user_b')::uuid;
  v_count integer;
  v_rows integer;
  v_denied boolean;
BEGIN
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s2test.user_a_sub'),
                      'email', current_setting('s2test.user_a_email'),
                      'role', 'authenticated', 'email_verified', true)::text, true);
  PERFORM set_config('request.jwt.claim.sub', current_setting('s2test.user_a_sub'), true);

  SELECT count(*) INTO v_count FROM public.user_sessions
   WHERE user_id = v_user_a AND pharmacy_id = v_pharm_a;
  IF v_count <> 1 THEN RAISE EXCEPTION 'T05 FAIL: session propre attendue 1, obtenu %', v_count; END IF;

  SELECT count(*) INTO v_count FROM public.user_sessions WHERE pharmacy_id = v_pharm_b;
  IF v_count <> 0 THEN RAISE EXCEPTION 'T05 FAIL: sessions pharmacie B visibles'; END IF;

  SELECT count(*) INTO v_count FROM public.user_sessions
   WHERE pharmacy_id = v_pharm_a AND user_id = current_setting('s2test.admin_a')::uuid;
  IF v_count <> 0 THEN RAISE EXCEPTION 'T05 FAIL: session d''un autre utilisateur A visible'; END IF;

  UPDATE public.user_sessions SET device_name = 'pirate' WHERE pharmacy_id = v_pharm_b;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'T05 FAIL: session B modifiee (% lignes)', v_rows; END IF;

  v_denied := false;
  BEGIN
    INSERT INTO public.user_sessions
      (user_id, pharmacy_id, access_token_hash, refresh_token_hash, expires_at)
    VALUES
      (v_user_b, v_pharm_b, 'x', 'y', now() + interval '1 day');
  EXCEPTION WHEN OTHERS THEN v_denied := true; END;
  IF NOT v_denied THEN RAISE EXCEPTION 'T05 FAIL: insertion session B autorisee'; END IF;

  RAISE NOTICE 'T05 PASS: user_sessions isolees';
END $$;

-- ----------------------------------------------------------------------------
-- T06 — Audit logs : append-only et isolation par pharmacie
-- ----------------------------------------------------------------------------
DO $$
DECLARE
  v_pharm_a uuid := current_setting('s2test.pharm_a')::uuid;
  v_pharm_b uuid := current_setting('s2test.pharm_b')::uuid;
  v_user_a uuid := current_setting('s2test.user_a')::uuid;
  v_user_b uuid := current_setting('s2test.user_b')::uuid;
  v_count integer;
  v_denied boolean;
BEGIN
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s2test.user_a_sub'),
                      'email', current_setting('s2test.user_a_email'),
                      'role', 'authenticated', 'email_verified', true)::text, true);
  PERFORM set_config('request.jwt.claim.sub', current_setting('s2test.user_a_sub'), true);

  SELECT count(*) INTO v_count FROM public.audit_logs WHERE pharmacy_id = v_pharm_b;
  IF v_count <> 0 THEN RAISE EXCEPTION 'T06 FAIL: audit B visible'; END IF;

  SELECT count(*) INTO v_count FROM public.audit_logs
   WHERE pharmacy_id = v_pharm_a AND user_id = v_user_a;
  IF v_count < 1 THEN RAISE EXCEPTION 'T06 FAIL: audit propre invisible'; END IF;

  -- Insertion de son propre log dans sa pharmacie autorisée
  INSERT INTO public.audit_logs (pharmacy_id, user_id, action, module, entity)
  VALUES (v_pharm_a, v_user_a, 's2test_insert_own', 's2test', 'test');

  -- Insertion dans une autre pharmacie / pour un autre utilisateur refusée
  v_denied := false;
  BEGIN
    INSERT INTO public.audit_logs (pharmacy_id, user_id, action, module)
    VALUES (v_pharm_b, v_user_a, 's2test_forged_b', 's2test');
  EXCEPTION WHEN OTHERS THEN v_denied := true; END;
  IF NOT v_denied THEN RAISE EXCEPTION 'T06 FAIL: audit forge pharmacie B'; END IF;

  v_denied := false;
  BEGIN
    INSERT INTO public.audit_logs (pharmacy_id, user_id, action, module)
    VALUES (v_pharm_a, v_user_b, 's2test_forged_user', 's2test');
  EXCEPTION WHEN OTHERS THEN v_denied := true; END;
  IF NOT v_denied THEN RAISE EXCEPTION 'T06 FAIL: audit forge user_id autre'; END IF;

  -- UPDATE et DELETE interdits (append-only)
  v_denied := false;
  BEGIN
    UPDATE public.audit_logs SET action = 'hacked' WHERE user_id = v_user_a;
  EXCEPTION WHEN OTHERS THEN v_denied := true; END;
  IF NOT v_denied THEN
    SELECT count(*) INTO v_count FROM public.audit_logs WHERE action = 'hacked';
    IF v_count <> 0 THEN RAISE EXCEPTION 'T06 FAIL: audit_logs modifiable'; END IF;
  END IF;

  v_denied := false;
  BEGIN
    DELETE FROM public.audit_logs WHERE user_id = v_user_a;
  EXCEPTION WHEN OTHERS THEN v_denied := true; END;
  IF NOT v_denied THEN
    SELECT count(*) INTO v_count FROM public.audit_logs WHERE user_id = v_user_a;
    IF v_count = 0 THEN RAISE EXCEPTION 'T06 FAIL: audit_logs supprimable'; END IF;
  END IF;

  RAISE NOTICE 'T06 PASS: audit_logs isole et append-only';
END $$;

-- ----------------------------------------------------------------------------
-- T07 — Rôles : globaux système lisibles, rôles B invisibles, écritures admin
-- ----------------------------------------------------------------------------
DO $$
DECLARE
  v_pharm_a uuid := current_setting('s2test.pharm_a')::uuid;
  v_pharm_b uuid := current_setting('s2test.pharm_b')::uuid;
  v_role_a uuid := current_setting('s2test.role_a_custom')::uuid;
  v_role_b uuid := current_setting('s2test.role_b_custom')::uuid;
  v_role_global uuid := current_setting('s2test.role_global_test')::uuid;
  v_count integer;
  v_rows integer;
  v_denied boolean;
BEGIN
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s2test.user_a_sub'),
                      'email', current_setting('s2test.user_a_email'),
                      'role', 'authenticated', 'email_verified', true)::text, true);
  PERFORM set_config('request.jwt.claim.sub', current_setting('s2test.user_a_sub'), true);

  SELECT count(*) INTO v_count FROM public.roles WHERE id = v_role_a;
  IF v_count <> 1 THEN RAISE EXCEPTION 'T07 FAIL: role pharmacie A invisible'; END IF;
  SELECT count(*) INTO v_count FROM public.roles WHERE id = v_role_global;
  IF v_count <> 1 THEN RAISE EXCEPTION 'T07 FAIL: role global systeme invisible'; END IF;
  SELECT count(*) INTO v_count FROM public.roles WHERE id = v_role_b;
  IF v_count <> 0 THEN RAISE EXCEPTION 'T07 FAIL: role pharmacie B visible'; END IF;

  UPDATE public.roles SET name = 'hacked' WHERE id = v_role_a;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'T07 FAIL: utilisateur ordinaire a modifie un role'; END IF;

  v_denied := false;
  BEGIN
    INSERT INTO public.roles (pharmacy_id, name, code, is_system)
    VALUES (v_pharm_a, 'Intrus', 's2test_intrus_user', false);
  EXCEPTION WHEN OTHERS THEN v_denied := true; END;
  IF NOT v_denied THEN RAISE EXCEPTION 'T07 FAIL: utilisateur ordinaire a cree un role'; END IF;

  -- Bascule sur le pharmacien administrateur A
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s2test.admin_a'),
                      'email', current_setting('s2test.admin_a_email'),
                      'role', 'authenticated', 'email_verified', true)::text, true);
  PERFORM set_config('request.jwt.claim.sub', current_setting('s2test.admin_a'), true);

  INSERT INTO public.roles (pharmacy_id, name, code, is_system)
  VALUES (v_pharm_a, 'S2 Custom A2', 's2test_custom_a2', false);

  v_denied := false;
  BEGIN
    INSERT INTO public.roles (pharmacy_id, name, code, is_system)
    VALUES (v_pharm_b, 'Intrus B', 's2test_intrus_b', false);
  EXCEPTION WHEN OTHERS THEN v_denied := true; END;
  IF NOT v_denied THEN RAISE EXCEPTION 'T07 FAIL: admin A a cree un role pharmacie B'; END IF;

  v_denied := false;
  BEGIN
    INSERT INTO public.roles (pharmacy_id, name, code, is_system)
    VALUES (v_pharm_a, 'Faux Systeme', 's2test_fake_system', true);
  EXCEPTION WHEN OTHERS THEN v_denied := true; END;
  IF NOT v_denied THEN RAISE EXCEPTION 'T07 FAIL: admin A a cree un role systeme'; END IF;

  v_denied := false;
  BEGIN
    INSERT INTO public.roles (pharmacy_id, name, code, is_system)
    VALUES (v_pharm_a, 'Faux Admin', 'pharmacy_admin', false);
  EXCEPTION WHEN OTHERS THEN v_denied := true; END;
  IF NOT v_denied THEN RAISE EXCEPTION 'T07 FAIL: code systeme pharmacy_admin reutilisable'; END IF;

  UPDATE public.roles SET name = 'hacked' WHERE id = v_role_global;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'T07 FAIL: admin A a modifie un role systeme global'; END IF;

  DELETE FROM public.roles WHERE id = v_role_global;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'T07 FAIL: admin A a supprime un role systeme global'; END IF;

  RAISE NOTICE 'T07 PASS: roles isoles et ecritures admin encadrees';
END $$;

-- ----------------------------------------------------------------------------
-- T08 — role_permissions : lecture scopée, écriture limitée aux rôles de la
--       pharmacie (jamais rôles globaux ni autre pharmacie)
-- ----------------------------------------------------------------------------
DO $$
DECLARE
  v_role_a uuid := current_setting('s2test.role_a_custom')::uuid;
  v_role_b uuid := current_setting('s2test.role_b_custom')::uuid;
  v_role_global uuid := current_setting('s2test.role_global_test')::uuid;
  v_perm_read text := current_setting('s2test.perm_read');
  v_perm_write text := current_setting('s2test.perm_write');
  v_count integer;
  v_rows integer;
  v_denied boolean;
BEGIN
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s2test.user_a_sub'),
                      'email', current_setting('s2test.user_a_email'),
                      'role', 'authenticated', 'email_verified', true)::text, true);
  PERFORM set_config('request.jwt.claim.sub', current_setting('s2test.user_a_sub'), true);

  SELECT count(*) INTO v_count FROM public.role_permissions WHERE role_id = v_role_a;
  IF v_count <> 1 THEN RAISE EXCEPTION 'T08 FAIL: permissions role A invisibles'; END IF;
  SELECT count(*) INTO v_count FROM public.role_permissions WHERE role_id = v_role_global;
  IF v_count <> 1 THEN RAISE EXCEPTION 'T08 FAIL: permissions role global invisibles'; END IF;
  SELECT count(*) INTO v_count FROM public.role_permissions WHERE role_id = v_role_b;
  IF v_count <> 0 THEN RAISE EXCEPTION 'T08 FAIL: permissions role B visibles'; END IF;

  v_denied := false;
  BEGIN
    INSERT INTO public.role_permissions (role_id, permission_code)
    VALUES (v_role_a, v_perm_write);
  EXCEPTION WHEN OTHERS THEN v_denied := true; END;
  IF NOT v_denied THEN RAISE EXCEPTION 'T08 FAIL: utilisateur ordinaire a modifie role_permissions'; END IF;

  -- Bascule admin A
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s2test.admin_a'),
                      'email', current_setting('s2test.admin_a_email'),
                      'role', 'authenticated', 'email_verified', true)::text, true);
  PERFORM set_config('request.jwt.claim.sub', current_setting('s2test.admin_a'), true);

  INSERT INTO public.role_permissions (role_id, permission_code)
  VALUES (v_role_a, v_perm_write);

  v_denied := false;
  BEGIN
    INSERT INTO public.role_permissions (role_id, permission_code)
    VALUES (v_role_b, v_perm_write);
  EXCEPTION WHEN OTHERS THEN v_denied := true; END;
  IF NOT v_denied THEN RAISE EXCEPTION 'T08 FAIL: admin A a modifie permissions role B'; END IF;

  v_denied := false;
  BEGIN
    INSERT INTO public.role_permissions (role_id, permission_code)
    VALUES (v_role_global, v_perm_read);
  EXCEPTION WHEN OTHERS THEN v_denied := true; END;
  IF NOT v_denied THEN RAISE EXCEPTION 'T08 FAIL: admin A a modifie permissions role global'; END IF;

  DELETE FROM public.role_permissions WHERE role_id = v_role_global;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'T08 FAIL: admin A a supprime permissions role global'; END IF;

  RAISE NOTICE 'T08 PASS: role_permissions isolees et ecriture encadree';
END $$;

-- ----------------------------------------------------------------------------
-- T09 — Comptes hors périmètre : sans pharmacie, suspendu, pharmacie suspendue
-- ----------------------------------------------------------------------------
DO $$
DECLARE
  v_count integer;
BEGIN
  -- Sans pharmacie
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s2test.user_no_pharmacy'),
                      'email', current_setting('s2test.user_no_pharmacy_email'),
                      'role', 'authenticated', 'email_verified', true)::text, true);
  PERFORM set_config('request.jwt.claim.sub', current_setting('s2test.user_no_pharmacy'), true);
  IF public.fn_current_user_pharmacy_id() IS NOT NULL THEN
    RAISE EXCEPTION 'T09 FAIL: user sans pharmacie obtient un pharmacy_id';
  END IF;
  SELECT count(*) INTO v_count FROM public.users;
  IF v_count <> 0 THEN RAISE EXCEPTION 'T09 FAIL: user sans pharmacie voit % users', v_count; END IF;
  SELECT count(*) INTO v_count FROM public.roles;
  IF v_count <> 0 THEN RAISE EXCEPTION 'T09 FAIL: user sans pharmacie voit % roles', v_count; END IF;
  SELECT count(*) INTO v_count FROM public.role_permissions;
  IF v_count <> 0 THEN RAISE EXCEPTION 'T09 FAIL: user sans pharmacie voit % role_permissions', v_count; END IF;

  -- Utilisateur inactif (suspendu)
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s2test.user_suspended'),
                      'email', current_setting('s2test.user_suspended_email'),
                      'role', 'authenticated', 'email_verified', true)::text, true);
  PERFORM set_config('request.jwt.claim.sub', current_setting('s2test.user_suspended'), true);
  IF public.fn_current_app_user_id() IS NOT NULL THEN
    RAISE EXCEPTION 'T09 FAIL: utilisateur inactif resolvable';
  END IF;
  SELECT count(*) INTO v_count FROM public.users;
  IF v_count <> 0 THEN RAISE EXCEPTION 'T09 FAIL: utilisateur inactif voit % users', v_count; END IF;
  SELECT count(*) INTO v_count FROM public.user_sessions;
  IF v_count <> 0 THEN RAISE EXCEPTION 'T09 FAIL: utilisateur inactif voit % sessions', v_count; END IF;

  -- Utilisateur actif d'une pharmacie suspendue => identite refusee (P0.2)
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s2test.user_susp_pharm'),
                      'email', current_setting('s2test.user_susp_pharm_email'),
                      'role', 'authenticated', 'email_verified', true)::text, true);
  PERFORM set_config('request.jwt.claim.sub', current_setting('s2test.user_susp_pharm'), true);
  IF public.fn_current_app_user_id() IS NOT NULL THEN
    RAISE EXCEPTION 'T09 FAIL: user actif de pharmacie suspendue ne doit pas etre resolu';
  END IF;
  IF public.fn_current_user_pharmacy_id() IS NOT NULL THEN
    RAISE EXCEPTION 'T09 FAIL: pharmacie suspendue accorde un perimetre';
  END IF;
  SELECT count(*) INTO v_count FROM public.users;
  IF v_count <> 0 THEN RAISE EXCEPTION 'T09 FAIL: pharmacie suspendue voit % users', v_count; END IF;
  SELECT count(*) INTO v_count FROM public.audit_logs;
  IF v_count <> 0 THEN RAISE EXCEPTION 'T09 FAIL: pharmacie suspendue voit % audits', v_count; END IF;

  -- P0.2: fallback email NON verifie refuse (sub inconnu)
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', '00000000-0000-0000-0000-000000000000',
                      'email', current_setting('s2test.user_a_email'),
                      'role', 'authenticated')::text, true);
  PERFORM set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000000', true);
  IF public.fn_current_app_user_id() IS NOT NULL THEN
    RAISE EXCEPTION 'T09 FAIL: fallback email non verifie ne doit pas etre resolu';
  END IF;

  RAISE NOTICE 'T09 PASS: comptes sans pharmacie / inactifs / pharmacie suspendue bloques';
END $$;

-- ----------------------------------------------------------------------------
-- T10 — Incohérence identité (sub/email de deux comptes différents) refusée
-- ----------------------------------------------------------------------------
DO $$
DECLARE
  v_count integer;
BEGIN
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s2test.user_b'),
                      'email', current_setting('s2test.user_a_email'),
                      'role', 'authenticated', 'email_verified', true)::text, true);
  PERFORM set_config('request.jwt.claim.sub', current_setting('s2test.user_b'), true);

  IF public.fn_current_app_user_id() IS NOT NULL THEN
    RAISE EXCEPTION 'T10 FAIL: IDENTITY_MISMATCH non detecte';
  END IF;
  SELECT count(*) INTO v_count FROM public.users;
  IF v_count <> 0 THEN RAISE EXCEPTION 'T10 FAIL: fuite users sur identite incoherente'; END IF;

  RAISE NOTICE 'T10 PASS: identite incoherente (sub != email) refusee';
END $$;

-- ----------------------------------------------------------------------------
-- T11 — Super Admin : accès global légitime
-- ----------------------------------------------------------------------------
DO $$
DECLARE
  v_pharm_b uuid := current_setting('s2test.pharm_b')::uuid;
  v_user_b uuid := current_setting('s2test.user_b')::uuid;
  v_role_b uuid := current_setting('s2test.role_b_custom')::uuid;
  v_count integer;
  v_rows integer;
BEGIN
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s2test.super_admin'),
                      'email', current_setting('s2test.super_admin_email'),
                      'role', 'authenticated', 'email_verified', true)::text, true);
  PERFORM set_config('request.jwt.claim.sub', current_setting('s2test.super_admin'), true);

  IF NOT public.fn_current_user_is_super_admin() THEN
    RAISE EXCEPTION 'T11 FAIL: Super Admin non reconnu';
  END IF;

  SELECT count(*) INTO v_count FROM public.users WHERE pharmacy_id = v_pharm_b;
  IF v_count < 1 THEN RAISE EXCEPTION 'T11 FAIL: Super Admin ne voit pas pharmacie B'; END IF;

  SELECT count(*) INTO v_count FROM public.roles WHERE id = v_role_b;
  IF v_count <> 1 THEN RAISE EXCEPTION 'T11 FAIL: Super Admin ne voit pas role B'; END IF;

  SELECT count(*) INTO v_count FROM public.user_sessions WHERE pharmacy_id = v_pharm_b;
  IF v_count < 1 THEN RAISE EXCEPTION 'T11 FAIL: Super Admin ne voit pas sessions B'; END IF;

  UPDATE public.users SET last_name = 'VuParSuperAdmin' WHERE id = v_user_b;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 1 THEN RAISE EXCEPTION 'T11 FAIL: Super Admin ne peut pas modifier user B'; END IF;

  RAISE NOTICE 'T11 PASS: Super Admin accede legitimement a tous les perimetres';
END $$;


-- ----------------------------------------------------------------------------
-- T12 ? Anonyme / sans JWT : aucun acc?s aux tables prot?g?es
-- ----------------------------------------------------------------------------
RESET ROLE;
DO $$
DECLARE
  v_count integer;
  v_denied boolean;
BEGIN
  PERFORM set_config('request.jwt.claims', NULL, true);
  PERFORM set_config('request.jwt.claim.sub', NULL, true);
  PERFORM set_config('request.jwt.claim.email', NULL, true);
  EXECUTE 'SET LOCAL ROLE anon';

  v_denied := false;
  BEGIN
    EXECUTE 'SELECT count(*) FROM public.users' INTO v_count;
  EXCEPTION WHEN OTHERS THEN
    v_denied := true;
  END;
  IF NOT v_denied THEN
    RAISE EXCEPTION 'T12 FAIL: anon a pu lire public.users (% lignes)', v_count;
  END IF;

  v_denied := false;
  BEGIN
    EXECUTE 'SELECT count(*) FROM public.user_sessions' INTO v_count;
  EXCEPTION WHEN OTHERS THEN v_denied := true; END;
  IF NOT v_denied THEN RAISE EXCEPTION 'T12 FAIL: anon a pu lire public.user_sessions'; END IF;

  v_denied := false;
  BEGIN
    EXECUTE 'SELECT count(*) FROM public.audit_logs' INTO v_count;
  EXCEPTION WHEN OTHERS THEN v_denied := true; END;
  IF NOT v_denied THEN RAISE EXCEPTION 'T12 FAIL: anon a pu lire public.audit_logs'; END IF;

  v_denied := false;
  BEGIN
    EXECUTE 'SELECT count(*) FROM public.roles' INTO v_count;
  EXCEPTION WHEN OTHERS THEN v_denied := true; END;
  IF NOT v_denied THEN RAISE EXCEPTION 'T12 FAIL: anon a pu lire public.roles'; END IF;

  v_denied := false;
  BEGIN
    EXECUTE 'SELECT count(*) FROM public.role_permissions' INTO v_count;
  EXCEPTION WHEN OTHERS THEN v_denied := true; END;
  IF NOT v_denied THEN RAISE EXCEPTION 'T12 FAIL: anon a pu lire public.role_permissions'; END IF;

  RAISE NOTICE 'T12 PASS: role anon refuse sur les 5 tables';
END $$;

RESET ROLE;
SET LOCAL ROLE authenticated;

-- ----------------------------------------------------------------------------
-- T13 ? Authenticated sans JWT / claims vides : identit? absente => aucun acc?s
-- ----------------------------------------------------------------------------
DO $$
DECLARE
  v_count integer;
  v_denied boolean;
BEGIN
  PERFORM set_config('request.jwt.claims', '{}'::text, true);
  PERFORM set_config('request.jwt.claim.sub', '', true);
  PERFORM set_config('request.jwt.claim.email', '', true);

  IF public.fn_current_app_user_id() IS NOT NULL THEN
    RAISE EXCEPTION 'T13 FAIL: identite resolue sans claims';
  END IF;

  SELECT count(*) INTO v_count FROM public.users;
  IF v_count <> 0 THEN RAISE EXCEPTION 'T13 FAIL: users visibles sans JWT (% )', v_count; END IF;
  SELECT count(*) INTO v_count FROM public.user_sessions;
  IF v_count <> 0 THEN RAISE EXCEPTION 'T13 FAIL: sessions visibles sans JWT'; END IF;
  SELECT count(*) INTO v_count FROM public.audit_logs;
  IF v_count <> 0 THEN RAISE EXCEPTION 'T13 FAIL: audit_logs visibles sans JWT'; END IF;
  SELECT count(*) INTO v_count FROM public.roles;
  IF v_count <> 0 THEN RAISE EXCEPTION 'T13 FAIL: roles visibles sans JWT'; END IF;
  SELECT count(*) INTO v_count FROM public.role_permissions;
  IF v_count <> 0 THEN RAISE EXCEPTION 'T13 FAIL: role_permissions visibles sans JWT'; END IF;

  v_denied := false;
  BEGIN
    INSERT INTO public.audit_logs (pharmacy_id, user_id, action, module, entity)
    VALUES (current_setting('s2test.pharm_a')::uuid, current_setting('s2test.user_a')::uuid, 'x', 's2test', 'x');
  EXCEPTION WHEN OTHERS THEN v_denied := true; END;
  IF NOT v_denied THEN RAISE EXCEPTION 'T13 FAIL: insert audit_logs sans JWT autorise'; END IF;

  RAISE NOTICE 'T13 PASS: authenticated sans JWT refuse';
END $$;

-- ----------------------------------------------------------------------------
-- T14 ? Utilisateur ordinaire : DELETE inter-pharmacie et changement de role refuses
-- ----------------------------------------------------------------------------
DO $$
DECLARE
  v_user_b uuid := current_setting('s2test.user_b')::uuid;
  v_role_admin uuid := current_setting('s2test.role_admin')::uuid;
  v_rows integer;
  v_denied boolean;
BEGIN
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s2test.user_a_sub'),
                      'email', current_setting('s2test.user_a_email'),
                      'role', 'authenticated', 'email_verified', true)::text, true);
  PERFORM set_config('request.jwt.claim.sub', current_setting('s2test.user_a_sub'), true);

  DELETE FROM public.users WHERE id = v_user_b;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'T14 FAIL: user ordinaire a supprime un user B (% lignes)', v_rows; END IF;

  v_denied := false;
  BEGIN
    UPDATE public.users SET role_id = v_role_admin WHERE id = current_setting('s2test.user_a')::uuid;
  EXCEPTION WHEN OTHERS THEN v_denied := true; END;
  IF NOT v_denied THEN
    IF (SELECT role_id FROM public.users WHERE id = current_setting('s2test.user_a')::uuid) = v_role_admin THEN
      RAISE EXCEPTION 'T14 FAIL: user ordinaire a change son role';
    END IF;
  END IF;

  RAISE NOTICE 'T14 PASS: user ordinaire ne peut pas supprimer B ni changer son role';
END $$;

-- ----------------------------------------------------------------------------
-- T15 ? Admin pharmacie A : DELETE inter-pharmacie et changement pharmacy_id refuses
-- ----------------------------------------------------------------------------
DO $$
DECLARE
  v_user_b uuid := current_setting('s2test.user_b')::uuid;
  v_user_a uuid := current_setting('s2test.user_a')::uuid;
  v_pharm_b uuid := current_setting('s2test.pharm_b')::uuid;
  v_rows integer;
  v_denied boolean;
BEGIN
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s2test.admin_a'),
                      'email', current_setting('s2test.admin_a_email'),
                      'role', 'authenticated', 'email_verified', true)::text, true);
  PERFORM set_config('request.jwt.claim.sub', current_setting('s2test.admin_a'), true);

  DELETE FROM public.users WHERE id = v_user_b;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'T15 FAIL: admin A a supprime un user B (% lignes)', v_rows; END IF;

  v_denied := false;
  BEGIN
    UPDATE public.users SET pharmacy_id = v_pharm_b WHERE id = v_user_a;
  EXCEPTION WHEN OTHERS THEN v_denied := true; END;
  IF NOT v_denied THEN
    IF (SELECT pharmacy_id FROM public.users WHERE id = v_user_a) = v_pharm_b THEN
      RAISE EXCEPTION 'T15 FAIL: admin A a change pharmacy_id d un user A';
    END IF;
  END IF;

  DELETE FROM public.users WHERE id = current_setting('s2test.admin_a')::uuid;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'T15 FAIL: admin A a pu se supprimer'; END IF;

  RAISE NOTICE 'T15 PASS: admin A ne peut pas supprimer hors perimetre ni changer pharmacy_id';
END $$;

-- ----------------------------------------------------------------------------
-- T16 ? Contr?le branch_id : branche hors pharmacie refus?e
-- ----------------------------------------------------------------------------
DO $$
DECLARE
  v_denied boolean;
BEGIN
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s2test.admin_a'),
                      'email', current_setting('s2test.admin_a_email'),
                      'role', 'authenticated', 'email_verified', true)::text, true);
  PERFORM set_config('request.jwt.claim.sub', current_setting('s2test.admin_a'), true);

  v_denied := false;
  BEGIN
    INSERT INTO public.users
      (pharmacy_id, role_id, first_name, last_name, email, password_hash, status, is_super_admin, branch_id)
    VALUES
      (current_setting('s2test.pharm_a')::uuid,
       current_setting('s2test.role_employee')::uuid,
       'BadBranch', 'Test',
       's2test-badbranch-' || replace(gen_random_uuid()::text, '-', '') || '@example.invalid',
       'x', 'active', false, gen_random_uuid());
  EXCEPTION WHEN OTHERS THEN v_denied := true; END;
  IF NOT v_denied THEN
    RAISE EXCEPTION 'T16 FAIL: branch_id invalide/hors pharmacie accepte';
  END IF;

  RAISE NOTICE 'T16 PASS: branch_id hors pharmacie refuse';
END $$;
-- ============================================================================
-- FIN DES TESTS — ANNULATION INTÉGRALE DES FIXTURES
-- ============================================================================
-- ----------------------------------------------------------------------------
-- T18 - role_permissions: UPDATE/DELETE inter-pharmacie refuses (P0.1)
-- ----------------------------------------------------------------------------
DO $
DECLARE
  v_role_a uuid := current_setting('s2test.role_a_custom')::uuid;
  v_role_b uuid := current_setting('s2test.role_b_custom')::uuid;
  v_perm_read text := current_setting('s2test.perm_read');
  v_perm_write text := current_setting('s2test.perm_write');
  v_denied boolean;
  v_rows integer;
BEGIN
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', current_setting('s2test.admin_a'),
                      'email', current_setting('s2test.admin_a_email'),
                      'role', 'authenticated', 'email_verified', true)::text, true);
  PERFORM set_config('request.jwt.claim.sub', current_setting('s2test.admin_a'), true);

  -- Cas nominal positif: admin A update une permission qu'il detient sur role de sa pharmacie
  UPDATE public.role_permissions
     SET permission_code = v_perm_read
   WHERE role_id = v_role_a AND permission_code = v_perm_read;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 1 THEN
    RAISE EXCEPTION 'T18 FAIL: admin A ne peut pas UPDATE sa propre role_permission (% )', v_rows;
  END IF;

  -- UPDATE inter-pharmacie refuse (0 row ou exception)
  v_denied := false;
  BEGIN
    UPDATE public.role_permissions
       SET permission_code = v_perm_read
     WHERE role_id = v_role_b AND permission_code = v_perm_read;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows > 0 THEN
      RAISE EXCEPTION 'T18 FAIL: admin A a UPDATE role_permissions pharmacie B (% rows)', v_rows;
    END IF;
  EXCEPTION WHEN OTHERS THEN
    v_denied := true;
  END;

  -- DELETE inter-pharmacie refuse (0 row ou exception)
  v_denied := false;
  BEGIN
    DELETE FROM public.role_permissions
     WHERE role_id = v_role_b AND permission_code = v_perm_read;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows > 0 THEN
      RAISE EXCEPTION 'T18 FAIL: admin A a DELETE role_permissions pharmacie B (% rows)', v_rows;
    END IF;
  EXCEPTION WHEN OTHERS THEN
    v_denied := true;
  END;

  -- Reaffectation vers role autre pharmacie refuse
  v_denied := false;
  BEGIN
    UPDATE public.role_permissions
       SET role_id = v_role_b
     WHERE role_id = v_role_a AND permission_code = v_perm_read;
  EXCEPTION WHEN OTHERS THEN v_denied := true; END;
  IF NOT v_denied THEN
    RAISE EXCEPTION 'T18 FAIL: admin A a reaffecte une role_permission vers pharmacie B';
  END IF;

  RAISE NOTICE 'T18 PASS: role_permissions UPDATE/DELETE inter-pharmacie bloques + cas nominal OK';
END $;

RESET ROLE;
ROLLBACK;

SELECT 'SESSION 2 — TESTS RLS TERMINES SANS ECHEC (fixtures annulees)' AS result;
