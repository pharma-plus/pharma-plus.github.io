param(
  [string]$Psql = "psql",
  [string]$DbHost = "127.0.0.1",
  [int]$Port = 55432,
  [string]$Db = "s2test",
  [string]$User = "postgres"
)
$ErrorActionPreference = 'Continue'
function Run-Postcheck([string]$label){
  & $Psql -h $DbHost -p $Port -U $User -d $Db -v ON_ERROR_STOP=1 -f "supabase/scripts/session2/postcheck_session2_rls.sql" > $env:TEMP\opencode\s2_postcheck_mut.out 2>&1
  return $LASTEXITCODE
}
function Run-Sql([string]$sql){
  & $Psql -h $DbHost -p $Port -U $User -d $Db -v ON_ERROR_STOP=1 -c $sql > $env:TEMP\opencode\s2_mut_sql.out 2>&1
  if($LASTEXITCODE -ne 0){ Write-Output "SQL_FAIL: $sql"; exit 2 }
}
$baseline = Run-Postcheck 'baseline'
if($baseline -ne 0){ Write-Output "BASELINE_FAIL exit=$baseline"; exit 1 }
Write-Output "BASELINE_PASS exit=$baseline"

$mutations = @(
  @{name='M1_grant_select_users_to_anon'; apply="GRANT SELECT ON TABLE public.users TO anon;"; revert="REVOKE SELECT ON TABLE public.users FROM anon;"},
  @{name='M2_grant_select_sensitive_column'; apply="GRANT SELECT (password_hash) ON TABLE public.users TO authenticated;"; revert="REVOKE SELECT (password_hash) ON TABLE public.users FROM authenticated;"},
  @{name='M3_grant_update_audit_logs'; apply="GRANT UPDATE ON TABLE public.audit_logs TO authenticated;"; revert="REVOKE UPDATE ON TABLE public.audit_logs FROM authenticated;"},
  @{name='M4_grant_delete_audit_logs'; apply="GRANT DELETE ON TABLE public.audit_logs TO authenticated;"; revert="REVOKE DELETE ON TABLE public.audit_logs FROM authenticated;"},
  @{name='M5_grant_execute_guard_to_anon'; apply="GRANT EXECUTE ON FUNCTION public.fn_guard_users_sensitive_write() TO anon;"; revert="REVOKE EXECUTE ON FUNCTION public.fn_guard_users_sensitive_write() FROM anon;"},
  @{name='M6_grant_sequence_usage_anon'; apply="DO `$`$ BEGIN IF to_regclass('public.audit_logs_id_seq') IS NOT NULL THEN EXECUTE 'GRANT USAGE, UPDATE ON SEQUENCE public.audit_logs_id_seq TO anon'; END IF; END `$`$;"; revert="DO `$`$ BEGIN IF to_regclass('public.audit_logs_id_seq') IS NOT NULL THEN EXECUTE 'REVOKE ALL ON SEQUENCE public.audit_logs_id_seq FROM anon'; END IF; END `$`$;"},
  @{name='M7_create_public_policy'; apply="CREATE POLICY s2_bad_public ON public.users FOR SELECT TO public USING (true);"; revert="DROP POLICY IF EXISTS s2_bad_public ON public.users;"},
  @{name='M8_disable_rls'; apply="ALTER TABLE public.users DISABLE ROW LEVEL SECURITY;"; revert="ALTER TABLE public.users ENABLE ROW LEVEL SECURITY; ALTER TABLE public.users FORCE ROW LEVEL SECURITY;"},
  @{name='M9_bad_search_path'; apply="ALTER FUNCTION public.fn_current_app_user_id() SET search_path = public;"; revert="ALTER FUNCTION public.fn_current_app_user_id() SET search_path = '';"},
  @{name='M10_grant_update_sensitive_column'; apply="GRANT UPDATE (password_hash) ON TABLE public.users TO authenticated;"; revert="REVOKE UPDATE (password_hash) ON TABLE public.users FROM authenticated;"}
)

$allOk = $true
foreach($m in $mutations){
  Run-Sql $m.apply
  $mutExit = Run-Postcheck $m.name
  Run-Sql $m.revert
  $restExit = Run-Postcheck $m.name
  $status = if($mutExit -ne 0 -and $restExit -eq 0){'PASS'} else {'FAIL'; $allOk=$false}
  Write-Output ("{0} | mutated_exit={1} (expect!=0) | restored_exit={2} (expect=0) | {3}" -f $m.name,$mutExit,$restExit,$status)
}
if($allOk){ Write-Output 'MUTATION_ACL=PASS'; exit 0 } else { Write-Output 'MUTATION_ACL=FAIL'; exit 1 }
