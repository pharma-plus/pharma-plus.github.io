// ============================================================
// TESTS EDGE — règle financière TTC validée le 19/11/2026
// ------------------------------------------------------------
// Exécution : deno test supabase/functions/pharma-api/sale_financials.test.ts
// Ces vectors sont EXACTEMENT ceux du test Flutter
// frontend/test/p0_financial_ttc_test.dart : la concordance
// frontend ↔ Edge est prouvée par identité de résultats.
// ============================================================
import { assertEquals, assert } from "jsr:@std/assert@1";
import {
  buildDuplicateSaleResponse,
  computePaymentOutcome,
  computeSaleFinancials,
  includedVat,
  round2,
  type SaleItemInput,
  validatePrice,
} from "./sale_financials.ts";

const item = (
  over: Partial<SaleItemInput> & { medicationId?: string },
): SaleItemInput => ({
  medicationId: over.medicationId ?? "m1",
  quantity: 1,
  unitPrice: 100,
  discountPct: 0,
  tvaRate: 20,
  unitCost: 60,
  ...over,
});

Deno.test("helpers : round2 et includedVat", () => {
  assertEquals(round2(199.989999), 199.99);
  assertEquals(round2(2.675), 2.68); // arrondi commercial au centime
  assertEquals(includedVat(100, 20), 16.67);
  assertEquals(includedVat(100, 10), 9.09);
  assertEquals(includedVat(100, 0), 0);
  assertEquals(includedVat(0, 20), 0);
});

// ── Vecteurs 1 à 3 : TVA propre par produit, jamais ajoutée ──────────────
Deno.test("V1 — TTC 100, TVA 20% : total 100, TVA incluse 16,67", () => {
  const f = computeSaleFinancials([item({ unitPrice: 100, tvaRate: 20 })], 0, 0);
  assertEquals(f.subtotal, 100);
  assertEquals(f.total, 100);
  assertEquals(f.taxTotal, 16.67);
  assertEquals(f.discountTotalAll, 0);
  assertEquals(f.costTotal, 60);
  assertEquals(f.lineCount, 1);
  assertEquals(f.rows.length, 1);
  assertEquals(f.rows[0].line_total, 100);
  assertEquals(f.rows[0].tva_rate, 20);
});

Deno.test("V2 — TTC 100, TVA 10% : total 100, TVA incluse 9,09", () => {
  const f = computeSaleFinancials([item({ unitPrice: 100, tvaRate: 10 })], 0, 0);
  assertEquals(f.total, 100);
  assertEquals(f.taxTotal, 9.09);
});

Deno.test("V3 — TTC 100, TVA 0% : total 100, TVA 0", () => {
  const f = computeSaleFinancials([item({ unitPrice: 100, tvaRate: 0 })], 0, 0);
  assertEquals(f.total, 100);
  assertEquals(f.taxTotal, 0);
});

// ── Vecteur 4 : remise de ligne en pourcentage ───────────────────────────
Deno.test("V4 — remise de ligne 10% sur TTC 100 TVA 20% : net 90, TVA 15", () => {
  const f = computeSaleFinancials(
    [item({ unitPrice: 100, discountPct: 10, tvaRate: 20 })],
    0,
    0,
  );
  assertEquals(f.subtotal, 90);
  assertEquals(f.total, 90);
  assertEquals(f.taxTotal, 15);
  assertEquals(f.discountTotalAll, 10);
  assertEquals(f.rows[0].line_total, 90);
  assertEquals(f.rows[0].discount, 10);
});

// ── Vecteur 5 : remise de ligne fixe — NON SUPPORTÉE au niveau ligne ─────
// (le modèle n'expose qu'un pourcentage par ligne ; la remise fixe existe
// au niveau PANIER — V7 — et la remise ligne est bornée 0-100 comme l'Edge).
Deno.test("V5 — remise ligne : bornage 0-100 (le fixe ligne n'existe pas)", () => {
  const over = computeSaleFinancials(
    [item({ unitPrice: 100, discountPct: 150, tvaRate: 20 })],
    0,
    0,
  );
  assertEquals(over.total, 0, "150% borné à 100% → net nul");
  assertEquals(over.taxTotal, 0);
  const negative = computeSaleFinancials(
    [item({ unitPrice: 100, discountPct: -10, tvaRate: 20 })],
    0,
    0,
  );
  assertEquals(negative.total, 100, "-10% borné à 0 → net integral");
  assertEquals(negative.taxTotal, 16.67);
});

// ── Vecteur 6 : remise globale en pourcentage (TVA après remise, prorata) ─
Deno.test("V6 — remise globale 10% sur (100@20% + 50@10%) : total 135, TVA 19,09", () => {
  const f = computeSaleFinancials(
    [item({ unitPrice: 100, tvaRate: 20 }), item({ medicationId: "m2", unitPrice: 50, tvaRate: 10 })],
    10,
    0,
  );
  assertEquals(f.subtotal, 150);
  assertEquals(f.globalDiscount, 15);
  assertEquals(f.total, 135);
  // prorata : ligne1 90 → TVA 15 ; ligne2 45 → TVA 4,09
  assertEquals(f.taxTotal, 19.09);
  assertEquals(f.discountTotalAll, 15);
});

// ── Vecteur 7 : remise globale fixe ───────────────────────────────────────
Deno.test("V7 — remise globale fixe 10 sur TTC 100 : net 90, TVA 15 (20%) / 8,18 (10%)", () => {
  const f20 = computeSaleFinancials([item({ unitPrice: 100, tvaRate: 20 })], 0, 10);
  assertEquals(f20.globalDiscount, 10);
  assertEquals(f20.total, 90);
  assertEquals(f20.taxTotal, 15);
  // Exemple documenté de calculations.dart : même produit à TVA 10 %.
  const f10 = computeSaleFinancials([item({ unitPrice: 100, tvaRate: 10 })], 0, 10);
  assertEquals(f10.total, 90);
  assertEquals(f10.taxTotal, 8.18);
});

// ── Vecteur 8 : plusieurs produits, taux de TVA différents ────────────────
Deno.test("V8 — (100@20% + 50@10% + 30@0%) : total 180, TVA 21,22", () => {
  const f = computeSaleFinancials(
    [
      item({ unitPrice: 100, tvaRate: 20 }),
      item({ medicationId: "m2", unitPrice: 50, tvaRate: 10 }),
      item({ medicationId: "m3", unitPrice: 30, tvaRate: 0 }),
    ],
    0,
    0,
  );
  assertEquals(f.subtotal, 180);
  assertEquals(f.total, 180);
  assertEquals(f.taxTotal, 21.22); // 16,67 + 4,55 + 0
  assertEquals(f.lineCount, 3);
});

// ── Vecteur 9 : quantité supérieure à 1 ───────────────────────────────────
Deno.test("V9 — quantité 3 sur TTC 100 TVA 20% : total 300, TVA 50", () => {
  const f = computeSaleFinancials([item({ quantity: 3, tvaRate: 20 })], 0, 0);
  assertEquals(f.subtotal, 300);
  assertEquals(f.total, 300);
  assertEquals(f.taxTotal, 50);
  assertEquals(f.lineCount, 3);
  assertEquals(f.costTotal, 180);
});

// ── Vecteur 10 : paiement exact accepté ───────────────────────────────────
Deno.test("V10 — paiement exact : accepté, monnaie nulle", () => {
  const o = computePaymentOutcome([{ amount: 100, method: "cash" }], "pos", 100);
  assert(o.ok);
  assertEquals(o.paidAmount, 100);
  assertEquals(o.changeAmount, 0);
  assertEquals(o.paymentMethod, "cash");
  assertEquals(o.error, undefined);
});

// ── Vecteur 11 : paiement inférieur refusé ────────────────────────────────
Deno.test("V11 — sous-paiement refusé (PAYMENT_INSUFFISANT) ; crédit exempté", () => {
  const short = computePaymentOutcome([{ amount: 99.99, method: "cash" }], "pos", 100);
  assert(!short.ok);
  assertEquals(short.error?.code, "PAYMENT_INSUFFISANT");
  assert(short.error!.message.includes("99.99"));
  assert(short.error!.message.includes("100.00"));
  // Tolérance d'arrondi +0,009 identique au client Flutter.
  const tol = computePaymentOutcome([{ amount: 99.995 }], "pos", 100);
  assert(tol.ok, "99.995 >= 100 - 0.009 → toléré");
  // Crédit (solde facturé) et réservation (acompte) exemptés à dessein.
  const credit = computePaymentOutcome([], "credit", 100);
  assert(credit.ok);
  assertEquals(credit.paidAmount, 0);
  // Montant invalide.
  const neg = computePaymentOutcome([{ amount: -5 }], "pos", 100);
  assert(!neg.ok);
  assertEquals(neg.error?.code, "VALIDATION");
  const nan = computePaymentOutcome([{ amount: Number.NaN }], "pos", 100);
  assert(!nan.ok);
  assertEquals(nan.error?.code, "VALIDATION");
});

// ── Vecteur 12 : montant encaissé == montant enregistré ───────────────────
Deno.test("V12 — encaissé == enregistré : surpaiement → monnaie, jamais de trou", () => {
  const exact = computePaymentOutcome([{ amount: 135 }], "pos", 135);
  assert(exact.ok);
  assertEquals(exact.paidAmount, 135);
  assertEquals(exact.changeAmount, 0); // encaissé == enregistré, aucun écart
  const over = computePaymentOutcome([{ amount: 150 }], "pos", 100);
  assert(over.ok);
  assertEquals(over.paidAmount, 150);
  assertEquals(over.changeAmount, 50);
  const multi = computePaymentOutcome(
    [{ amount: 60, method: "cash" }, { amount: 75, method: "card", cardType: "visa" }],
    "pos",
    135,
  );
  assert(multi.ok);
  assertEquals(multi.paidAmount, 135);
  assertEquals(multi.changeAmount, 0);
  assertEquals(multi.paymentMethod, "cash");
});

// ── Vecteur 13 : arrondis au centime ──────────────────────────────────────
Deno.test("V13 — arrondis : 99,99 × 3 avec remise 33,33% → net 199,99, TVA 33,33", () => {
  const f = computeSaleFinancials(
    [item({ unitPrice: 99.99, quantity: 3, discountPct: 33.33, tvaRate: 20 })],
    0,
    0,
  );
  // brut 299,97 ; remise 99,980001 → net 199,989999 → round2 199,99
  assertEquals(f.rows[0].line_total, 199.99);
  assertEquals(f.total, 199.99);
  assertEquals(f.taxTotal, 33.33); // 199,99 − 199,99/1,2
});

// ── Vecteur 14 : idempotence — aucun doublon de vente ─────────────────────
// Le handler renvoie la vente EXISTANTE (duplicate: true) sans aucune
// nouvelle transaction quand le clientSaleId est déjà connu. L'unicité
// dure est garantie par l'index UNIQUE uq_sales_client_sale (prod).
Deno.test("V14 — idempotence : réponse de doublon sans recréation", () => {
  const r = buildDuplicateSaleResponse(
    { id: "sale-uuid", number: "POS-000001", total: 42 },
    3,
  );
  assertEquals(r, {
    data: {
      id: "sale-uuid",
      number: "POS-000001",
      total: 42,
      lineCount: 3,
      duplicate: true,
    },
  });
});

// ── Garde-fous complémentaires ────────────────────────────────────────────
Deno.test("plafond : remise globale fixe > subtotal → total 0, jamais négatif", () => {
  const f = computeSaleFinancials([item({ unitPrice: 100, tvaRate: 20 })], 0, 500);
  assertEquals(f.globalDiscount, 100);
  assertEquals(f.total, 0);
  assertEquals(f.taxTotal, 0);
});

Deno.test("quantités ≤ 0 ignorées ; panier vide → rows vides (400 côté handler)", () => {
  const f = computeSaleFinancials(
    [item({ quantity: 0 }), item({ medicationId: "m2", quantity: 2, unitPrice: 25, tvaRate: 10 })],
    0,
    0,
  );
  assertEquals(f.rows.length, 1);
  assertEquals(f.subtotal, 50);
  assertEquals(f.lineCount, 2);
  const empty = computeSaleFinancials([item({ quantity: 0 })], 0, 0);
  assertEquals(empty.rows.length, 0);
});

Deno.test("percent global prime sur amount (priorité identique au frontend)", () => {
  const f = computeSaleFinancials([item({ unitPrice: 100, tvaRate: 20 })], 10, 50);
  assertEquals(f.globalDiscount, 10, "percent>0 → 10% de 100 = 10 (pas 50)");
  assertEquals(f.total, 90);
});

// A04 : validation du prix de vente contre le catalogue
Deno.test("prix client = prix catalogue -> ok", () => {
  const r = validatePrice(100, 100, "Paracetamol");
  assertEquals(r, { ok: true });
});

Deno.test("prix client absent (undefined) -> ok (catalogue utilise)", () => {
  const r = validatePrice(undefined, 100, "Paracetamol");
  assertEquals(r, { ok: true });
});

Deno.test("prix client nul (null) -> ok (catalogue utilise)", () => {
  const r = validatePrice(null, 100, "Paracetamol");
  assertEquals(r, { ok: true });
});

Deno.test("prix client = 0 -> ok (catalogue utilise)", () => {
  const r = validatePrice(0, 100, "Paracetamol");
  assertEquals(r, { ok: true });
});

Deno.test("prix client differe de 0.01 MAD (tolerance) -> ok", () => {
  const r = validatePrice(100.005, 100, "Paracetamol");
  assertEquals(r, { ok: true });
});

Deno.test("prix client = 0.01 sur catalogue 100 -> PRICE_MISMATCH", () => {
  const r = validatePrice(0.01, 100, "Paracetamol") as { ok: false; code: string; message: string };
  assertEquals(r.ok, false);
  assertEquals(r.code, "PRICE_MISMATCH");
  assert(r.message.includes("Paracetamol"));
  assert(r.message.includes("100"));
  assert(r.message.includes("0.01"));
});

Deno.test("prix client = 50 sur catalogue 100 -> PRICE_MISMATCH", () => {
  const r = validatePrice(50, 100, "Paracetamol") as { ok: false; code: string; message: string };
  assertEquals(r.ok, false);
  assertEquals(r.code, "PRICE_MISMATCH");
});

Deno.test("prix client superieur au catalogue -> PRICE_MISMATCH", () => {
  const r = validatePrice(150, 100, "Paracetamol") as { ok: false; code: string; message: string };
  assertEquals(r.ok, false);
  assertEquals(r.code, "PRICE_MISMATCH");
});
