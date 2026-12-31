-- SESSION 1 - Audit schema financier (lecture seule)
-- N'ex?cute aucune modification. ? lancer sur DB locale isol?e ou staging lecture seule.

SELECT table_schema, table_name, column_name, data_type, numeric_precision, numeric_scale, is_nullable, column_default
FROM information_schema.columns
WHERE table_schema = 'public'
  AND (
    column_name ILIKE '%price%'
    OR column_name ILIKE '%amount%'
    OR column_name ILIKE '%total%'
    OR column_name ILIKE '%tax%'
    OR column_name ILIKE '%tva%'
    OR column_name ILIKE '%discount%'
    OR column_name ILIKE '%remise%'
    OR column_name ILIKE '%ttc%'
    OR column_name ILIKE '%ht%'
    OR column_name ILIKE '%cost%'
    OR column_name ILIKE '%subtotal%'
  )
ORDER BY table_name, ordinal_position;

-- Types non NUMERIC/DECIMAL pour colonnes mon?taires (doit ?tre vide)
SELECT table_schema, table_name, column_name, data_type
FROM information_schema.columns
WHERE table_schema = 'public'
  AND (
    column_name ILIKE '%price%' OR column_name ILIKE '%amount%' OR column_name ILIKE '%total%'
    OR column_name ILIKE '%tax%' OR column_name ILIKE '%tva%' OR column_name ILIKE '%discount%'
    OR column_name ILIKE '%cost%' OR column_name ILIKE '%subtotal%'
  )
  AND data_type NOT IN ('numeric','integer','bigint','smallint')
ORDER BY table_name, column_name;
