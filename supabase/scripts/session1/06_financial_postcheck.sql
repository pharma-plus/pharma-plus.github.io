-- ============================================================
-- SESSION 1 - Postcheck financier (LECTURE SEULE)
-- PHARMA PLUS - À exécuter APRÈS 04/05 (qui rollback) pour vérifier la propreté.
-- Critères : aucune donnée de test persistante, aucun nouvel écart financier,
--            intégrité des références, cohérence des totaux, aucune modification non prévue.
-- ============================================================

\set ON_ERROR_STOP on

\echo '== P1) Absence de données de test persistantes (UUID de scénario) =='
SELECT 'P1_test_data_residual' AS check_name,
  (SELECT COUNT(*) FROM sales      WHERE id::text LIKE 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa__') AS sales_test,
  (SELECT COUNT(*) FROM sale_items WHERE id::text LIKE 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaa__') AS sale_items_test,
  (SELECT COUNT(*) FROM payments   WHERE id::text LIKE 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbba_') AS payments_test,
  (SELECT COUNT(*) FROM pharmacies WHERE id::text LIKE '11111111-1111-1111-1111-111111111111') AS pharmacy_test,
  (SELECT COUNT(*) FROM medications WHERE id::text LIKE '55555555-5555-5555-5555-5555555555__') AS medications_test;

\echo '== P2) Aucun nouvel écart financier (résumé des contrôles 02 — chaque compteur doit être 0) =='
SELECT 'P2_financial_anomalies' AS check_name,
  (SELECT COUNT(*) FROM public.sales
     WHERE subtotal < 0 OR discount_total < 0 OR tax_total < 0 OR total < 0
        OR paid_amount < 0 OR change_amount < 0)                                   AS sales_negative,
  (SELECT COUNT(*) FROM public.sales WHERE total > subtotal + 0.05)                AS total_gt_subtotal,
  (SELECT COUNT(*) FROM public.sales WHERE tax_total > total + 0.05)               AS tax_gt_total,
  (SELECT COUNT(*) FROM public.sales WHERE number IS NULL OR btrim(number) = '')   AS missing_reference,
  (SELECT COUNT(*) FROM public.payments WHERE amount <= 0)                         AS invalid_payments;

\echo '== P3) Cohérence subtotal = Σ line_total (écart > 0.05 doit être vide) =='
SELECT 'P3_subtotal_vs_lines' AS check_name, s.id, s.number,
       (s.subtotal - COALESCE((SELECT ROUND(SUM(si.line_total),2) FROM sale_items si WHERE si.sale_id=s.id),0)) AS delta
FROM public.sales s
WHERE ABS(s.subtotal - COALESCE((SELECT ROUND(SUM(si.line_total),2) FROM sale_items si WHERE si.sale_id=s.id),0)) > 0.05
LIMIT 100;

\echo '== P4) Intégrité référentielle : lignes orphelines (sale_id inexistant) =='
SELECT 'P4_orphan_sale_items' AS check_name, COUNT(*) AS nb
FROM public.sale_items si
LEFT JOIN public.sales s ON s.id = si.sale_id
WHERE s.id IS NULL;

SELECT 'P4_orphan_payments' AS check_name, COUNT(*) AS nb
FROM public.payments p
LEFT JOIN public.sales s ON s.id = p.sale_id
WHERE p.sale_id IS NOT NULL AND s.id IS NULL;

\echo '== P5) Volumétrie finale (état de la base après rollback) =='
SELECT 'P5_volumetry' AS check_name,
  (SELECT COUNT(*) FROM public.sales)      AS sales,
  (SELECT COUNT(*) FROM public.sale_items) AS sale_items,
  (SELECT COUNT(*) FROM public.payments)   AS payments,
  (SELECT COUNT(*) FROM public.pharmacies) AS pharmacies;

\echo '== POSTCHECK TERMINÉ : tous les compteurs P1/P2/P4 doivent être à 0 et P3 vide =='
