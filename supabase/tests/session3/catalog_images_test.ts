// ============================================================================
// Session 3 — Tests statiques de la migration images catalogue + garde-fous UI
// Exécution : deno test supabase/tests/session3/catalog_images_test.ts
// Aucune connexion base : vérifie le contenu réel des fichiers versionnés.
// ============================================================================
import assert from "node:assert/strict";

const migrationUrl = new URL(
  "../../migrations/20261225120000_catalog_presentation_images.sql",
  import.meta.url,
);
const rollbackUrl = new URL(
  "../../scripts/session3/catalog_images_rollback.sql",
  import.meta.url,
);
const adminUrl = new URL(
  "../../../frontend/lib/features/catalog/catalog_image_admin.dart",
  import.meta.url,
);
const catalogPageUrl = new URL(
  "../../../frontend/lib/features/catalog/catalog_page.dart",
  import.meta.url,
);
const productArtUrl = new URL(
  "../../../frontend/lib/core/widgets/product_art.dart",
  import.meta.url,
);

const migration = await Deno.readTextFile(migrationUrl);
const rollback = await Deno.readTextFile(rollbackUrl);
const admin = await Deno.readTextFile(adminUrl);
const catalogPage = await Deno.readTextFile(catalogPageUrl);
const productArt = await Deno.readTextFile(productArtUrl);

Deno.test("migration : transaction complète BEGIN/COMMIT", () => {
  assert.match(migration, /BEGIN;/);
  assert.match(migration, /COMMIT;/);
  assert.ok(migration.trimEnd().endsWith("COMMIT;"));
});

Deno.test("migration : purement additive (aucun DROP/TRUNCATE/DELETE)", () => {
  // Seuls DROP POLICY/TRIGGER IF EXISTS sur les objets créés par CETTE
  // migration sont tolérés (idempotence) ; aucune suppression d'objet existant.
  assert.doesNotMatch(migration, /\bDROP\s+(TABLE|FUNCTION|COLUMN|VIEW|SCHEMA)\b/i);
  assert.doesNotMatch(migration, /\bDROP\s+(POLICY|TRIGGER)\b(?!\s+IF\s+EXISTS)/i);
  assert.doesNotMatch(migration, /\bTRUNCATE\b/i);
  assert.doesNotMatch(migration, /\bDELETE\s+FROM\b/i);
  assert.doesNotMatch(migration, /ALTER\s+TABLE\s+\S+\s+DROP\b/i);
});

Deno.test("migration : idempotente (CREATE TABLE/INDEX IF NOT EXISTS, ADD COLUMN IF NOT EXISTS)", () => {
  const createTables = migration.match(/CREATE\s+TABLE\s+[^(]*/gi) ?? [];
  assert.ok(createTables.length >= 2, "2 tables attendues (history + runs)");
  for (const stmt of createTables) {
    assert.match(stmt, /IF\s+NOT\s+EXISTS/i, `non idempotent: ${stmt}`);
  }
  const createIndexes = migration.match(/CREATE\s+(UNIQUE\s+)?INDEX\s+[^;]*/gi) ?? [];
  assert.ok(createIndexes.length >= 3);
  for (const stmt of createIndexes) {
    assert.match(stmt, /IF\s+NOT\s+EXISTS/i, `index non idempotent: ${stmt}`);
  }
  const addCols = migration.match(/ALTER\s+TABLE\s+public\.medications\s+ADD\s+COLUMN[^;]*/gi) ?? [];
  assert.ok(addCols.length >= 12);
  for (const stmt of addCols) {
    assert.match(stmt, /IF\s+NOT\s+EXISTS/i, `colonne non idempotente: ${stmt}`);
  }
});

Deno.test("migration : les 6 statuts exacts sont contraints", () => {
  const statuses = [
    "missing",
    "discovered",
    "ambiguous",
    "verified",
    "rejected",
    "needs_review",
  ];
  for (const s of statuses) {
    assert.ok(
      migration.includes(`'${s}'`),
      `statut absent de la migration: ${s}`,
    );
  }
  assert.match(
    migration,
    /CHECK\s*\(\s*image_status\s+IN\s*\(\s*'missing'\s*,\s*'discovered'\s*,\s*'ambiguous'\s*,\s*'verified'\s*,\s*'rejected'\s*,\s*'needs_review'\s*\)/s,
  );
});

Deno.test("migration : preuve obligatoire pour verified (URL, source, vérificateur, date, snapshot)", () => {
  assert.match(migration, /medications_image_verified_proof_check/);
  const block = migration.slice(
    migration.indexOf("medications_image_verified_proof_check"),
    migration.indexOf("medications_units_per_box_check"),
  );
  assert.match(block, /image_status\s*<>\s*'verified'/);
  assert.match(block, /photo_url\s+IS\s+NOT\s+NULL/);
  assert.match(block, /image_source_type\s+IS\s+NOT\s+NULL/);
  assert.match(block, /image_source_url\s+IS\s+NOT\s+NULL/);
  assert.match(block, /image_verified_at\s+IS\s+NOT\s+NULL/);
  assert.match(block, /image_verified_by\s+IS\s+NOT\s+NULL/);
  assert.match(block, /image_verified_snapshot\s+IS\s+NOT\s+NULL/);
});

Deno.test("migration : backfill photo_url existante => needs_review, jamais verified", () => {
  const block = migration.slice(
    migration.indexOf("2. Backfill"),
    migration.indexOf("3. Contraintes"),
  );
  assert.match(block, /SET\s+image_status\s*=\s*'needs_review'/);
  assert.doesNotMatch(block, /'verified'/);
  assert.match(block, /photo_url\s+IS\s+NOT\s+NULL/);
});

Deno.test("migration : RLS multi-pharmacies sur les nouvelles tables + helper fail-closed", () => {
  assert.match(migration, /fn_catalog_image_pharmacy_id/);
  assert.match(migration, /SECURITY\s+DEFINER/);
  assert.match(migration, /SET\s+search_path\s*=\s*''/);
  // Deux tables créées, deux ENABLE ROW LEVEL SECURITY
  const rlsCount = (migration.match(/ENABLE\s+ROW\s+LEVEL\s+SECURITY/gi) ?? []).length;
  assert.equal(rlsCount, 2);
  assert.match(migration, /catalog_image_history_select_tenant/);
  assert.match(migration, /catalog_image_runs_select_tenant/);
  // Policies scopées sur la pharmacie de l'utilisateur authentifié
  const policyUses = migration.match(/pharmacy_id\s*=\s*public\.fn_catalog_image_pharmacy_id\(\)/g) ?? [];
  assert.ok(policyUses.length >= 2, "policies SELECT scopées pharmacy_id");
  // anon révoqué
  assert.match(migration, /REVOKE\s+ALL\s+ON\s+(TABLE\s+)?public\.catalog_image_history\s+FROM\s+anon/);
  assert.match(migration, /REVOKE\s+ALL\s+ON\s+(TABLE\s+)?public\.catalog_image_runs\s+FROM\s+anon/);
});

Deno.test("migration : historique horodaté (trigger) + vue security_invoker + stats", () => {
  assert.match(migration, /CREATE\s+TABLE\s+IF\s+NOT\s+EXISTS\s+public\.catalog_image_history/);
  assert.match(migration, /changed_by\s+uuid/);
  assert.match(migration, /changed_at\s+timestamptz\s+NOT\s+NULL\s+DEFAULT\s+now\(\)/);
  assert.match(migration, /CREATE\s+OR\s+REPLACE\s+FUNCTION\s+public\.fn_medications_image_history\(\)/);
  assert.match(migration, /CREATE\s+TRIGGER\s+trg_medications_image_history/);
  assert.match(migration, /SECURITY\s+INVOKER/);
  assert.match(migration, /CREATE\s+OR\s+REPLACE\s+VIEW\s+public\.catalog_image_control\s+WITH\s*\(\s*security_invoker\s*=\s*true\s*\)/);
  assert.match(migration, /CREATE\s+OR\s+REPLACE\s+FUNCTION\s+public\.catalog_image_stats\(\)/);
  // STATS: found = discovered + ambiguous + verified + needs_review
  assert.match(migration, /image_status\s+IN\s*\(\s*'discovered'\s*,\s*'ambiguous'\s*,\s*'verified'\s*,\s*'needs_review'\s*\)/s);
});

Deno.test("rollback : révoque uniquement les colonnes/objets AJOUTÉS (préserve amm_number)", () => {
  assert.match(rollback, /DROP TRIGGER IF EXISTS trg_medications_image_history/);
  assert.match(rollback, /DROP FUNCTION IF EXISTS public\.fn_medications_image_history\(\)/);
  assert.match(rollback, /DROP VIEW IF EXISTS public\.catalog_image_control/);
  assert.match(rollback, /DROP FUNCTION IF EXISTS public\.catalog_image_stats\(\)/);
  assert.match(rollback, /DROP TABLE IF EXISTS public\.catalog_image_runs/);
  assert.match(rollback, /DROP TABLE IF EXISTS public\.catalog_image_history/);
  for (const col of [
    "image_status",
    "image_source_type",
    "image_source_url",
    "image_verified_at",
    "image_verified_by",
    "image_verified_snapshot",
    "image_review_note",
    "image_updated_by",
    "image_updated_at",
    "units_per_box",
    "packaging_type",
    "volume_weight",
  ]) {
    assert.ok(
      rollback.includes(`DROP COLUMN IF EXISTS ${col};`),
      `rollback ne retire pas la colonne ${col}`,
    );
  }
  assert.doesNotMatch(rollback, /DROP COLUMN IF EXISTS amm_number/);
  assert.doesNotMatch(rollback, /DROP TABLE IF EXISTS public\.medications/);
});

Deno.test("code UI : écritures photo en PATCH partiel uniquement (jamais PUT)", () => {
  assert.match(admin, /ApiClient\.instance\.patch\('\/catalog\/medications\/\$medicationId'/);
  assert.doesNotMatch(admin, /\.put\(/);
  // Le formulaire d'édition du catalogue utilise PATCH pour ne pas réécrire
  // la ligne et effacer les colonnes photo.
  assert.match(
    catalogPage,
    /\.patch\('\/catalog\/medications\/\$\{medication\.id\}'/,
  );
  assert.doesNotMatch(
    catalogPage,
    /\.put\('\/catalog\/medications\/\$\{medication\.id\}'/,
  );
});

Deno.test("garde-fou UI : ProductThumb n'affiche une image que si canDisplayPhoto", () => {
  assert.match(productArt, /ProductImageStatus\.canDisplayPhoto\(status/);
  assert.match(productArt, /Photo non disponible/);
  // Le fallback peint n'est utilisé que hors mode catalogue (status == null)
  assert.match(productArt, /if\s*\(status\s*!=\s*null\)/);
});

Deno.test("garde-fou UI : filtre/champs photo conditionnés à la détection de la migration", () => {
  assert.match(catalogPage, /_imageWorkflowSupported/);
  assert.match(catalogPage, /containsKey\('image_status'\)/);
  // Le payload d'édition n'envoie les colonnes additives que si détectées
  assert.match(catalogPage, /if\s*\(_imageWorkflowSupported\)\s*\.\.\.\{/);
});
