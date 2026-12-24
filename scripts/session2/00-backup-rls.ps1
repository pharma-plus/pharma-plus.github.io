$ErrorActionPreference = "Stop"

# ============================================================================
# SCRIPT DE SAUVEGARDE AVANT MISE À JOUR DES POLITIQUES RLS - SESSION 2
# ============================================================================
# Ce script crée une sauvegarde complète de l'état Git avant modification des
# politiques RLS. Aucune donnée de production n'est touchée. Aucune migration
# SQL n'est exécutée par ce script.
# ============================================================================

$Repo = Get-Location
$Timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
$Backup = Join-Path $Repo "session2-backups\rls-$Timestamp"

New-Item -ItemType Directory -Path $Backup -Force | Out-Null

# 1. État de travail Git non commit
git status --short | Out-File "$Backup\git-status.txt" -Encoding utf8

# 2. Liste complète des branches avec leurs commits
git branch -avv | Out-File "$Backup\git-branches.txt" -Encoding utf8

# 3. Historique des 60 derniers commits sur toutes les branches
git log --all --oneline --decorate -60 | Out-File "$Backup\git-history.txt" -Encoding utf8

# 4. Diff complet du working tree (modifications non stagées)
git diff --binary | Out-File "$Backup\working-tree.patch" -Encoding utf8

# 5. Diff complet de l'index (modifications stagées)
git diff --cached --binary | Out-File "$Backup\staged.patch" -Encoding utf8

# 6. Liste des fichiers non suivis (untracked)
git ls-files --others --exclude-standard | Out-File "$Backup\untracked-files.txt" -Encoding utf8

# 7. Sauvegarde physique des fichiers non suivis
$Untracked = git ls-files --others --exclude-standard

foreach ($File in $Untracked) {
    $Source = Join-Path $Repo $File

    if (Test-Path -LiteralPath $Source -PathType Leaf) {
        $Destination = Join-Path "$Backup\untracked" $File
        $Parent = Split-Path $Destination -Parent

        New-Item -ItemType Directory -Path $Parent -Force | Out-Null

        Copy-Item -LiteralPath $Source -Destination $Destination -Force
    }
}

Write-Host "Sauvegarde : $Backup"
Write-Host "Sauvegarde terminée sans modification Git."