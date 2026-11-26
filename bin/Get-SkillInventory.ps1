[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [hashtable]$Sources = @{
        claude = (Join-Path $HOME '.claude\skills')
        codex  = (Join-Path $HOME '.codex\skills')
        agents = (Join-Path $HOME '.agents\skills')
    },

    [Parameter(Mandatory = $false)]
    [string]$OutputPath
)

$ErrorActionPreference = 'Stop'

. "$PSScriptRoot\lib\Common.ps1"

function Get-SkillInventory {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [hashtable]$Sources = @{
            claude = (Join-Path $HOME '.claude\skills')
            codex  = (Join-Path $HOME '.codex\skills')
            agents = (Join-Path $HOME '.agents\skills')
        },

        [Parameter(Mandatory = $false)]
        [string]$OutputPath
    )

    $excludeDirs = @('.system', 'builtin', '_variants', '_quarantine')
    $nameRegex = '^[a-z0-9]+(-[a-z0-9]+)*$'
    $inventory = @()

    foreach ($sourceKey in $Sources.Keys) {
        $sourcePath = $Sources[$sourceKey]
        if (-not $sourcePath -or -not (Test-Path -LiteralPath $sourcePath)) {
            continue
        }

        Assert-AllowedPath $sourcePath

        # Ambil semua folder langsung di bawah sumber
        $skillDirs = Get-ChildItem -LiteralPath $sourcePath -Directory -ErrorAction SilentlyContinue

        foreach ($dir in $skillDirs) {
            $dirName = $dir.Name

            # Lewati direktori terlarang dan yang dikecualikan
            if (Test-IsDeniedPath $dir.FullName) {
                continue
            }

            if ($excludeDirs -contains $dirName.ToLowerInvariant()) {
                continue
            }

            $skillPath = $dir.FullName
            Assert-AllowedPath $skillPath

            $isValid = $true
            $reason = ''
            $description = ''

            # Validasi nama folder dengan regex
            if ($dirName -notmatch $nameRegex) {
                $isValid = $false
                $reason = "Nama folder '$dirName' tidak memenuhi format valid ($nameRegex)"
            }

            # Cek SKILL.md
            $skillMdPath = Join-Path $skillPath 'SKILL.md'
            $treeHash = ''

            if (-not (Test-Path -LiteralPath $skillMdPath)) {
                $isValid = $false
                $reason = if ($reason) { "$reason; SKILL.md tidak ditemukan" } else { "SKILL.md tidak ditemukan" }
            }
            else {
                # Ekstrak frontmatter (name & description)
                try {
                    $lines = (Read-TextPreserveBom $skillMdPath) -split "\r?\n"
                    $inFrontmatter = $false
                    $fmName = ''
                    $fmDesc = ''

                    for ($i = 0; $i -lt $lines.Count; $i++) {
                        $line = $lines[$i].Trim()
                        if ($line -eq '---') {
                            if (-not $inFrontmatter -and $i -eq 0) {
                                $inFrontmatter = $true
                                continue
                            }
                            elseif ($inFrontmatter) {
                                break
                            }
                        }

                        if ($inFrontmatter) {
                            if ($line -match '^name\s*:\s*(.*)$') {
                                $fmName = $Matches[1].Trim().Trim("'`"")
                            }
                            elseif ($line -match '^description\s*:\s*(.*)$') {
                                $fmDesc = $Matches[1].Trim().Trim("'`"")
                            }
                        }
                    }

                    $description = $fmDesc

                    if ([string]::IsNullOrWhiteSpace($fmName) -and $isValid) {
                        # Name di frontmatter kosong
                        # Catatan: toleransi jika nama folder valid
                    }
                }
                catch {
                    $isValid = $false
                    $reason = if ($reason) { "$reason; Gagal membaca frontmatter: $($_.Exception.Message)" } else { "Gagal membaca frontmatter: $($_.Exception.Message)" }
                }

                # Hitung tree hash untuk seluruh isi skill folder
                try {
                    $treeHash = Get-TreeHash $skillPath
                }
                catch {
                    $treeHash = ''
                    $isValid = $false
                    $reason = if ($reason) { "$reason; Gagal menghitung hash: $($_.Exception.Message)" } else { "Gagal menghitung hash: $($_.Exception.Message)" }
                }
            }

            $entry = [ordered]@{
                name        = $dirName
                source      = [string]$sourceKey
                path        = $skillPath
                sha256      = $treeHash
                description = $description
                valid       = $isValid
                reason      = $reason
            }

            $inventory += [PSCustomObject]$entry
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($OutputPath)) {
        Assert-AllowedPath $OutputPath
        $json = $inventory | ConvertTo-Json -Depth 5
        Write-TextPreserveBom $OutputPath $json
        Write-Host ("Inventaris skill berhasil disimpan ke: {0}" -f $OutputPath)
    }

    return $inventory
}

if ($MyInvocation.InvocationName -ne '.' -and ($MyInvocation.Line -eq $null -or -not $MyInvocation.Line.TrimStart().StartsWith('.'))) {
    Get-SkillInventory -Sources $Sources -OutputPath $OutputPath
}
