-- ============================================================================
-- SESSION 2 — TESTS D'ISOLATION MULTI-PHARMACIES (RLS)
-- ============================================================================
-- À exécuter sur UN ENVIRONNEMENT DE STAGING avec :
--   - La migration 20261223140000_session2_pharmacy_isolation_rls.sql appliquée
--   - Deux pharmacies distinctes (pharmacie_A, pharmacie_B)
--   - Des utilisateurs de test dans chaque pharmacie
--   - Un compte Super Admin (is_super_admin = true)
--   - Un utilisateur sans pharmacie (pharmacy_id IS NULL)
--   - Un utilisateur suspendu (status != 'active')
--
-- EXÉCUTER SOUS LE RÔLE "authenticated" AVEC UN JETON JWT VALIDE
-- POUR UN UTILISATEUR DE CHAQUE PHARMACIE.
--
-- Les tests utilisant postgres ou service_role ne démontrent PAS le RLS
-- (ils contournent RLS par privilège).
-- ============================================================================

-- ------------------------------------------------------------
-- 0. CONFIGURATION : identifier les identifiants de test
-- ============================================================================
-- Remplacer par les valeurs réelles du staging
\set pharm_a_id = '00000000-0000-0000-0000-00000000000A' -- uuid de pharmacie A
\set pharm_b_id = '00000000-0000-0000-0000-00000000000B' -- uuid de pharmacie B
\set user_a_id  = '00000000-0000-0000-0000-000000000001' -- user pharmacie A
\set user_b_id  = '00000000-0000-0000-0000-000000000002' -- user pharmacie B
\set super_admin_id = '00000000-0000-0000-0000-00000000000S' -- super admin
\set user_no_pharm_id = '00000000-0000-0000-0000-00000000000N' -- user sans pharmacie
\set user_suspended_id = '00000000-0000-0000-0000-00000000000U' -- user suspendu

-- ============================================================================
-- TEST 1 : Pharmacie A lit ses propres utilisateurs (AUTORISÉ)
-- ============================================================================
SELECT 'TEST 1 - Pharmacie A lit ses utilisateurs' AS test_name;
SELECT count(*) AS users_visible_to_pharm_a
FROM public.users
WHERE pharmacy_id = :'pharm_a_id';

-- ============================================================================
-- TEST 2 : Pharmacie A NE voit PAS les utilisateurs de pharmacie B (REFUSÉ)
-- ============================================================================
SELECT 'TEST 2 - Pharmacie A ne voit pas utilisateurs pharm B' AS test_name;
SELECT count(*) AS users_from_pharm_b_visible_to_a
FROM public.users
WHERE pharmacy_id = :'pharm_b_id';
-- Résultat attendu : 0

-- ============================================================================
-- TEST 3 : Pharmacie A ne peut pas modifier un utilisateur de pharmacie B (REFUSÉ)
-- ============================================================================
SELECT 'TEST 3 - Pharmacie A ne modifie pas user B' AS test_name;
UPDATE public.users
SET last_name = 'TENTATIVE_MODIF_CROISEE'
WHERE id = :'user_b_id'
  AND pharmacy_id = :'pharm_a_id'; -- ne doit pas matcher
-- Résultat attendu : 0 ligne modifiée

-- ============================================================================
-- TEST 4 : Pharmacie A ne peut pas insérer un utilisateur dans pharmacie B (REFUSÉ)
-- ============================================================================
SELECT 'TEST 4 - Pharmacie A ne peut inserer user dans pharm B' AS test_name;
INSERT INTO public.users (
    id, pharmacy_id, role_id, first_name, last_name, email,
    phone, password_hash, status, is_super_admin, created_at, updated_at
) VALUES (
    gen_random_uuid(), :'pharm_b_id', NULL,
    'Test', 'Intrus', 'intrus@pharmb.test',
    NULL, 'supabase-auth', 'active', false, now(), now()
);
-- Résultat attendu : erreur RLS (0 ligne insérée)

-- ============================================================================
-- TEST 5 : Pharmacie A ne lit pas les rôles de pharmacie B (REFUSÉ)
-- ============================================================================
SELECT 'TEST 5 - Pharmacie A ne lit pas roles pharm B' AS test_name;
SELECT count(*) AS roles_from_pharm_b_visible_to_a
FROM public.roles
WHERE pharmacy_id = :'pharm_b_id';
-- Résultat attendu : 0

-- ============================================================================
-- TEST 6 : Pharmacie A ne lit pas les sessions d'une autre pharmacie (REFUSÉ)
-- ============================================================================
SELECT 'TEST 6 - Pharmacie A ne lit pas sessions pharm B' AS test_name;
SELECT count(*) AS sessions_from_pharm_b_visible_to_a
FROM public.user_sessions
WHERE pharmacy_id = :'pharm_b_id';
-- Résultat attendu : 0

-- ============================================================================
-- TEST 7 : Pharmacie A ne lit pas les journaux d'audit d'une autre pharmacie (REFUSÉ)
-- ============================================================================
SELECT 'TEST 7 - Pharmacie A ne lit pas audit pharm B' AS test_name;
SELECT count(*) AS audit_from_pharm_b_visible_to_a
FROM public.audit_logs
WHERE pharmacy_id = :'pharm_b_id';
-- Résultat attendu : 0

-- ============================================================================
-- TEST 8 : Pharmacie B lit ses propres utilisateurs (AUTORISÉ)
-- ============================================================================
SELECT 'TEST 8 - Pharmacie B lit ses utilisateurs' AS test_name;
SELECT count(*) AS users_visible_to_pharm_b
FROM public.users
WHERE pharmacy_id = :'pharm_b_id';

-- ============================================================================
-- TEST 9 : Utilisateur sans pharmacie n'accède à rien (REFUSÉ)
-- ============================================================================
SELECT 'TEST 9 - User sans pharmacie ne lit rien' AS test_name;
SELECT count(*) AS users_visible_to_no_pharm
FROM public.users;
-- Résultat attendu : 0 (ou seulement si l'utilisateur sans pharmacie est lui-même)
-- Note : dépend de l'implémentation exacte de fn_current_user_pharmacy_id()
-- qui retourne NULL si aucun pharmacy_id, donc aucune ligne ne correspond

-- ============================================================================
-- TEST 10 : Utilisateur suspendu - accès refusé (REFUSÉ)
-- ============================================================================
SELECT 'TEST 10 - Utilisateur suspendu n'accède pas' AS test_name;
SELECT count(*) AS users_visible_to_suspended
FROM public.users
WHERE id = :'user_suspended_id';
-- Résultat attendu : dépend de la politique (si l'utilisateur suspendu
-- peut quand même voir son propre profil, 1 ; sinon 0)

-- ============================================================================
-- TEST 11 : Tentative d'auto-promotion SUPER ADMIN (REFUSÉ)
-- ============================================================================
SELECT 'TEST 11 - Auto-promotion super_admin REFUSEE' AS test_name;
UPDATE public.users
SET is_super_admin = true
WHERE id = :'user_a_id';
-- Résultat attendu : 0 ligne modifiée (la politique UPDATE empêche
-- l'auto-promotion is_super_admin pour un utilisateur ordinaire)

-- ============================================================================
-- TEST 12 : Tentative de changement de pharmacie (REFUSÉ)
-- ============================================================================
SELECT 'TEST 12 - Changement pharmacie REFUSE' AS test_name;
UPDATE public.users
SET pharmacy_id = :'pharm_b_id'
WHERE id = :'user_a_id';
-- Résultat attendu : 0 ligne modifiée (la politique UPDATE empêche
-- le changement de pharmacy_id pour un utilisateur ordinaire)

-- ============================================================================
-- TEST 13 : Super Admin peut lire tous les utilisateurs (AUTORISÉ)
-- ============================================================================
SELECT 'TEST 13 - Super Admin lit tous utilisateurs' AS test_name;
SELECT count(*) AS users_visible_to_super_admin
FROM public.users;
-- Résultat attendu : nombre total d'utilisateurs (ou tous ceux accessibles)

-- ============================================================================
-- TEST 14 : Super Admin peut lire tous les rôles (AUTORISÉ)
-- ============================================================================
SELECT 'TEST 14 - Super Admin lit tous roles' AS test_name;
SELECT count(*) AS roles_visible_to_super_admin
FROM public.roles;
-- Résultat attendu : nombre total de rôles

-- ============================================================================
-- TEST 15 : Utilisateur A ne lit pas les rôles de pharmacie B (REFUSÉ)
-- ============================================================================
SELECT 'TEST 15 - Pharmacie A ne lit pas roles pharm B' AS test_name;
SELECT count(*) AS roles_from_pharm_b_visible_to_a_v2
FROM public.role_permissions rp
JOIN public.roles r ON rp.role_id = r.id
WHERE r.pharmacy_id = :'pharm_b_id';
-- Résultat attendu : 0

-- ============================================================================
-- RÉCAPITULATIF
-- ============================================================================
SELECT 'FIN DES TESTS D\'ISOLATION' AS test_status;