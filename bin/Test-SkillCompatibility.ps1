[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$LibraryRoot = "$PSScriptRoot\..\skills",

    [Parameter(Mandatory = $false)]
    [string]$JsonPath = "$PSScriptRoot\..\manifests\skills-compatibility.json",

    [Parameter(Mandatory = $false)]
    [string]$MarkdownPath = "$PSScriptRoot\..\docs\SKILL-COMPATIBILITY.md"
)

$ErrorActionPreference = 'Stop'

. "$PSScriptRoot\lib\Common.ps1"
$LibraryRoot = Resolve-WorkspacePath $LibraryRoot
$JsonPath = Resolve-WorkspacePath $JsonPath
$MarkdownPath = Resolve-WorkspacePath $MarkdownPath

function Test-SkillCompatibility {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$LibraryRoot,

        [Parameter(Mandatory = $false)]
        [string]$JsonPath,

        [Parameter(Mandatory = $false)]
        [string]$MarkdownPath
    )

    Assert-AllowedPath $LibraryRoot
    if ($JsonPath) { Assert-AllowedPath $JsonPath }
    if ($MarkdownPath) { Assert-AllowedPath $MarkdownPath }

    if (-not (Test-Path -LiteralPath $LibraryRoot)) {
        throw "LibraryRoot tidak ditemukan: $LibraryRoot"
    }

    $nameRegex = '^[a-z0-9]+(-[a-z0-9]+)*$'
    $pathKeywords = @('~/.claude', '~/.codex', '~/.gemini', '~/.agents')
    $toolKeywords = @('Read', 'Write', 'Edit', 'Bash', 'Task', 'Glob', 'Grep')

    $skillDirs = Get-ChildItem -LiteralPath $LibraryRoot -Directory -ErrorAction SilentlyContinue
    $results = @()

    foreach ($dir in $skillDirs) {
        $folderName = $dir.Name
        $skillPath = $dir.FullName
        Assert-AllowedPath $skillPath

        $issues = @()
        $pathRefs = @()
        $toolRefs = @()
        $isCompatible = $true

        # 1. Validasi format nama folder
        if ($folderName -notmatch $nameRegex) {
            $isCompatible = $false
            $issues += "Nama folder '$folderName' tidak memenuhi format kebab-case ($nameRegex)"
        }

        $skillMd = Join-Path $skillPath 'SKILL.md'
        if (-not (Test-Path -LiteralPath $skillMd)) {
            $isCompatible = $false
            $issues += "SKILL.md tidak ditemukan di direktori"
        }
        else {
            $content = Read-TextPreserveBom $skillMd
            $lines = $content -split "\r?\n"

            # 2. Parse frontmatter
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

            # 3. Validasi kesesuaian nama
            if ([string]::IsNullOrWhiteSpace($fmName)) {
                $isCompatible = $false
                $issues += "Property 'name' di frontmatter kosong atau tidak ada"
            }
            elseif ($fmName -ne $folderName) {
                $isCompatible = $false
                $issues += "Nama di frontmatter ('$fmName') tidak cocok dengan nama folder ('$folderName')"
            }

            # 4. Validasi deskripsi
            if ([string]::IsNullOrWhiteSpace($fmDesc)) {
                $isCompatible = $false
                $issues += "Deskripsi kosong di frontmatter"
            }
            elseif ($fmDesc.Length -gt 1024) {
                $issues += "Deskripsi terlalu panjang ($($fmDesc.Length) karakter > 1024)"
            }

            # 5. Pindai referensi path khusus
            foreach ($pk in $pathKeywords) {
                if ($content -match [regex]::Escape($pk)) {
                    $pathRefs += $pk
                }
            }

            # 6. Pindai referensi tool khusus
            foreach ($tk in $toolKeywords) {
                if ($content -match "\b$tk\b") {
                    $toolRefs += $tk
                }
            }
        }

        $entry = [ordered]@{
            name           = $folderName
            compatible     = $isCompatible
            issues         = $issues
            pathReferences = @($pathRefs | Select-Object -Unique)
            toolReferences = @($toolRefs | Select-Object -Unique)
        }

        $results += [PSCustomObject]$entry
    }

    # Simpan JSON bila diminta
    if ($JsonPath) {
        $json = $results | ConvertTo-Json -Depth 5
        Write-TextPreserveBom $JsonPath $json
        Write-Host ("Laporan JSON kompatibilitas disimpan ke: {0}" -f $JsonPath)
    }

    # Simpan Markdown bila diminta
    if ($MarkdownPath) {
        $sb = [System.Text.StringBuilder]::new()
        [void]$sb.AppendLine('# Audit Kompatibilitas Skill AI')
        [void]$sb.AppendLine()
        [void]$sb.AppendLine('> Laporan hasil audit struktur, konvensi nama, dan dependensi tool khusus antar-AI.')
        [void]$sb.AppendLine()

        $total = $results.Count
        $compatCount = ($results | Where-Object { $_.compatible -eq $true }).Count
        $withIssues = ($results | Where-Object { $_.issues.Count -gt 0 }).Count
        $withPaths = @($results | Where-Object { $_.pathReferences.Count -gt 0 }).Count
        $withTools = @($results | Where-Object { $_.toolReferences.Count -gt 0 }).Count

        [void]$sb.AppendLine('## Ringkasan Eksekutif')
        [void]$sb.AppendLine()
        [void]$sb.AppendLine(("- Total Skill Kanonik: **{0}**" -f $total))
        [void]$sb.AppendLine(("- Sepenuhnya Kompatibel: **{0}**" -f $compatCount))
        [void]$sb.AppendLine(("- Memiliki Catatan / Issue Struktur: **{0}**" -f $withIssues))
        [void]$sb.AppendLine(("- Menyebut Path Khusus (~/.claude dll): **{0}**" -f $withPaths))
        [void]$sb.AppendLine(("- Menyebut Tool Khusus (Bash/Edit dll): **{0}**" -f $withTools))
        [void]$sb.AppendLine()
        [void]$sb.AppendLine('## Tabel Rincian Skill')
        [void]$sb.AppendLine()
        [void]$sb.AppendLine('| Skill | Kompatibel | Path Khusus | Tool Khusus | Catatan / Issue |')
        [void]$sb.AppendLine('|---|---|---|---|---|')

        foreach ($r in $results) {
            $compStr = if ($r.compatible) { 'Ya' } else { 'Perlu Perhatian' }
            $pathsStr = if ($r.pathReferences.Count -gt 0) { $r.pathReferences -join ', ' } else { '-' }
            $toolsStr = if ($r.toolReferences.Count -gt 0) { $r.toolReferences -join ', ' } else { '-' }
            $issuesStr = if ($r.issues.Count -gt 0) { $r.issues -join '; ' } else { 'Format valid' }

            [void]$sb.AppendLine(("| **{0}** | {1} | {2} | {3} | {4} |" -f $r.name, $compStr, $pathsStr, $toolsStr, $issuesStr))
        }

        Write-TextPreserveBom $MarkdownPath $sb.ToString()
        Write-Host ("Laporan Markdown kompatibilitas disimpan ke: {0}" -f $MarkdownPath)
    }

    return $results
}

# Eksekusi bila dipanggil langsung via CLI
if ($MyInvocation.InvocationName -ne '.' -and ($MyInvocation.Line -eq $null -or -not $MyInvocation.Line.TrimStart().StartsWith('.'))) {
    $callParams = @{
        LibraryRoot  = $LibraryRoot
        JsonPath     = $JsonPath
        MarkdownPath = $MarkdownPath
    }
    Test-SkillCompatibility @callParams
}
