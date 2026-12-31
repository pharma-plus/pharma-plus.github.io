<#
.SYNOPSIS
  SESSION 1 - Diagnostic Staging Supabase (PHARMA PLUS) - LECTURE SEULE.
.DESCRIPTION
  Prepare et execute les controles de disponibilite/identite du projet Staging
  fsonhwzqkxbpltbwkgvz, liste les migrations locales attendues, et rappelle la
  procedure de postcheck financier + rollback. NE contourne JAMAIS les permissions
  ou l'authentification. N'applique AUCUNE migration. N'utilise PAS la Production
  comme substitut au Staging.
.NOTES
  A relancer des que le proprietaire reactive le Staging (avec autorisations).
.EXAMPLE
  .\07_staging_diagnostics.ps1
#>
[CmdletBinding()]
param(
  [string]$ProjectRef = "fsonhwzqkxbpltbwkgvz",
  [string]$RepoRoot = "",
  [switch]$IncludeProduction   # OPTION DANGER: ne pas utiliser pour valider le Staging
)

$ErrorActionPreference = "Continue"
if (-not $RepoRoot) {
  $scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
  $RepoRoot = (Resolve-Path (Join-Path $scriptDir "..\..\..")).Path
}
$stagingHost = "$ProjectRef.supabase.co"
$stagingUrl  = "https://$stagingHost"
$timestamp   = Get-Date -Format "yyyy-MM-dd HH:mm:ss"

function Log([string]$m) { Write-Host ("[{0}] {1}" -f (Get-Date -Format "HH:mm:ss"), $m) }

Log "==== SESSION 1 - DIAGNOSTIC STAGING (lecture seule) ===="
Log "Horodatage: $timestamp"
Log "Projet Staging attendu: $ProjectRef  ->  $stagingUrl"

# 1) Diagnostic DNS
Log "--- 1) Diagnostic DNS ---"
try {
  $dns = Resolve-DnsName -Name $stagingHost -ErrorAction Stop
  Log "DNS OK: $stagingHost resout -> $($dns.IPAddress -join ', ')$($dns.NameAnswer | ForEach-Object { $_.IPAddress })"
  $dnsOk = $true
} catch {
  Log "DNS ECHEC: $stagingHost non resolvable ($($_.Exception.Message))."
  Log "  -> Staging probablement INACTIF/PARSE. Action proprietaire requise (dashboard Supabase: Restore/Unpause)."
  $dnsOk = $false
}

# 2) Controle de disponibilite Supabase (HTTP)
Log "--- 2)Disponibilite Supabase (HTTP) ---"
if ($dnsOk) {
  foreach ($path in @("/rest/v1/", "/auth/v1/health")) {
    try {
      $r = Invoke-WebRequest -Uri ($stagingUrl + $path) -Method Get -TimeoutSec 10 -UseBasicParsing -ErrorAction Stop
      Log "HTTP OK: $path -> $($r.StatusCode)"
    } catch {
      $code = $null
      if ($_.Exception.Response) { $code = [int]$_.Exception.Response.StatusCode }
      Log "HTTP $path -> pas de reponse 200 (code=$(if($code){$code}else{'KO'}) / $($_.Exception.Message))."
    }
  }
} else {
  Log "DNS KO -> controle HTTP ignore (hote inaccessible)."
}

# 3) Verif d'identite du projet (si accessible) - SANS contournement d'auth
Log "--- 3) Identite du projet ---"
Log "L'identite exacte (project ref) doit etre confirmee via le dashboard Supabase par le proprietaire."
Log "Ce script ne tente AUCUN contournement de permissions/authentification."
if ($IncludeProduction) {
  Log "AVERTISSEMENT: -IncludeProduction actif. La Production NE DOIT PAS remplacer le Staging. Usage dechange."
}

# 4) Liste des migrations locales attendues
Log "--- 4) Migrations locales attendues (supabase/migrations) ---"
$migDir = Join-Path $RepoRoot "supabase\migrations"
if (Test-Path $migDir) {
  $migs = Get-ChildItem -Path $migDir -Filter "*.sql" | Sort-Object Name
  Log "Total migrations locales: $($migs.Count)"
  $migs | ForEach-Object { Log "  - $($_.Name)" }
  Log "A comparer avec l'historique distant (supabase_migrations.schema_migrations) DES que Staging accessible + autorisation."
} else {
  Log "Repertoire migrations introuvable: $migDir"
}

# 5) Postcheck financier a executer sur Staging (des autorisation)
Log "--- 5) Postcheck financier (a executer sur Staging des autorisation) ---"
Log "  - Executer 01/02/04/06 (lectures seules) via 03_run_financial_audits.ps1 en visant le Staging."
Log "  - Verifier: totaux TTC coherents (subtotal=Σ line_total, total<=subtotal, tax<=total), paiements, references."
Log "  - NE RIEN corriger sans diagnostic precise + SQL de correction valide + autorisation."

# 6) Procedure de rollback (documentee)
Log "--- 6) Procedure de rollback (documentee, NON appliquee ici) ---"
Log "  1) Capturer l'etat initial (schema + donnees financieres) avant toute migration."
Log "  2) Toute migration doit etre transactionnelle et disposant d'un script de rollback testé en base isolée."
Log "  3) En cas d'echec: executer le rollback, revérifier l'etat == etat initial, puis réappliquer si necessaire."
Log "  4) Jamais de rollback destructif sans sauvegarde verifye."

Log "==== FIN DIAGNOSTIC STAGING ===="
Log "Resultat DNS: $(if($dnsOk){'OK'}else{'ECHEC (Staging inaccessible)'})"
Log "Aucune migration appliquee. Aucune donnee modifiee. Lecture seule."
