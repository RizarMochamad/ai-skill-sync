[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$LibraryRoot = "$PSScriptRoot\..\skills",

    [Parameter(Mandatory = $false)]
    [string]$BackupPath = "$PSScriptRoot\..\backups\skills-backup.zip",

    [Parameter(Mandatory = $false)]
    [string]$QuarantineRoot = "$PSScriptRoot\..\_quarantine",

    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib\Common.ps1"
$LibraryRoot = Resolve-WorkspacePath $LibraryRoot
$BackupPath = Resolve-WorkspacePath $BackupPath
$QuarantineRoot = Resolve-WorkspacePath $QuarantineRoot

function Backup-SkillTargets {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][hashtable]$Targets,
        [Parameter(Mandatory = $true)][string]$BackupPath,
        [switch]$DryRun
    )

    Assert-AllowedPath $BackupPath
    foreach ($path in $Targets.Values) { Assert-AllowedPath $path }
    if ($DryRun) {
        Write-Host "[DRYRUN] Would back up skill targets to $BackupPath (junction manifest only)"
        return
    }

    $tempBackupDir = Join-Path $env:TEMP ('skillbackup-staging-' + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $tempBackupDir | Out-Null
    try {
        $junctions = @{}
        $hasBackupContent = $false
        foreach ($tool in $Targets.Keys) {
            # Tool names become ZIP directory names.
            if ($tool -notmatch '^[a-zA-Z0-9_-]+$') { throw "Nama tool tidak valid: $tool" }
            $tPath = $Targets[$tool]
            if (-not (Test-Path -LiteralPath $tPath) -and -not (Test-IsReparsePoint $tPath)) { continue }
            $hasBackupContent = $true
            $junctions[$tool] = @()
            $stack = New-Object 'System.Collections.Generic.Stack[object]'
            $stack.Push(@{ Path = $tPath; Name = '.' })
            while ($stack.Count -gt 0) {
                $entry = $stack.Pop()
                Assert-AllowedPath $entry.Path
                $item = Get-Item -LiteralPath $entry.Path -Force
                if (Test-IsReparsePoint $entry.Path) {
                    if ($item.LinkType -ne 'Junction') { throw "Reparse point bukan junction: $($entry.Path)" }
                    $linkTarget = @($item.Target)[0]
                    Assert-AllowedPath $linkTarget
                    $junctions[$tool] += @{ name = $entry.Name; target = $linkTarget }
                    continue
                }
                $dest = Join-Path $tempBackupDir $tool
                if ($entry.Name -ne '.') { $dest = Join-Path $dest $entry.Name }
                if ($item.PSIsContainer) {
                    New-Item -ItemType Directory -Path $dest -Force | Out-Null
                    foreach ($child in @(Get-ChildItem -LiteralPath $entry.Path -Force)) {
                        $relative = $child.Name
                        if ($entry.Name -ne '.') { $relative = Join-Path $entry.Name $child.Name }
                        $stack.Push(@{ Path = $child.FullName; Name = $relative })
                    }
                }
                else { Copy-Item -LiteralPath $entry.Path -Destination $dest -Force }
            }
        }
        if ($hasBackupContent) {
            $junctions | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $tempBackupDir 'junctions.json') -Encoding UTF8
            $backupParent = Split-Path -Parent ([IO.Path]::GetFullPath($BackupPath))
            New-Item -ItemType Directory -Path $backupParent -Force | Out-Null
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            # Build first; do not discard the previous backup if compression fails.
            $stagedZip = $tempBackupDir + '.zip'
            try {
                [System.IO.Compression.ZipFile]::CreateFromDirectory($tempBackupDir, $stagedZip)
                Move-Item -LiteralPath $stagedZip -Destination $BackupPath -Force
            }
            finally {
                if (Test-Path -LiteralPath $stagedZip) { Remove-Item -LiteralPath $stagedZip -Force }
            }
        }
    }
    finally {
        # Only real files/directories were staged; no junctions are ever created here.
        Remove-Item -LiteralPath $tempBackupDir -Recurse -Force
    }
}

function Install-SkillTargets {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$LibraryRoot,

        [Parameter(Mandatory = $true)]
        [hashtable]$Targets,

        [Parameter(Mandatory = $true)]
        [string]$BackupPath,

        [Parameter(Mandatory = $true)]
        [string]$QuarantineRoot,

        # Tanpa ini backup yang sudah ada tidak ditimpa: backup pertama (sebelum
        # junction) adalah satu-satunya titik rollback ke kondisi asli.
        [switch]$RefreshBackup,

        [switch]$DryRun
    )

    Assert-AllowedPath $LibraryRoot
    Assert-AllowedPath $BackupPath
    Assert-AllowedPath $QuarantineRoot

    if (-not (Test-Path -LiteralPath $LibraryRoot)) {
        throw "LibraryRoot tidak ditemukan: $LibraryRoot"
    }

    $makeBackup = (-not $DryRun) -and ($RefreshBackup -or -not (Test-Path -LiteralPath $BackupPath))

    # 1. Backup existing targets without following junctions.
    if ($makeBackup) { Backup-SkillTargets -Targets $Targets -BackupPath $BackupPath }

    # 2. Process skills
    $skillDirs = Get-ChildItem -LiteralPath $LibraryRoot -Directory -ErrorAction SilentlyContinue
    $results = @()

    foreach ($skillDir in $skillDirs) {
        $skillName = $skillDir.Name
        $sourcePath = $skillDir.FullName

        foreach ($tool in $Targets.Keys) {
            $targetParent = $Targets[$tool]
            $targetSkillPath = Join-Path $targetParent $skillName

            $action = 'none'
            $detail = ''

            if (-not (Test-Path -LiteralPath $targetSkillPath)) {
                $action = 'create-junction'
                if ($DryRun) {
                    Write-Host "[DRYRUN] Would create junction: $targetSkillPath -> $sourcePath"
                }
                else {
                    if (-not (Test-Path -LiteralPath $targetParent)) {
                        New-Item -ItemType Directory -Path $targetParent -Force | Out-Null
                    }
                    $cmd = "cmd /c mklink /J `"$targetSkillPath`" `"$sourcePath`""
                    Invoke-Expression $cmd | Out-Null
                }
            }
            else {
                $item = Get-Item -LiteralPath $targetSkillPath -Force
                $isJunction = [bool]($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)

                if ($isJunction) {
                    $action = 'skip-junction-exists'
                }
                else {
                    if ($item.PSIsContainer) {
                        try {
                            $sourceHash = Get-TreeHash $sourcePath
                            $targetHash = Get-TreeHash $targetSkillPath

                            if ($sourceHash -eq $targetHash) {
                                $action = 'replace-identical-dir-with-junction'
                                if ($DryRun) {
                                    Write-Host "[DRYRUN] Would replace identical directory with junction: $targetSkillPath"
                                }
                                else {
                                    Remove-Item -LiteralPath $targetSkillPath -Recurse -Force
                                    $cmd = "cmd /c mklink /J `"$targetSkillPath`" `"$sourcePath`""
                                    Invoke-Expression $cmd | Out-Null
                                }
                            }
                            else {
                                $action = 'quarantine-and-create-junction'
                                if ($DryRun) {
                                    Write-Host "[DRYRUN] Would quarantine different directory and create junction: $targetSkillPath -> $QuarantineRoot\$tool"
                                }
                                else {
                                    $qDir = Join-Path $QuarantineRoot $tool
                                    $qTarget = Join-Path $qDir ("$skillName-" + (Get-Date -Format 'yyyyMMdd-HHmmss'))
                                    New-Item -ItemType Directory -Path $qDir -Force | Out-Null
                                    Move-Item -LiteralPath $targetSkillPath -Destination $qTarget -Force
                                    $cmd = "cmd /c mklink /J `"$targetSkillPath`" `"$sourcePath`""
                                    Invoke-Expression $cmd | Out-Null
                                }
                            }
                        }
                        catch {
                            $action = 'error-comparing'
                            $detail = $_.Exception.Message
                        }
                    }
                    else {
                        $action = 'error-target-is-file'
                    }
                }
            }

            $results += [PSCustomObject]@{
                Tool       = $tool
                Skill      = $skillName
                Target     = $targetSkillPath
                Action     = $action
                Detail     = $detail
            }
        }
    }

    return $results
}

function Clear-AgentsSkills {
    # ~/.agents/skills hanya staging (tempat `orca skills install --agent universal`).
    # Codex dan OpenCode juga membacanya, jadi nama yang sudah ada di pustaka harus
    # dikosongkan agar tidak muncul ganda. Jalankan Update-OrcaSkills lebih dulu.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$AgentsRoot,

        [Parameter(Mandatory = $true)]
        [string]$LibraryRoot,

        [Parameter(Mandatory = $true)]
        [string]$QuarantineRoot,

        [switch]$DryRun
    )

    Assert-AllowedPath $AgentsRoot
    Assert-AllowedPath $LibraryRoot
    Assert-AllowedPath $QuarantineRoot

    $results = @()
    if (-not (Test-Path -LiteralPath $AgentsRoot)) { return $results }

    foreach ($item in @(Get-ChildItem -LiteralPath $AgentsRoot -Directory -Force)) {
        $libPath = Join-Path $LibraryRoot $item.Name
        if (Test-IsReparsePoint $item.FullName) {
            $action = 'remove-junction'
            if (-not $DryRun) { Remove-JunctionSafely $item.FullName }
        }
        elseif ((Test-Path -LiteralPath $libPath) -and ((Get-TreeHash $item.FullName) -eq (Get-TreeHash $libPath))) {
            $action = 'remove-identical-dir'
            if (-not $DryRun) { Remove-Item -LiteralPath $item.FullName -Recurse -Force }
        }
        else {
            $action = 'quarantine'
            if (-not $DryRun) {
                $qDir = Join-Path $QuarantineRoot 'agents'
                New-Item -ItemType Directory -Path $qDir -Force | Out-Null
                Move-Item -LiteralPath $item.FullName -Destination (Join-Path $qDir ($item.Name + '-' + (Get-Date -Format 'yyyyMMdd-HHmmss')))
            }
        }
        if ($DryRun) { Write-Host "[DRYRUN] $action $($item.FullName)" }
        $results += [PSCustomObject]@{ Tool = 'agents'; Skill = $item.Name; Target = $item.FullName; Action = $action }
    }
    return $results
}

if ($MyInvocation.InvocationName -ne '.' -and ($MyInvocation.Line -eq $null -or -not $MyInvocation.Line.TrimStart().StartsWith('.'))) {
    $targets = @{
        claude      = "$HOME\.claude\skills"
        codex       = "$HOME\.codex\skills"
        antigravity = "$HOME\.gemini\config\skills"
    }
    Install-SkillTargets -LibraryRoot $LibraryRoot -Targets $targets -BackupPath $BackupPath -QuarantineRoot $QuarantineRoot -DryRun:$DryRun
    Clear-AgentsSkills -AgentsRoot "$HOME\.agents\skills" -LibraryRoot $LibraryRoot -QuarantineRoot $QuarantineRoot -DryRun:$DryRun
}
