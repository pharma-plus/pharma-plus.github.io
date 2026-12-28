-- SESSION 2 - Audit colonnes sensibles (lecture seule)
-- A executer avant toute modification P0.4.
SELECT table_schema, table_name, column_name, data_type, is_nullable
FROM information_schema.columns
WHERE table_schema = 'public'
  AND (
      column_name ILIKE '%password%'
      OR column_name ILIKE '%pin%'
      OR column_name ILIKE '%token%'
      OR column_name ILIKE '%secret%'
      OR column_name ILIKE '%credential%'
      OR column_name ILIKE '%hash%'
  )
ORDER BY table_name, ordinal_position;

SELECT table_schema, table_name, grantee, privilege_type
FROM information_schema.role_table_grants
WHERE table_schema = 'public'
  AND table_name IN ('users', 'user_sessions')
ORDER BY table_name, grantee, privilege_type;

SELECT table_schema, table_name, column_name, grantee, privilege_type
FROM information_schema.column_privileges
WHERE table_schema = 'public'
  AND table_name IN ('users', 'user_sessions')
ORDER BY table_name, column_name, grantee, privilege_type;
