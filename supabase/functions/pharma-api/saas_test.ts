/* ===========================================================
   Tests Deno — logique SaaS (Mission Session 1, étape 1).
   Lancer : deno test supabase/functions/pharma-api/saas_test.ts
   =========================================================== */

import {
  assert,
  assertEquals,
  assertThrows,
} from "https://deno.land/std@0.224.0/assert/mod.ts";
import {
  BILLING_CYCLES,
  DOC_ALLOWED_MIME,
  DOC_MAX_SIZE_BYTES,
  LEGAL_QUALITIES,
  OFFICINE_STATUSES,
  PHARMACY_STATUSES,
  REQUEST_EVENTS,
  REQUEST_STATUSES,
  canTransitionPharmacy,
  canTransitionRequest,
  computeRenewalExpiry,
  daysUntilExpiry,
  effectiveLicenseStatus,
  formatDossierNumber,
  isEmail,
  isPhoneMA,
  isPharmacyDeletable,
  isTerminalRequestStatus,
  money2,
  requiredDocTypes,
  shouldAlertExpiry,
  validateAdminInfo,
  validateDeleteConfirm,
  validateDecision,
  validateDocumentMeta,
  validatePharmacyInfo,
  validatePlanSelection,
} from "./saas.ts";

/* ---- Helpers ---- */

function validAdminInfo(): Record<string, unknown> {
  return {
    full_name: "Youssef El Amrani",
    cin: "BE123456",
    quality: "owner",
    phone_primary: "0612345678",
    phone_secondary: "+212 5 22 33 44 55",
    email: "youssef@pharma.ma",
    address: "12 boulevard Mohammed V",
    city: "Casablanca",
    region: "Casablanca-Settat",
  };
}

function validPharmacyInfo(): Record<string, unknown> {
  return {
    commercial_name: "Pharmacie Al Amal",
    pharmacist_name: "Dr. Salma Bennani",
    authorization_number: "AUTH-2026-0042",
    order_number: "ORD-CASA-778",
    address: "12 boulevard Mohammed V",
    city: "Casablanca",
    region: "Casablanca-Settat",
    postal_code: "20100",
    phone: "0522334455",
    professional_email: "contact@pharma-alamal.ma",
    opening_date: "2020-03-15",
    officine_status: "authorized",
  };
}

function validPlan(): Record<string, unknown> {
  return {
    code: "standard",
    is_active: true,
    price_monthly: 499,
    price_annual: 4990,
  };
}

/* ---- Constantes miroir SQL ---- */

Deno.test("constantes : miroir des contraintes SQL", () => {
  assertEquals(REQUEST_STATUSES, [
    "pending",
    "corrections_requested",
    "approved",
    "rejected",
  ]);
  assertEquals(REQUEST_EVENTS, [
    "submitted",
    "viewed",
    "corrections_requested",
    "approved",
    "rejected",
    "account_created",
    "note",
  ]);
  assertEquals(DOC_ALLOWED_MIME, [
    "image/jpeg",
    "image/png",
    "application/pdf",
  ]);
  assertEquals(DOC_MAX_SIZE_BYTES, 10 * 1024 * 1024);
  assertEquals(LEGAL_QUALITIES, ["owner", "manager", "legal_representative"]);
  assertEquals(OFFICINE_STATUSES, ["authorized", "in_progress"]);
  assertEquals(BILLING_CYCLES, ["monthly", "annual"]);
});

/* ---- Numéro de dossier ---- */

Deno.test("formatDossierNumber : format SUB-AAAA-NNNNN avec padding", () => {
  assertEquals(formatDossierNumber(2026, 1), "SUB-2026-00001");
  assertEquals(formatDossierNumber(2026, 42), "SUB-2026-00042");
  assertEquals(formatDossierNumber(2026, 12345), "SUB-2026-12345");
  // Au-delà de 5 chiffres : pas de troncature (l'unicité est préservée).
  assertEquals(formatDossierNumber(2026, 123456), "SUB-2026-123456");
});

/* ---- Machine à états des demandes ---- */

Deno.test("canTransitionRequest : transitions autorisées", () => {
  assert(canTransitionRequest("pending", "corrections_requested"));
  assert(canTransitionRequest("pending", "approved"));
  assert(canTransitionRequest("pending", "rejected"));
  assert(canTransitionRequest("corrections_requested", "approved"));
  assert(canTransitionRequest("corrections_requested", "rejected"));
});

Deno.test("canTransitionRequest : transitions interdites", () => {
  // Pas de retour arrière depuis un statut terminal.
  assert(!canTransitionRequest("approved", "pending"));
  assert(!canTransitionRequest("approved", "rejected"));
  assert(!canTransitionRequest("rejected", "approved"));
  assert(!canTransitionRequest("rejected", "pending"));
  // Pas d'auto-transition.
  assert(!canTransitionRequest("pending", "pending"));
  // Statut inconnu refusé.
  assert(!canTransitionRequest("inconnu", "approved"));
  assert(!canTransitionRequest("pending", "inconnu"));
});

Deno.test("isTerminalRequestStatus : seuls approved/rejected sont finaux", () => {
  assert(isTerminalRequestStatus("approved"));
  assert(isTerminalRequestStatus("rejected"));
  assert(!isTerminalRequestStatus("pending"));
  assert(!isTerminalRequestStatus("corrections_requested"));
});

/* ---- Décision du Super Admin (motif obligatoire) ---- */

Deno.test("validateDecision : approbation sans motif", () => {
  const r = validateDecision("approved", null);
  assert(r.ok);
});

Deno.test("validateDecision : refus sans motif => erreur", () => {
  const r1 = validateDecision("rejected", null);
  assert(!r1.ok);
  assertEquals(r1.errors[0].field, "reason");
  const r2 = validateDecision("rejected", "   ");
  assert(!r2.ok);
  const r3 = validateDecision("corrections_requested", "abc");
  assert(!r3.ok);
});

Deno.test("validateDecision : motif valide accepté", () => {
  assert(validateDecision("rejected", "Documents d'autorisation illisibles").ok);
  assert(validateDecision("corrections_requested", "Merci de corriger le CIN").ok);
});

Deno.test("validateDecision : statut invalide refusé", () => {
  const r = validateDecision("peut-etre", "x");
  assert(!r.ok);
  assertEquals(r.errors[0].field, "status");
});

/* ---- Étape 1 : informations administratives ---- */

Deno.test("validateAdminInfo : dossier valide", () => {
  const r = validateAdminInfo(validAdminInfo());
  assert(r.ok, JSON.stringify(r.errors));
});

Deno.test("validateAdminInfo : champs manquantssignalés un par un", () => {
  const info = validAdminInfo() as Record<string, unknown>;
  delete info.full_name;
  delete info.email;
  const r = validateAdminInfo(info);
  assert(!r.ok);
  const fields = r.errors.map((e) => e.field);
  assert(fields.includes("full_name"));
  assert(fields.includes("email"));
});

Deno.test("validateAdminInfo : qualité invalide", () => {
  const info = { ...validAdminInfo(), quality: "employe" };
  const r = validateAdminInfo(info);
  assert(!r.ok);
  assertEquals(r.errors[0].field, "quality");
});

Deno.test("validateAdminInfo : téléphone secondaire facultatif", () => {
  const sans = validAdminInfo() as Record<string, unknown>;
  delete sans.phone_secondary;
  assert(validateAdminInfo(sans).ok);
  const vide = { ...validAdminInfo(), phone_secondary: "" };
  assert(validateAdminInfo(vide).ok);
  const invalide = { ...validAdminInfo(), phone_secondary: "123" };
  assert(!validateAdminInfo(invalide).ok);
});

Deno.test("validateAdminInfo : objet non-objet => erreurs", () => {
  const r = validateAdminInfo(null);
  assert(!r.ok);
  assert(r.errors.length > 0);
});

/* ---- Formats téléphone/email Maroc ---- */

Deno.test("isPhoneMA : formats valides", () => {
  assert(isPhoneMA("0612345678"));
  assert(isPhoneMA("0522334455"));
  assert(isPhoneMA("0711223344"));
  assert(isPhoneMA("+212612345678"));
  assert(isPhoneMA("+212 6 12 34 56 78"));
  assert(isPhoneMA("06-12.34 56 78"));
});

Deno.test("isPhoneMA : formats invalides", () => {
  assert(!isPhoneMA("0412345678")); // hors plan télephonique MA
  assert(!isPhoneMA("0812345678"));
  assert(!isPhoneMA("061234567")); // 9 chiffres
  assert(!isPhoneMA("06123456789")); // 11 chiffres
  assert(!isPhoneMA("3312345678")); // sans indicatif
  assert(!isPhoneMA(null));
  assert(!isPhoneMA(612345678));
});

Deno.test("isEmail : valides / invalides", () => {
  assert(isEmail("user@domain.ma"));
  assert(isEmail(" prenom.nom+tag@sub.domain.com "));
  assert(!isEmail("user@domain"));
  assert(!isEmail("user@@domain.ma"));
  assert(!isEmail("user domain.ma"));
  assert(!isEmail(undefined));
});

/* ---- Étape 2 : identification de l'officine ---- */

Deno.test("validatePharmacyInfo : dossier valide", () => {
  const r = validatePharmacyInfo(validPharmacyInfo());
  assert(r.ok, JSON.stringify(r.errors));
});

Deno.test("validatePharmacyInfo : champs obligatoires manquants", () => {
  const info = validPharmacyInfo() as Record<string, unknown>;
  delete info.authorization_number;
  delete info.opening_date;
  const r = validatePharmacyInfo(info);
  assert(!r.ok);
  const fields = r.errors.map((e) => e.field);
  assert(fields.includes("authorization_number"));
  assert(fields.includes("opening_date"));
});

Deno.test("validatePharmacyInfo : statut d'officine enum", () => {
  for (const s of OFFICINE_STATUSES) {
    assert(validatePharmacyInfo({ ...validPharmacyInfo(), officine_status: s }).ok);
  }
  const r = validatePharmacyInfo({
    ...validPharmacyInfo(),
    officine_status: "en_attente",
  });
  assert(!r.ok);
  assertEquals(r.errors[0].field, "officine_status");
});

Deno.test("validatePharmacyInfo : date d'ouverture au format strict", () => {
  assert(validatePharmacyInfo({ ...validPharmacyInfo(), opening_date: "2024-02-29" }).ok);
  const r1 = validatePharmacyInfo({ ...validPharmacyInfo(), opening_date: "2024-02-30" });
  assert(!r1.ok);
  const r2 = validatePharmacyInfo({ ...validPharmacyInfo(), opening_date: "15/03/2020" });
  assert(!r2.ok);
  const r3 = validatePharmacyInfo({ ...validPharmacyInfo(), opening_date: "2020-3-5" });
  assert(!r3.ok);
});

Deno.test("validatePharmacyInfo : code postal et n° Ordre facultatifs", () => {
  const sans = validPharmacyInfo() as Record<string, unknown>;
  delete sans.postal_code;
  delete sans.order_number;
  assert(validatePharmacyInfo(sans).ok);
  const invalide = { ...validPharmacyInfo(), postal_code: "AB12" };
  assert(!validatePharmacyInfo(invalide).ok);
});

/* ---- Étape 3 : documents ---- */

Deno.test("validateDocumentMeta : document valide", () => {
  for (const mime of DOC_ALLOWED_MIME) {
    const r = validateDocumentMeta("id_proof", mime, 1024);
    assert(r.ok, `${mime} : ${JSON.stringify(r.errors)}`);
  }
});

Deno.test("validateDocumentMeta : formats et tailles refusés", () => {
  const r1 = validateDocumentMeta("id_proof", "image/gif", 1024);
  assert(!r1.ok);
  assertEquals(r1.errors[0].field, "mime_type");
  const r2 = validateDocumentMeta("id_proof", "application/pdf", DOC_MAX_SIZE_BYTES + 1);
  assert(!r2.ok);
  assertEquals(r2.errors[0].field, "size_bytes");
  const r3 = validateDocumentMeta("passeport", "image/jpeg", 1024);
  assert(!r3.ok);
  assertEquals(r3.errors[0].field, "doc_type");
  const r4 = validateDocumentMeta("id_proof", "application/pdf", "1024");
  assert(!r4.ok);
});

Deno.test("requiredDocTypes : selon le statut de l'officine", () => {
  assertEquals(requiredDocTypes("authorized"), ["id_proof", "authorization"]);
  assertEquals(requiredDocTypes("in_progress"), ["id_proof"]);
});

/* ---- Étape 4 : choix de l'offre ---- */

Deno.test("validatePlanSelection : offre active tarifée", () => {
  assert(validatePlanSelection(validPlan(), "monthly").ok);
  assert(validatePlanSelection(validPlan(), "annual").ok);
});

Deno.test("validatePlanSelection : offre désactivée refusée", () => {
  const r = validatePlanSelection({ ...validPlan(), is_active: false }, "monthly");
  assert(!r.ok);
});

Deno.test("validatePlanSelection : tarif non configuré (SILVER seed) refusé", () => {
  const silver = { code: "silver", is_active: true, price_monthly: null, price_annual: null };
  const r = validatePlanSelection(silver, "monthly");
  assert(!r.ok);
  assert(r.errors.some((e) => e.message.includes("non configuré")));
});

Deno.test("validatePlanSelection : cycle invalide refusé", () => {
  const r = validatePlanSelection(validPlan(), "hebdomadaire");
  assert(!r.ok);
  assertEquals(r.errors[0].field, "billing_cycle");
});

Deno.test("validatePlanSelection : offre inconnue refusée", () => {
  const r = validatePlanSelection(null, "monthly");
  assert(!r.ok);
  assertEquals(r.errors[0].field, "plan");
});

/* ---- Renouvellements : calculs de dates réels ---- */

Deno.test("computeRenewalExpiry : depuis une expiration future", () => {
  const today = new Date("2026-12-23T10:00:00Z");
  assertEquals(computeRenewalExpiry("2026-12-31", 30, today), "2027-01-30");
  assertEquals(computeRenewalExpiry("2026-12-31", 365, today), "2027-12-31");
});

Deno.test("computeRenewalExpiry : depuis une expiration passée => base aujourd'hui", () => {
  const today = new Date("2026-12-23T10:00:00Z");
  assertEquals(computeRenewalExpiry("2025-01-01", 30, today), "2027-01-22");
  assertEquals(computeRenewalExpiry(null, 365, today), "2027-12-23");
  assertEquals(computeRenewalExpiry("pas-une-date", 365, today), "2027-12-23");
});

Deno.test("computeRenewalExpiry : années bissextiles", () => {
  const today = new Date("2027-12-23T00:00:00Z");
  // 2028 est bissextile : du 29/02/2028 + 1 jour = 01/03/2028.
  assertEquals(computeRenewalExpiry("2028-02-29", 1, today), "2028-03-01");
});

Deno.test("computeRenewalExpiry : durées invalides => erreur", () => {
  const today = new Date("2026-12-23T00:00:00Z");
  assertThrows(() => computeRenewalExpiry(null, 0, today));
  assertThrows(() => computeRenewalExpiry(null, -5, today));
  assertThrows(() => computeRenewalExpiry(null, 3661, today));
  assertThrows(() => computeRenewalExpiry(null, 30.5, today));
});

Deno.test("daysUntilExpiry : calcul réel", () => {
  const today = new Date("2026-12-23T00:00:00Z");
  assertEquals(daysUntilExpiry("2026-12-23", today), 0);
  assertEquals(daysUntilExpiry("2026-12-24", today), 1);
  assertEquals(daysUntilExpiry("2026-12-22", today), -1);
  assertEquals(daysUntilExpiry(null, today), null);
  assertEquals(daysUntilExpiry("invalide", today), null);
});

/* ---- Statut effectif des licences + alertes ---- */

Deno.test("effectiveLicenseStatus : expiration dépassée => expired", () => {
  const today = new Date("2026-12-23T00:00:00Z");
  assertEquals(effectiveLicenseStatus("active", "2026-12-22", today), "expired");
  // Le jour même : encore valide.
  assertEquals(effectiveLicenseStatus("active", "2026-12-23", today), "active");
  // Un statut non-'active' n'est pas réécrit.
  assertEquals(effectiveLicenseStatus("suspended", "2026-01-01", today), "suspended");
});

Deno.test("shouldAlertExpiry : alerte dans la fenêtre de 30 jours", () => {
  const today = new Date("2026-12-23T00:00:00Z");
  assert(shouldAlertExpiry("active", "2027-01-10", today)); // 18 jours
  assert(shouldAlertExpiry("active", "2026-12-23", today)); // jour même
  assert(!shouldAlertExpiry("active", "2027-06-01", today)); // hors fenêtre
  assert(!shouldAlertExpiry("active", "2026-12-01", today)); // déjà expirée
  assert(!shouldAlertExpiry("suspended", "2027-01-10", today));
});

/* ---- Cycle de vie des pharmacies (étape 2) ---- */

Deno.test("PHARMACY_STATUSES : miroir du CHECK SQL (avec archived)", () => {
  assertEquals(PHARMACY_STATUSES, [
    "trial",
    "active",
    "suspended",
    "archived",
    "deleted",
  ]);
});

Deno.test("canTransitionPharmacy : transitions de cycle de vie autorisées", () => {
  assert(canTransitionPharmacy("trial", "active"));
  assert(canTransitionPharmacy("trial", "suspended"));
  assert(canTransitionPharmacy("trial", "archived"));
  assert(canTransitionPharmacy("active", "suspended"));
  assert(canTransitionPharmacy("active", "archived"));
  assert(canTransitionPharmacy("suspended", "active"));
  assert(canTransitionPharmacy("suspended", "archived"));
  assert(canTransitionPharmacy("archived", "active")); // restauration
});

Deno.test("canTransitionPharmacy : la suppression n'est pas une transition", () => {
  // deleted est atteint uniquement par la route protégée /delete
  // (isPharmacyDeletable + validateDeleteConfirm), jamais par /status.
  for (const from of PHARMACY_STATUSES) {
    if (from !== "deleted") {
      assert(!canTransitionPharmacy(from, "deleted"), `${from} -> deleted`);
    }
  }
});

Deno.test("canTransitionPharmacy : transitions interdites", () => {
  assert(!canTransitionPharmacy("active", "active"));
  assert(!canTransitionPharmacy("archived", "suspended"));
  assert(!canTransitionPharmacy("archived", "trial"));
  assert(!canTransitionPharmacy("deleted", "active"));
  assert(!canTransitionPharmacy("deleted", "archived"));
  assert(!canTransitionPharmacy("inconnu", "active"));
  assert(!canTransitionPharmacy("active", "inconnu"));
});

Deno.test("isPharmacyDeletable : pharmacie active non supprimable", () => {
  assert(isPharmacyDeletable("trial"));
  assert(isPharmacyDeletable("suspended"));
  assert(isPharmacyDeletable("archived"));
  assert(!isPharmacyDeletable("active")); // suspendre d'abord
  assert(!isPharmacyDeletable("deleted")); // déjà supprimée
  assert(!isPharmacyDeletable("inconnu"));
});

Deno.test("validateDeleteConfirm : saisie exacte du nom ou du slug", () => {
  assert(
    validateDeleteConfirm(
      "Pharmacie Al Amal",
      "pharma-alamal",
      "Pharmacie Al Amal",
    ).ok,
  );
  assert(validateDeleteConfirm("Pharmacie Al Amal", "pharma-alamal", "pharma-alamal").ok);
  // Tolère les espaces de bord de la saisie.
  assert(
    validateDeleteConfirm("Pharmacie Al Amal", "pharma-alamal", " pharma-alamal ").ok,
  );
});

Deno.test("validateDeleteConfirm : saisie incorrecte ou vide refusée", () => {
  const r1 = validateDeleteConfirm("Pharmacie Al Amal", "pharma-alamal", "Autre Pharmac");
  assert(!r1.ok);
  assertEquals(r1.errors[0].field, "confirm_text");
  const r2 = validateDeleteConfirm("Pharmacie Al Amal", "pharma-alamal", "");
  assert(!r2.ok);
  // Sensible à la casse : pas de contournement par casse différent.
  const r3 = validateDeleteConfirm("Pharmacie Al Amal", "pharma-alamal", "pharmacie al amal");
  assert(!r3.ok);
});

/* ---- Montants ---- */

Deno.test("money2 : arrondi au centime", () => {
  assertEquals(money2(499), 499);
  assertEquals(money2("1299.456"), 1299.46);
  assertEquals(money2(10), 10);
  assertEquals(money2(-1), null);
  assertEquals(money2("abc"), null);
  assertEquals(money2(NaN), null);
});