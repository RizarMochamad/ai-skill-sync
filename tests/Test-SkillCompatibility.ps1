# Tests for bin\Test-SkillCompatibility.ps1
# Run via tests\Run-Tests.ps1

$ErrorActionPreference = 'Stop'

try {
    . "$PSScriptRoot\..\bin\lib\Common.ps1"
    $compatScript = "$PSScriptRoot\..\bin\Test-SkillCompatibility.ps1"
    Assert-True (Test-Path -LiteralPath $compatScript) 'Script bin\Test-SkillCompatibility.ps1 harus ada'
    . $compatScript

    $tmpBase = Join-Path $env:TEMP ('skillcompat-test-' + [guid]::NewGuid())
    $libRoot = Join-Path $tmpBase 'skills'
    $outJson = Join-Path $tmpBase 'compatibility.json'
    $outMd = Join-Path $tmpBase 'compatibility.md'

    # Buat fixture 4 skill
    # 1. valid-skill
    $s1 = Join-Path $libRoot 'valid-skill'
    New-Item -ItemType Directory -Path $s1 -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $s1 'SKILL.md') -Value @"
---
name: valid-skill
description: Skill yang valid tanpa referensi proprietary
---
# Panduan umum tanpa path khusus
"@ -NoNewline

    # 2. name-mismatch
    $s2 = Join-Path $libRoot 'name-mismatch'
    New-Item -ItemType Directory -Path $s2 -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $s2 'SKILL.md') -Value @"
---
name: different-name
description: Skill dengan nama tidak cocok
---
# Isi
"@ -NoNewline

    # 3. empty-desc
    $s3 = Join-Path $libRoot 'empty-desc'
    New-Item -ItemType Directory -Path $s3 -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $s3 'SKILL.md') -Value @"
---
name: empty-desc
description:
---
# Deskripsi kosong
"@ -NoNewline

    # 4. claude-ref
    $s4 = Join-Path $libRoot 'claude-ref'
    New-Item -ItemType Directory -Path $s4 -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $s4 'SKILL.md') -Value @"
---
name: claude-ref
description: Skill dengan referensi tool dan path khusus Claude
---
Lihat konfigurasi di ~/.claude/config lalu gunakan tool Bash dan Edit untuk perubahan.
"@ -NoNewline

    # Jalankan Test-SkillCompatibility
    $report = Test-SkillCompatibility -LibraryRoot $libRoot -JsonPath $outJson -MarkdownPath $outMd

    Assert-True (Test-Path -LiteralPath $outJson) 'File compatibility.json harus dibuat'
    Assert-True (Test-Path -LiteralPath $outMd) 'File compatibility.md harus dibuat'

    Assert-True ($report.Count -eq 4) 'Laporan audit harus memuat 4 skill'

    # 1. valid-skill
    $r1 = $report | Where-Object { $_.name -eq 'valid-skill' }
    Assert-True ($r1.issues.Count -eq 0) 'valid-skill tidak boleh memiliki issue'
    Assert-True ($r1.compatible -eq $true) 'valid-skill harus compatible=true'

    # 2. name-mismatch
    $r2 = $report | Where-Object { $_.name -eq 'name-mismatch' }
    Assert-True ([bool]($r2.issues -match 'Nama di frontmatter.*tidak cocok')) 'name-mismatch harus dideteksi'

    # 3. empty-desc
    $r3 = $report | Where-Object { $_.name -eq 'empty-desc' }
    Assert-True ([bool]($r3.issues -match 'Deskripsi kosong')) 'empty-desc harus dideteksi'

    # 4. claude-ref
    $r4 = $report | Where-Object { $_.name -eq 'claude-ref' }
    Assert-True ($r4.toolReferences -contains 'Bash') 'Tool reference Bash harus terdeteksi'
    Assert-True ($r4.toolReferences -contains 'Edit') 'Tool reference Edit harus terdeteksi'
    Assert-True ($r4.pathReferences -contains '~/.claude') 'Path reference ~/.claude harus terdeteksi'

    # Cleanup
    Remove-Item -LiteralPath $tmpBase -Recurse -Force
}
catch {
    Write-Host ('FAIL: {0}' -f $_.Exception.Message)
    exit 1
}

Write-Host 'Semua assertion Test-SkillCompatibility lulus'
exit 0
