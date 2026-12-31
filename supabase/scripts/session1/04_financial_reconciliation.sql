-- ============================================================
-- SESSION 1 - Rapprochement financier détaillé (LECTURE SEULE)
-- PHARMA PLUS - Règle financière TTC validée le 19/11/2026
-- ------------------------------------------------------------
-- Complète 02 (détection d'anomalies) par un RAPPORT de rapprochement :
-- valeurs stockées vs dérivées, écarts, arrondis, cohérence remises/paiements.
-- Convention (code : sale_financials.ts + index.ts POST /sales) :
--   unit_price = TTC ; line_total = TTC net après remise de ligne (TVA non ajoutée) ;
--   sales.subtotal = Σ line_total ; total = subtotal − remise globale ; tax_total = TVA extraite.
-- NB : la remise globale (taux/montant) n'est pas persistée par vente ; on contrôle donc
--      les invariants vérifiables (subtotal=Σlignes, total≤subtotal, tax≤total, paiements).
-- ============================================================

\echo '== R1) Rapprochement par vente : stocké vs dérivé =='
-- Sous-requêtes corrélées (évite le produit cartésien sale_items × payments)
SELECT
  s.id,
  s.number,
  s.sale_type,
  s.status,
  s.subtotal                         AS stored_subtotal,
  (SELECT COALESCE(ROUND(SUM(si.line_total),2),0) FROM public.sale_items si WHERE si.sale_id = s.id) AS derived_subtotal,
  ROUND(s.subtotal - (SELECT COALESCE(SUM(si.line_total),0) FROM public.sale_items si WHERE si.sale_id = s.id), 2) AS delta_subtotal,
  s.total                            AS stored_total,
  s.discount_total,
  s.tax_total,
  (s.total - s.subtotal)             AS global_discount_implied,
  s.paid_amount,
  (SELECT COALESCE(ROUND(SUM(pm.amount),2),0) FROM public.payments pm WHERE pm.sale_id = s.id AND pm.status = 'completed') AS payments_sum,
  ROUND(s.paid_amount - (SELECT COALESCE(SUM(pm.amount),0) FROM public.payments pm WHERE pm.sale_id = s.id AND pm.status = 'completed'), 2) AS delta_paid,
  s.change_amount,
  GREATEST(0, s.paid_amount - s.total) AS change_expected
FROM public.sales s
ORDER BY s.created_at DESC
LIMIT 500;

\echo '== R2) Lignes : écart line_total stocké vs formule TTC =='
SELECT
  si.id, si.sale_id, si.quantity, si.unit_price, si.discount_percent,
  si.line_total                       AS stored_line_total,
  ROUND(si.quantity * si.unit_price
        * (1 - LEAST(GREATEST(COALESCE(si.discount_percent,0),0),100)/100.0), 2) AS expected_line_total,
  ROUND(si.line_total - si.quantity * si.unit_price
        * (1 - LEAST(GREATEST(COALESCE(si.discount_percent,0),0),100)/100.0), 2) AS delta
FROM public.sale_items si
WHERE si.quantity > 0
ORDER BY ABS(si.line_total - si.quantity * si.unit_price
        * (1 - LEAST(GREATEST(COALESCE(si.discount_percent,0),0),100)/100.0)) DESC
LIMIT 500;

\echo '== R3) Arrondis : montants stockés à <= 2 décimales (imposé par numeric(14,2) ; vérification des dérivés) =='
SELECT 'rounding_subtotal' AS check_name, COUNT(*) AS nb_ventes
FROM public.sales
WHERE subtotal <> ROUND(subtotal, 2)
   OR total    <> ROUND(total, 2)
   OR tax_total<> ROUND(tax_total, 2)
   OR paid_amount <> ROUND(paid_amount, 2)
   OR change_amount <> ROUND(change_amount, 2);

\echo '== R4) Cohérence remises : discount_percent borné [0,100], discount_total >= 0 =='
SELECT 'discount_percent_range' AS check_name, COUNT(*) AS nb_lignes_invalides
FROM public.sale_items
WHERE discount_percent < 0 OR discount_percent > 100;

SELECT 'discount_total_negative' AS check_name, COUNT(*) AS nb_ventes
FROM public.sales
WHERE discount_total < 0;

\echo '== R5) Cohérence monnaie rendue : change_amount = max(0, paid − total) =='
SELECT 'change_inconsistent' AS check_name, s.id, s.number,
       s.paid_amount, s.total, s.change_amount,
       GREATEST(0, s.paid_amount - s.total) AS change_expected,
       ROUND(s.change_amount - GREATEST(0, s.paid_amount - s.total), 2) AS delta
FROM public.sales s
WHERE ABS(s.change_amount - GREATEST(0, s.paid_amount - s.total)) > 0.01
ORDER BY ABS(s.change_amount - GREATEST(0, s.paid_amount - s.total)) DESC
LIMIT 200;

\echo '== R6) Couverture paiement (pos/online) : paid + 0.009 >= total =='
SELECT 'payment_insufficient' AS check_name, s.id, s.number, s.sale_type,
       s.total, s.paid_amount, (s.total - s.paid_amount) AS shortfall
FROM public.sales s
WHERE s.sale_type IN ('pos','online')
  AND s.paid_amount + 0.009 < s.total
ORDER BY (s.total - s.paid_amount) DESC
LIMIT 200;

\echo '== R7) Références : doublons de numéro par pharmacie =='
SELECT 'duplicate_sale_number' AS check_name, pharmacy_id, number, COUNT(*) AS nb
FROM public.sales
GROUP BY pharmacy_id, number
HAVING COUNT(*) > 1;
