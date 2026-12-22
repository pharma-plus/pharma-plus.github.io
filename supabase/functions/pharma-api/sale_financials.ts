// ============================================================
// RÈGLE FINANCIÈRE TTC VALIDÉE LE 19/11/2026 — MODULE PUR
// ============================================================
// Source unique des calculs de vente pour POST /sales (Edge Function).
// Aucune dépendance Deno / base de données : testable avec `deno test`
// (sale_financials.test.ts) et strictement alignée sur calculations.dart
// côté Flutter (même règle, mêmes arrondis).
//
// · Les prix publics marocains (PPV) sont TTC.
// · Les remises s'appliquent sur le TTC.
// · La TVA est EXTRAITE du TTC après remise (jamais ajoutée), au taux
//   propre à chaque produit, répartie au prorata après remise globale.
// · Le total à payer = le TTC net après remises.
// · Le serveur reste l'AUTORITÉ FINALE sur les montants.
// ============================================================

/** Arrondi commercial au centime (identique à round2 de calculations.dart). */
export function round2(v: number): number {
  return Math.round(v * 100) / 100;
}

/** Extrait la TVA incluse d'un montant TTC. [ratePct] est un taux EN
 *  POURCENT (ex. 20 pour 20 %). TVA = TTC − TTC / (1 + taux/100). */
export function includedVat(ttc: number, ratePct: number): number {
  if (ttc <= 0 || ratePct <= 0) return 0;
  return round2(ttc - ttc / (1 + ratePct / 100));
}

/** Ligne d'entrée déjà résolue (médicament du catalogue trouvé). */
export interface SaleItemInput {
  medicationId: string;
  quantity: number; // ≤ 0 ignoré
  unitPrice: number; // prix TTC (PPV)
  discountPct: number; // remise de ligne en % (bornée 0-100)
  tvaRate: number; // taux de TVA du produit EN % (ex. 20)
  unitCost: number; // coût d'achat unitaire
}

/** Ligne de vente calculée (champs sale_items ; lot_id ajouté par l'appelant). */
export interface SaleRowResult {
  medication_id: string;
  quantity: number;
  unit_price: number;
  cost_price: number;
  tva_rate: number;
  discount: number;
  line_total: number; // TTC net après remise de ligne (round2)
}

export interface SaleFinancials {
  rows: SaleRowResult[];
  subtotal: number; // Σ TTC nets après remises de ligne
  discountTotal: number; // Σ remises de ligne (brut, non arrondi)
  taxTotal: number; // TVA incluse recalculée après remise globale
  costTotal: number;
  lineCount: number;
  globalDiscount: number; // remise globale arrondie, plafonnée au subtotal
  netAfterGlobal: number; // TTC net après remise globale
  total: number; // = netAfterGlobal : montant à payer / encaissé
  discountTotalAll: number;
}

/** Calcule tous les montants financiers d'une vente (règle TTC).
 *  Reproduction EXACTE du bloc historique de POST /sales (commit 907ff17+). */
export function computeSaleFinancials(
  items: SaleItemInput[],
  globalDiscPct: number,
  globalDiscAmt: number,
): SaleFinancials {
  let subtotal = 0,
    discountTotal = 0,
    taxTotal = 0,
    costTotal = 0,
    lineCount = 0;
  const vatLines: Array<{ netTtc: number; tvaRate: number }> = [];
  const rows: SaleRowResult[] = [];
  for (const it of items) {
    const qty = Number(it.quantity ?? 0);
    if (qty <= 0) continue;
    const unitPrice = Number(it.unitPrice ?? 0);
    const discountPct = Number(it.discountPct ?? 0);
    const tvaRate = Number(it.tvaRate ?? 0);
    const unitCost = Number(it.unitCost ?? 0);
    // RÈGLE VALIDÉE 19/11/2026 : PPV = prix TTC. La remise s'applique au
    // TTC, puis la TVA est extraite de la base taxable après remise, au
    // taux propre du produit. Aucune TVA ajoutée, aucun taux unique.
    const grossTtc = unitPrice * qty;
    const discountAmt =
      grossTtc * (Math.min(100, Math.max(0, discountPct)) / 100);
    const netTtc = round2(grossTtc - discountAmt);
    const cost = unitCost * qty;
    subtotal += netTtc;
    discountTotal += discountAmt;
    costTotal += cost;
    lineCount += qty;
    vatLines.push({ netTtc, tvaRate });
    rows.push({
      medication_id: it.medicationId,
      quantity: qty,
      unit_price: unitPrice,
      cost_price: unitCost,
      tva_rate: tvaRate,
      discount: discountPct,
      line_total: netTtc,
    });
  }
  // Remise globale : assise sur le TTC net après remises de ligne,
  // plafonnée au TTC (jamais subtotal + TVA).
  let globalDiscount = 0;
  if (globalDiscPct > 0) {
    globalDiscount = subtotal * (globalDiscPct / 100);
  } else if (globalDiscAmt > 0) {
    globalDiscount = globalDiscAmt;
  }
  globalDiscount = round2(Math.min(globalDiscount, subtotal));
  const netAfterGlobal = round2(subtotal - globalDiscount);
  // TVA incluse recalculée APRÈS remise globale, répartie au prorata
  // de chaque ligne, avec le taux de cette ligne.
  if (netAfterGlobal > 0 && subtotal > 0) {
    for (const l of vatLines) {
      if (l.netTtc <= 0) continue;
      const share = (l.netTtc / subtotal) * netAfterGlobal;
      taxTotal += includedVat(share, l.tvaRate);
    }
    taxTotal = round2(taxTotal);
  }
  // Le montant à payer est le TTC net : c'est aussi le montant encaissé.
  return {
    rows,
    subtotal,
    discountTotal,
    taxTotal,
    costTotal,
    lineCount,
    globalDiscount,
    netAfterGlobal,
    total: netAfterGlobal,
    discountTotalAll: round2(discountTotal + globalDiscount),
  };
}

/** Résultat de validation du paiement (fix 15/10) : une vente comptée
 *  (pos, cash, online) ne peut être acceptée pour moins que son total TTC
 *  — avant ce contrôle un sous-paiement silencieux passait. Les ventes à
 *  crédit (solde facturé) et les réservations (acompte) sont exemptées à
 *  dessein. Tolérance d'arrondi identique au client Flutter (+0.009). */
export interface PaymentOutcome {
  ok: boolean;
  paidAmount: number;
  changeAmount: number;
  paymentMethod: string;
  error?: { code: string; message: string };
}

export function computePaymentOutcome(
  payments: Array<{ [key: string]: unknown; amount?: unknown; method?: unknown }>,
  saleType: string,
  total: number,
): PaymentOutcome {
  const paidAmount = payments.reduce(
    (s: number, p) => s + Number(p.amount ?? 0),
    0,
  );
  const changeAmount = Math.max(0, paidAmount - total);
  const paymentMethod = (payments[0]?.method as string | undefined) ?? "cash";
  for (const p of payments) {
    const amt = Number(p.amount ?? 0);
    if (!Number.isFinite(amt) || amt < 0) {
      return {
        ok: false,
        paidAmount,
        changeAmount,
        paymentMethod,
        error: {
          code: "VALIDATION",
          message: "Montant de paiement invalide (>= 0 attendu)",
        },
      };
    }
  }
  if (
    ["pos", "cash", "online"].includes(saleType) &&
    paidAmount + 0.009 < total
  ) {
    return {
      ok: false,
      paidAmount,
      changeAmount,
      paymentMethod,
      error: {
        code: "PAYMENT_INSUFFISANT",
        message: `Montant encaissé (${paidAmount.toFixed(2)}) inférieur au total TTC (${total.toFixed(2)})`,
      },
    };
  }
  return { ok: true, paidAmount, changeAmount, paymentMethod };
}

/** Réponse idempotente hors-ligne : quand le clientSaleId existe déjà, la
 *  vente EXISTANTE est renvoyée (duplicate: true) SANS aucune nouvelle
 *  transaction — jamais de double vente sur rejeu réseau. */
/**
 * Valide que le prix envoye par le client correspond au prix catalogue
 * (regle A04 : le prix de vente est l'AUTORITE du catalogue, pas du client).
 *
 * Retourne un objet { ok: true } si le prix client est absent, nul, ou
 * differ du prix catalogue de moins de 0,01 MAD (tolerance arrondi).
 * Retourne { ok: false, code, message } si divergence significative.
 */
export function validatePrice(
  clientPrice: number | undefined | null,
  catalogPrice: number | undefined | null,
  medicationName: string,
): { ok: true } | { ok: false; code: string; message: string } {
  const cat = Number(catalogPrice ?? 0);
  const cli = Number(clientPrice ?? 0);
  if (!Number.isFinite(cli) || cli <= 0) return { ok: true };
  if (Math.abs(cli - cat) > 0.01) {
    return {
      ok: false,
      code: "PRICE_MISMATCH",
      message: `Prix incoherent pour ${medicationName}: catalogue ${cat} MAD, client ${cli} MAD`,
    };
  }
  return { ok: true };
}

export function buildDuplicateSaleResponse(
  existingSale: { id: unknown; number: unknown; total: unknown },
  lineCount: number,
) {
  return {
    data: {
      id: existingSale.id,
      number: existingSale.number,
      total: existingSale.total,
      lineCount,
      duplicate: true,
    },
  };
}
