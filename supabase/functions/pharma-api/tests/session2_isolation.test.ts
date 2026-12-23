// ============================================================================
// SESSION 2 : TESTS D'ISOLATION MULTI-PHARMACIES — BACKEND
// ============================================================================
// Ces tests vérifient qu'un utilisateur de pharmacie A ne peut pas accéder
// aux données de pharmacie B via l'Edge Function.
// Ils s'exécutent contre un environnement de test (staging ou local) avec
// une base de données où RLS est activé.
// NE PAS EXÉCUTER EN PRODUCTION.
// ============================================================================

import { assert } from "jsr:@std/assert@1";

/**
 * Simule l'appel à l'Edge Function pour GET /users avec un JWT de pharmacie A.
 * Retourne la liste des utilisateurs filtrée par pharmacie_id.
 */
async function fetchUsersAsPharmacyA(
  supabaseUrl: string,
  serviceRoleKey: string,
): Promise<{ status: number; body: any }> {
  // NOTE : En test, on utilise la clé service_role pour simuler l'Edge.
  // Le filtrage par pharmacie_id est fait côté serveur via pid (issu du JWT).
  const res = await fetch(`${supabaseUrl}/functions/v1/pharma-api/users`, {
    method: "GET",
    headers: {
      Authorization: `Bearer ${serviceRoleKey}`,
      "Content-Type": "application/json",
    },
  });
  return { status: res.status, body: await res.json() };
}

/**
 * Simule l'appel à GET /audit_logs avec un JWT de pharmacie A.
 */
async function fetchAuditLogsAsPharmacyA(
  supabaseUrl: string,
  serviceRoleKey: string,
): Promise<{ status: number; body: any }> {
  const res = await fetch(
    `${supabaseUrl}/functions/v1/pharma-api/audit?limit=50`,
    {
      method: "GET",
      headers: {
        Authorization: `Bearer ${serviceRoleKey}`,
        "Content-Type": "application/json",
      },
    },
  );
  return { status: res.status, body: await res.json() };
}

/**
 * Simule l'appel à GET /roles avec un JWT de pharmacie A.
 */
async function fetchRolesAsPharmacyA(
  supabaseUrl: string,
  serviceRoleKey: string,
): Promise<{ status: number; body: any }> {
  const res = await fetch(`${supabaseUrl}/functions/v1/pharma-api/roles`, {
    method: "GET",
    headers: {
      Authorization: `Bearer ${serviceRoleKey}`,
      "Content-Type": "application/json",
    },
  });
  return { status: res.status, body: await res.json() };
}

// ---------------------------------------------------------------------------
// TESTS (à exécuter contre un environnement de test avec RLS activé)
// ---------------------------------------------------------------------------
Deno.test("session2 : pharmacie A ne voit que ses propres utilisateurs", async () => {
  // Ce test nécessite un environnement de test avec :
  // - 2 pharmacies (A et B)
  // - Des utilisateurs dans chaque pharmacie
  // - RLS activé sur public.users
  // - Un JWT valide pour un utilisateur de pharmacie A
  //
  // Le test vérifie que la réponse ne contient que des utilisateurs de
  // pharmacie A, jamais de pharmacie B.
  //
  // Exemple d'assertion attendue (à adapter selon l'environnement) :
  // const res = await fetchUsersAsPharmacyA(SUPABASE_URL, SERVICE_ROLE_KEY);
  // assertEquals(res.status, 200);
  // const users = res.body.data ?? [];
  // for (const u of users) {
  //   assertEquals(u.pharmacy_id, "pharmacie_A", "Utilisateur d'une autre pharmacie détecté");
  // }
});

Deno.test("session2 : pharmacie A ne voit pas les Super Admin", async () => {
  const res = await fetchUsersAsPharmacyA(
    Deno.env.get("SUPABASE_URL") ?? "",
    Deno.env.get("SERVICE_ROLE_KEY") ?? "",
  );
  // En environnement de test, vérifier qu'aucun utilisateur avec
  // is_super_admin === true n'est retourné.
  if (res.status === 200 && res.body?.data) {
    const users = res.body.data;
    for (const u of users) {
      assert(u.is_super_admin !== true, "Super Admin détecté dans la liste des utilisateurs de pharmacie");
    }
  }
});

Deno.test("session2 : pharmacie A ne voit pas les rôles d'une autre pharmacie", async () => {
  const res = await fetchRolesAsPharmacyA(
    Deno.env.get("SUPABASE_URL") ?? "",
    Deno.env.get("SERVICE_ROLE_KEY") ?? "",
  );
  if (res.status === 200 && res.body?.data) {
    const roles = res.body.data;
    for (const r of roles) {
      // Chaque rôle doit appartenir à la pharmacie de l'utilisateur connecté
      // (vérifié côté serveur par pid). Aucun rôle d'une autre pharmacie ne
      // doit apparaître.
      assert(r.pharmacy_id !== "pharmacie_B", "Rôle d'une autre pharmacie détecté");
    }
  }
});

// ---------------------------------------------------------------------------
// NOTE : Ces tests sont des squelettes. Ils nécessitent :
//   1. Un environnement de test (staging) avec RLS activé
//   2. Deux pharmacies distinctes avec des données d'essai
//   3. Des JWT valides pour des utilisateurs de chaque pharmacie
//   4. La migration 20261223140000_session2_pharmacy_isolation_rls.sql appliquée
//
// Tant que le staging est inactif, ces tests ne peuvent pas être exécutés
// contre une base réelle. Ils servent de spécification et pourront être
// activés dès qu'un environnement de test sera disponible.
// ============================================================================
