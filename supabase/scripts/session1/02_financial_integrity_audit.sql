-- ============================================================
-- SESSION 1 - Audit d'intégrité financière (LECTURE SEULE)
-- PHARMA PLUS - Règle financière TTC validée le 19/11/2026
-- ------------------------------------------------------------
-- Ne corrige rien. Rapporte les anomalies avant toute migration.
-- Convention vérifiée dans le code (sale_financials.ts + index.ts POST /sales) :
--   · unit_price  = PPV = prix TTC (TVA incluse).
--   · line_total  = TTC net après remise de ligne (TVA incluse, NON ajoutée).
--   · sales.subtotal = Σ sale_items.line_total (Σ TTC nets après remises de ligne).
--   · sales.total    = subtotal − remise globale ≤ subtotal (remise globale ≥ 0).
--   · sales.tax_total= TVA EXTRAITE du total (≤ total), répartie au prorata.
--   · paid_amount  = Σ paiements ; change_amount = max(0, paid − total).
-- NB base LIVE : sale_items.line_total est une colonne GENERATED ALWAYS
-- (ancienne formule HT+TVA, créée hors dépôt) en attente de la migration
-- d'alignement fn_sale_item_line_total_ttc ; le contrôle C reflète la cible TTC.
-- ============================================================

-- A) Ventes : montants négatifs non autorisés
SELECT 'sales_negative' AS check_name, id, number,
       subtotal, discount_total, tax_total, total, paid_amount, change_amount
FROM public.sales
WHERE subtotal < 0 OR discount_total < 0 OR tax_total < 0
   OR total < 0 OR paid_amount < 0 OR change_amount < 0;

-- B) Ventes : subtotal header doit égaler la somme des line_total
SELECT 'sales_subtotal_vs_lines' AS check_name,
       s.id, s.number, s.subtotal,
       COALESCE(SUM(si.line_total),0) AS lines_total,
       (s.subtotal - COALESCE(SUM(si.line_total),0)) AS delta
FROM public.sales s
LEFT JOIN public.sale_items si ON si.sale_id = s.id
GROUP BY s.id, s.number, s.subtotal
HAVING ABS(s.subtotal - COALESCE(SUM(si.line_total),0)) > 0.05
ORDER BY ABS(s.subtotal - COALESCE(SUM(si.line_total),0)) DESC
LIMIT 200;

-- C) Lignes de vente : line_total = TTC net après remise de ligne (règle validée)
--    line_total attendu = round2(quantity × unit_price × (1 − clamp(discount_percent,0,100)/100))
--    unit_price = TTC ; remise de ligne en % ; la TVA n'est PAS ajoutée (elle est extraite au niveau vente).
SELECT 'sale_items_line_total_check' AS check_name,
       si.id, si.sale_id, si.quantity, si.unit_price, si.tva_rate,
       si.discount_percent, si.line_total,
       ROUND(si.quantity * si.unit_price
             * (1 - LEAST(GREATEST(COALESCE(si.discount_percent,0),0),100)/100.0), 2) AS line_total_attendu,
       (si.line_total - ROUND(si.quantity * si.unit_price
             * (1 - LEAST(GREATEST(COALESCE(si.discount_percent,0),0),100)/100.0), 2)) AS delta
FROM public.sale_items si
WHERE si.quantity > 0
  AND ABS(si.line_total - ROUND(si.quantity * si.unit_price
        * (1 - LEAST(GREATEST(COALESCE(si.discount_percent,0),0),100)/100.0), 2)) > 0.01
LIMIT 200;

-- D) Achats : total header vs lignes (table réelle : purchase_orders / purchase_order_items)
--    Règle indicative : total ≈ Σ(quantité × coût × (1+tva) × (1−%remise) − remise fixe)
SELECT 'purchase_orders_header_vs_lines' AS check_name,
       p.id, p.number,
       p.subtotal, p.discount_total, p.tax_total, p.total,
       COALESCE(SUM(pi.quantity_ordered * pi.unit_cost
             * (1 + COALESCE(pi.tax_rate,0)/100.0)
             * (1 - COALESCE(pi.discount_percent,0)/100.0) - COALESCE(pi.discount,0)),0) AS lines_total,
       (p.total - COALESCE(SUM(pi.quantity_ordered * pi.unit_cost
             * (1 + COALESCE(pi.tax_rate,0)/100.0)
             * (1 - COALESCE(pi.discount_percent,0)/100.0) - COALESCE(pi.discount,0)),0)) AS delta
FROM public.purchase_orders p
LEFT JOIN public.purchase_order_items pi ON pi.order_id = p.id
GROUP BY p.id, p.number, p.subtotal, p.discount_total, p.tax_total, p.total
HAVING ABS(p.total - COALESCE(SUM(pi.quantity_ordered * pi.unit_cost
       * (1 + COALESCE(pi.tax_rate,0)/100.0)
       * (1 - COALESCE(pi.discount_percent,0)/100.0) - COALESCE(pi.discount,0)),0)) > 0.05
ORDER BY ABS(p.total - COALESCE(SUM(pi.quantity_ordered * pi.unit_cost
       * (1 + COALESCE(pi.tax_rate,0)/100.0)
       * (1 - COALESCE(pi.discount_percent,0)/100.0) - COALESCE(pi.discount,0)),0)) DESC
LIMIT 200;

-- E) Paiements : montants invalides (<= 0) ou orphelins de vente
SELECT 'payments_invalid' AS check_name, id, sale_id, amount, method, status
FROM public.payments
WHERE amount <= 0;

SELECT 'payments_orphan_sale' AS check_name, p.id, p.sale_id, p.amount
FROM public.payments p
LEFT JOIN public.sales s ON s.id = p.sale_id
WHERE p.sale_id IS NOT NULL AND s.id IS NULL;

-- F) Ventes : référence (numéro) manquante ou vide
SELECT 'sales_missing_reference' AS check_name, id, number, created_at
FROM public.sales
WHERE number IS NULL OR btrim(number) = '';

-- G) Ventes : total > subtotal (implique une remise globale négative — invalide)
SELECT 'sales_total_gt_subtotal' AS check_name,
       s.id, s.number, s.subtotal, s.discount_total, s.total,
       (s.total - s.subtotal) AS delta
FROM public.sales s
WHERE s.total > s.subtotal + 0.05
ORDER BY (s.total - s.subtotal) DESC
LIMIT 200;

-- H) Ventes : TVA extraite > total TTC (invalide : la TVA est incluse dans le TTC)
SELECT 'sales_tax_gt_total' AS check_name,
       s.id, s.number, s.tax_total, s.total,
       (s.tax_total - s.total) AS delta
FROM public.sales s
WHERE s.tax_total > s.total + 0.05
ORDER BY (s.tax_total - s.total) DESC
LIMIT 200;

-- I) Ventes : incohérence paiements encaissés vs paid_amount (ventes complétées)
SELECT 'sales_paid_vs_payments' AS check_name,
       s.id, s.number, s.paid_amount,
       COALESCE(SUM(pm.amount),0) AS payments_sum,
       (s.paid_amount - COALESCE(SUM(pm.amount),0)) AS delta
FROM public.sales s
LEFT JOIN public.payments pm ON pm.sale_id = s.id AND pm.status = 'completed'
WHERE s.status = 'completed'
GROUP BY s.id, s.number, s.paid_amount
HAVING ABS(s.paid_amount - COALESCE(SUM(pm.amount),0)) > 0.05
ORDER BY ABS(s.paid_amount - COALESCE(SUM(pm.amount),0)) DESC
LIMIT 200;
