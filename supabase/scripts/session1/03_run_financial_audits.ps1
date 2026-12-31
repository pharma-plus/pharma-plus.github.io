<#
.SYNOPSIS
  SESSION 1 - Orchestrateur d'audits financiers PHARMA PLUS (règle TTC 19/11/2026).
.DESCRIPTION
  Vérifie la disponibilité de PostgreSQL et la connexion à la base locale isolée,
  exécute les scripts SQL 01, 02, 04, 05, 06 dans l'ordre, capture stdout/stderr,
  codes de sortie et durées, s'arrête au premier échec SQL, et produit un rapport
  horodaté. Lecture seule côté données (05 est en transaction+ROLLBACK ; 06 vérifie la propreté).
.EXAMPLE
  .\03_run_financial_audits.ps1 -Port 55433
#>
[CmdletBinding()]
param(
  [string]$Psqldir = "C:\Program Files\PostgreSQL\18\bin",
  [string]$PgHost = "127.0.0.1",
  [string]$Port   = "55433",
  [string]$PgUser = "postgres",
  [string]$PgDb   = "postgres",
  [string]$ScriptDir = "",
  [string]$ReportDir = ""
)

$ErrorActionPreference = "Stop"
if (-not $ScriptDir) { $ScriptDir = $PSScriptRoot }
if (-not $ReportDir) { $ReportDir = Join-Path $ScriptDir "reports" }
$psql = Join-Path $Psqldir "psql.exe"
$timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
if (-not (Test-Path $ReportDir)) { New-Item -ItemType Directory -Path $ReportDir -Force | Out-Null }
$reportPath = Join-Path $ReportDir "audit_report_$timestamp.txt"

function Write-Report {
  param([string]$Text)
  $line = "[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Text
  Write-Host $line
  Add-Content -Path $reportPath -Value $line -Encoding UTF8
}

function Invoke-SqlScript {
  param([string]$Name, [string]$File)
  if (-not (Test-Path $File)) {
    Write-Report "ERREUR: script introuvable -> $File"
    return @{ Name=$Name; Exit=-1; DurationMs=0; Output="FICHIER INTROUVABLE: $File"; Status="MISSING" }
  }
  Write-Report "EXECUTION: $Name ($([System.IO.Path]::GetFileName($File)))"
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  $output = & $psql -h $PgHost -p $Port -U $PgUser -d $PgDb -v ON_ERROR_STOP=1 -f $File 2>&1
  $exit = $LASTEXITCODE
  $sw.Stop()
  $outText = ($output | Out-String).Trim()
  $status = if ($exit -eq 0) { "OK" } else { "ECHEC" }
  Write-Report ("  -> exit={0} duree={1}ms statut={2}" -f $exit, $sw.ElapsedMilliseconds, $status)
  # Journal complet dans un fichier annexe
  $logFile = Join-Path $ReportDir ("{0}_{1}.log" -f $Name, $timestamp)
  Set-Content -Path $logFile -Value $outText -Encoding UTF8
  Write-Report "  -> journal: $logFile"
  return @{ Name=$Name; Exit=$exit; DurationMs=$sw.ElapsedMilliseconds; Output=$outText; Status=$status; Log=$logFile }
}

Write-Report "==== SESSION 1 - AUDITS FINANCIERS (règle TTC 19/11/2026) ===="
Write-Report "Rapport: $reportPath"

# 1) Disponibilité de PostgreSQL (binaire)
if (-not (Test-Path $psql)) {
  Write-Report "BLOCAGE: psql.exe introuvable dans $Psqldir"
  exit 2
}
Write-Report "OK: psql.exe -> $psql"

# 2) Connexion à la base locale isolée
Write-Report "TEST CONNEXION: $PgUser@$PgHost`:$Port/$PgDb"
$conn = & $psql -h $PgHost -p $Port -U $PgUser -d $PgDb -tAc "SELECT 'CONNECTED';" 2>&1
$connExit = $LASTEXITCODE
if ($connExit -ne 0 -or "$conn".Trim() -ne "CONNECTED") {
  Write-Report "BLOCAGE: connexion base impossible (exit=$connExit). Base locale isolée démarrée ? (pg_ctl ... -p $Port)"
  Write-Report "Sortie: $conn"
  exit 3
}
Write-Report "OK: connexion base établie"

# 3) Exécution des scripts dans l'ordre (arrêt au premier échec SQL)
$scripts = @(
  @{ Name="01_schema_audit";    File=(Join-Path $ScriptDir "01_financial_schema_audit.sql") },
  @{ Name="02_integrity_audit"; File=(Join-Path $ScriptDir "02_financial_integrity_audit.sql") },
  @{ Name="04_reconciliation";  File=(Join-Path $ScriptDir "04_financial_reconciliation.sql") },
  @{ Name="05_edge_cases";      File=(Join-Path $ScriptDir "05_financial_edge_cases.sql") },
  @{ Name="06_postcheck";       File=(Join-Path $ScriptDir "06_financial_postcheck.sql") }
)

$results = @()
foreach ($s in $scripts) {
  $r = Invoke-SqlScript -Name $s.Name -File $s.File
  $results += $r
  if ($r.Exit -ne 0) {
    Write-Report "ARRUT: échec SQL détecté sur '$($s.Name)' (exit=$($r.Exit)). Exécution interrompue."
    Write-Report "==== FIN ANTICIPEE (erreur) ===="
    exit $r.Exit
  }
}

# 4) Résumé final
Write-Report "==== RESUME ===="
foreach ($r in $results) {
  Write-Report ("  {0,-22} exit={1} statut={2} duree={3}ms" -f $r.Name, $r.Exit, $r.Status, $r.DurationMs)
}
$allOk = ($results | Where-Object { $_.Exit -ne 0 }).Count -eq 0
if ($allOk) {
  Write-Report "RESULTAT: TOUS LES AUDITS OK (exit=0). Vérifier les journaux pour les anomalies remontées."
  Write-Report "==== FIN (succes) ===="
  exit 0
} else {
  Write-Report "RESULTAT: au moins un audit en echec."
  Write-Report "==== FIN (echec) ===="
  exit 1
}
