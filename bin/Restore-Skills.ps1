[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$BackupPath = "$PSScriptRoot\..\backups\skills-backup.zip",

    [Parameter(Mandatory = $false)]
    [hashtable]$Targets = @{
        claude      = "$HOME\.claude\skills"
        codex       = "$HOME\.codex\skills"
        antigravity = "$HOME\.gemini\config\skills"
        agents      = "$HOME\.agents\skills"
    },

    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\lib\Common.ps1"
$BackupPath = Resolve-WorkspacePath $BackupPath

function Restore-Skills {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$BackupPath,

        [Parameter(Mandatory = $true)]
        [hashtable]$Targets,

        [switch]$DryRun
    )

    Assert-AllowedPath $BackupPath

    if (-not (Test-Path -LiteralPath $BackupPath)) {
        throw "Backup file tidak ditemukan: $BackupPath"
    }

    foreach ($path in $Targets.Values) { Assert-AllowedPath $path }
    if ($DryRun) {
        foreach ($path in $Targets.Values) { Write-Host "[DRYRUN] Would clean up target: $path" }
        Write-Host "[DRYRUN] Would extract backup and restore junction manifest (if present) from $BackupPath"
        return
    }

    # Read and validate the backup before removing any current target.
    $tempExtractDir = Join-Path $env:TEMP ('skillextract-' + [guid]::NewGuid())
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    try {
        [System.IO.Compression.ZipFile]::ExtractToDirectory($BackupPath, $tempExtractDir)
        $manifestPath = Join-Path $tempExtractDir 'junctions.json'
        $manifest = $null
        if (Test-Path -LiteralPath $manifestPath) {
            $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
        }
        foreach ($tool in $Targets.Keys) {
            if ($tool -notmatch '^[a-zA-Z0-9_-]+$') { throw "Nama tool tidak valid: $tool" }
            if ($manifest -and $manifest.PSObject.Properties[$tool]) {
                foreach ($link in @($manifest.$tool)) {
                    if (-not $link.name -or [IO.Path]::IsPathRooted($link.name) -or
                        $link.name -match '(^|[\\/])\.\.([\\/]|$)' -or $link.name.Contains(':')) {
                        throw "Nama junction tidak valid: $($link.name)"
                    }
                    Assert-AllowedPath (Join-Path $Targets[$tool] $link.name)
                    Assert-AllowedPath $link.target
                }
            }
        }

        foreach ($tool in $Targets.Keys) {
            $tPath = $Targets[$tool]
            if (Test-IsReparsePoint $tPath) { Remove-JunctionSafely $tPath }
            elseif (Test-Path -LiteralPath $tPath) {
                # Walk real directories only; detach nested links before recursive removal.
                $stack = New-Object 'System.Collections.Generic.Stack[string]'
                $stack.Push($tPath)
                while ($stack.Count -gt 0) {
                    foreach ($child in @(Get-ChildItem -LiteralPath $stack.Pop() -Force)) {
                        Assert-AllowedPath $child.FullName
                        if (Test-IsReparsePoint $child.FullName) { Remove-JunctionSafely $child.FullName }
                        elseif ($child.PSIsContainer) { $stack.Push($child.FullName) }
                    }
                }
                Remove-Item -LiteralPath $tPath -Recurse -Force
            }

            $extractedToolDir = Join-Path $tempExtractDir $tool
            if (Test-Path -LiteralPath $extractedToolDir) {
                $parent = Split-Path -Parent $tPath
                if (-not (Test-Path -LiteralPath $parent)) {
                    New-Item -ItemType Directory -Path $parent -Force | Out-Null
                }
                Move-Item -LiteralPath $extractedToolDir -Destination $tPath -Force
            }
            if ($manifest -and $manifest.PSObject.Properties[$tool]) {
                foreach ($link in @($manifest.$tool)) {
                    $linkPath = $tPath
                    if ($link.name -ne '.') { $linkPath = Join-Path $tPath $link.name }
                    New-JunctionSafely -Path $linkPath -Target $link.target
                }
            }
        }
    }
    finally {
        if (Test-Path -LiteralPath $tempExtractDir) {
            Remove-Item -LiteralPath $tempExtractDir -Recurse -Force
        }
    }
}

if ($MyInvocation.InvocationName -ne '.' -and ($MyInvocation.Line -eq $null -or -not $MyInvocation.Line.TrimStart().StartsWith('.'))) {
    Restore-Skills -BackupPath $BackupPath -Targets $Targets -DryRun:$DryRun
}
