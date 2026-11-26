# Tests for bin\Get-SkillInventory.ps1
# Run via tests\Run-Tests.ps1

$ErrorActionPreference = 'Stop'

try {
    . "$PSScriptRoot\..\bin\lib\Common.ps1"
    $scannerScript = "$PSScriptRoot\..\bin\Get-SkillInventory.ps1"
    Assert-True (Test-Path -LiteralPath $scannerScript) 'Script bin\Get-SkillInventory.ps1 harus ada'
    . $scannerScript

    $tmpBase = Join-Path $env:TEMP ('skillinv-test-' + [guid]::NewGuid())
    $claudeDir = Join-Path $tmpBase 'claude'
    $codexDir = Join-Path $tmpBase 'codex'
    $agentsDir = Join-Path $tmpBase 'agents'
    $outJson = Join-Path $tmpBase 'inventory.json'

    # Buat fixture
    # 1. claude/alpha/SKILL.md
    $cAlpha = Join-Path $claudeDir 'alpha'
    New-Item -ItemType Directory -Path $cAlpha -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $cAlpha 'SKILL.md') -Value @"
---
name: alpha
description: Deskripsi skill alpha
---
# Alpha Skill Content
"@ -NoNewline

    # 2. claude/beta/SKILL.md
    $cBeta = Join-Path $claudeDir 'beta'
    New-Item -ItemType Directory -Path $cBeta -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $cBeta 'SKILL.md') -Value @"
---
name: beta
description: Deskripsi skill beta claude
---
# Beta Claude Content
"@ -NoNewline

    # 3. codex/alpha/SKILL.md (identik dengan claude/alpha)
    $xAlpha = Join-Path $codexDir 'alpha'
    New-Item -ItemType Directory -Path $xAlpha -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $xAlpha 'SKILL.md') -Value (Get-Content -Raw -LiteralPath (Join-Path $cAlpha 'SKILL.md')) -NoNewline

    # 4. codex/.system/gamma/SKILL.md (harus diabaikan)
    $sysGamma = Join-Path $codexDir '.system\gamma'
    New-Item -ItemType Directory -Path $sysGamma -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $sysGamma 'SKILL.md') -Value @"
---
name: gamma
description: Deskripsi gamma system
---
# Gamma
"@ -NoNewline

    # 5. agents/beta/SKILL.md (beda isi dari claude/beta)
    $aBeta = Join-Path $agentsDir 'beta'
    New-Item -ItemType Directory -Path $aBeta -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $aBeta 'SKILL.md') -Value @"
---
name: beta
description: Deskripsi skill beta agents yang berbeda
---
# Beta Agents Different Content
"@ -NoNewline

    # 6. agents/Bad_Name/SKILL.md (nama invalid)
    $aBad = Join-Path $agentsDir 'Bad_Name'
    New-Item -ItemType Directory -Path $aBad -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $aBad 'SKILL.md') -Value @"
---
name: Bad_Name
description: Deskripsi invalid name
---
# Bad Name
"@ -NoNewline

    # Jalankan Get-SkillInventory
    $sources = @{
        claude = $claudeDir
        codex = $codexDir
        agents = $agentsDir
    }

    $results = Get-SkillInventory -Sources $sources -OutputPath $outJson
    Assert-True (Test-Path -LiteralPath $outJson) 'File inventory.json harus dibuat'

    # Assertions
    # .system tidak boleh ada
    $gammaEntry = $results | Where-Object { $_.name -eq 'gamma' }
    Assert-True ($gammaEntry -eq $null) '.system tidak boleh terindeks'

    # alpha ada di 2 sumber dengan hash sama
    $alphas = @($results | Where-Object { $_.name -eq 'alpha' })
    Assert-True ($alphas.Count -eq 2) 'Alpha harus ditemukan di 2 sumber'
    Assert-True ($alphas[0].sha256 -eq $alphas[1].sha256) 'Hash alpha harus identik di kedua sumber'
    Assert-True ($alphas[0].valid -eq $true -and $alphas[1].valid -eq $true) 'Alpha harus valid'

    # beta ada di 2 sumber dengan hash berbeda
    $betas = @($results | Where-Object { $_.name -eq 'beta' })
    Assert-True ($betas.Count -eq 2) 'Beta harus ditemukan di 2 sumber'
    Assert-True ($betas[0].sha256 -ne $betas[1].sha256) 'Hash beta harus berbeda'

    # Bad_Name ditandai valid=false
    $bad = $results | Where-Object { $_.name -eq 'Bad_Name' }
    Assert-True ($bad -ne $null) 'Bad_Name harus tercatat di inventory'
    Assert-True ($bad.valid -eq $false) 'Bad_Name harus ditandai valid=false'
    Assert-True (-not [string]::IsNullOrWhiteSpace($bad.reason)) 'Bad_Name harus memiliki reason penjelasan'

    # Total valid entri = 4 (alpha claude, alpha codex, beta claude, beta agents)
    $validCount = ($results | Where-Object { $_.valid -eq $true }).Count
    Assert-True ($validCount -eq 4) ('Jumlah entri valid harus 4, aktual: ' + $validCount)

    # Cleanup
    Remove-Item -LiteralPath $tmpBase -Recurse -Force
}
catch {
    Write-Host ('FAIL: {0}' -f $_.Exception.Message)
    exit 1
}

Write-Host 'Semua assertion Get-SkillInventory lulus'
exit 0
