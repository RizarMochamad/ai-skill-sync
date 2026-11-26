# Tests for bin\New-SkillLibrary.ps1
# Run via tests\Run-Tests.ps1

$ErrorActionPreference = 'Stop'

try {
    . "$PSScriptRoot\..\bin\lib\Common.ps1"
    $builderScript = "$PSScriptRoot\..\bin\New-SkillLibrary.ps1"
    Assert-True (Test-Path -LiteralPath $builderScript) 'Script bin\New-SkillLibrary.ps1 harus ada'
    . $builderScript

    $tmpBase = Join-Path $env:TEMP ('skilllib-test-' + [guid]::NewGuid())
    $sourcesRoot = Join-Path $tmpBase 'sources'
    $libRoot = Join-Path $tmpBase 'skills'
    $varRoot = Join-Path $tmpBase '_variants'
    $invPath = Join-Path $tmpBase 'inventory.json'
    $provPath = Join-Path $tmpBase 'skills-provenance.json'

    # Buat fixture skill
    $cAlphaDir = Join-Path $sourcesRoot 'claude\alpha'
    $xAlphaDir = Join-Path $sourcesRoot 'codex\alpha'
    $cBetaDir = Join-Path $sourcesRoot 'claude\beta'
    $aBetaDir = Join-Path $sourcesRoot 'agents\beta'

    New-Item -ItemType Directory -Path $cAlphaDir -Force | Out-Null
    New-Item -ItemType Directory -Path $xAlphaDir -Force | Out-Null
    New-Item -ItemType Directory -Path $cBetaDir -Force | Out-Null
    New-Item -ItemType Directory -Path $aBetaDir -Force | Out-Null

    Set-Content -LiteralPath (Join-Path $cAlphaDir 'SKILL.md') -Value "content-alpha" -NoNewline
    Set-Content -LiteralPath (Join-Path $xAlphaDir 'SKILL.md') -Value "content-alpha" -NoNewline
    Set-Content -LiteralPath (Join-Path $cBetaDir 'SKILL.md') -Value "content-beta-claude" -NoNewline
    Set-Content -LiteralPath (Join-Path $aBetaDir 'SKILL.md') -Value "content-beta-agents" -NoNewline

    $hAlpha = Get-TreeHash $cAlphaDir
    $hBetaClaude = Get-TreeHash $cBetaDir
    $hBetaAgents = Get-TreeHash $aBetaDir

    $invObj = @(
        @{ name = 'alpha'; source = 'claude'; path = $cAlphaDir; sha256 = $hAlpha; description = 'alpha desc'; valid = $true },
        @{ name = 'alpha'; source = 'codex';  path = $xAlphaDir; sha256 = $hAlpha; description = 'alpha desc'; valid = $true },
        @{ name = 'beta';  source = 'claude'; path = $cBetaDir;  sha256 = $hBetaClaude; description = 'beta claude'; valid = $true },
        @{ name = 'beta';  source = 'agents'; path = $aBetaDir;  sha256 = $hBetaAgents; description = 'beta agents'; valid = $true }
    )
    $invObj | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $invPath -Encoding UTF8

    # 1. Test DryRun
    New-SkillLibrary -InventoryPath $invPath -LibraryRoot $libRoot -VariantsRoot $varRoot -ProvenancePath $provPath -DryRun
    Assert-True (-not (Test-Path -LiteralPath $libRoot)) 'DryRun tidak boleh membuat LibraryRoot'
    Assert-True (-not (Test-Path -LiteralPath $provPath)) 'DryRun tidak boleh membuat provenance'

    # 2. Test Real Run
    New-SkillLibrary -InventoryPath $invPath -LibraryRoot $libRoot -VariantsRoot $varRoot -ProvenancePath $provPath
    Assert-True (Test-Path -LiteralPath (Join-Path $libRoot 'alpha\SKILL.md')) 'skills\alpha\SKILL.md harus ada'
    Assert-True (Test-Path -LiteralPath (Join-Path $libRoot 'beta\SKILL.md')) 'skills\beta\SKILL.md harus ada'

    # Verifikasi beta menang claude
    $betaText = Get-Content -Raw -LiteralPath (Join-Path $libRoot 'beta\SKILL.md')
    Assert-True ($betaText -eq 'content-beta-claude') 'skills\beta harus merupakan versi claude (presedensi)'

    # Verifikasi variant disimpan di _variants
    $aBetaVar = Join-Path $varRoot 'agents\beta\SKILL.md'
    Assert-True (Test-Path -LiteralPath $aBetaVar) '_variants\agents\beta\SKILL.md harus ada'
    $varText = Get-Content -Raw -LiteralPath $aBetaVar
    Assert-True ($varText -eq 'content-beta-agents') '_variants harus menyimpan versi agents yang berbeda'

    # Verifikasi provenance
    Assert-True (Test-Path -LiteralPath $provPath) 'skills-provenance.json harus ada'
    $prov = Get-Content -Raw -LiteralPath $provPath | ConvertFrom-Json
    $pAlpha = $prov | Where-Object { $_.name -eq 'alpha' }
    Assert-True ($pAlpha.sources.Count -eq 2) 'alpha harus memiliki 2 sumber tercatat'
    Assert-True ($pAlpha.variants.Count -eq 0) 'alpha tidak boleh memiliki variant karena hash identik'

    $pBeta = $prov | Where-Object { $_.name -eq 'beta' }
    Assert-True ($pBeta.winningSource -eq 'claude') 'beta winningSource harus claude'
    Assert-True ($pBeta.variants.Count -eq 1) 'beta harus memiliki 1 variant tercatat'
    Assert-True ($pBeta.variants[0].source -eq 'agents') 'variant beta berasal dari agents'

    # 3. Regresi: sumber berupa junction ke pustaka (kondisi setelah Install-SkillTargets)
    #    tidak boleh mengosongkan pustaka saat builder dijalankan ulang.
    $jParent = Join-Path $sourcesRoot 'junctions'
    New-Item -ItemType Directory -Path $jParent -Force | Out-Null
    $jAlpha = Join-Path $jParent 'alpha'
    $null = & cmd.exe /c mklink /J "$jAlpha" "$(Join-Path $libRoot 'alpha')"
    $invJ = Join-Path $tmpBase 'inventory-junction.json'
    @(@{ name = 'alpha'; source = 'claude'; path = $jAlpha; sha256 = $hAlpha; description = 'alpha desc'; valid = $true }) |
        ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $invJ -Encoding UTF8
    New-SkillLibrary -InventoryPath $invJ -LibraryRoot $libRoot -VariantsRoot $varRoot | Out-Null
    Assert-True (Test-Path -LiteralPath (Join-Path $libRoot 'alpha\SKILL.md')) 'rerun dengan sumber junction tidak boleh menghapus skills\alpha'
    Assert-True ((Get-TreeHash (Join-Path $libRoot 'alpha')) -eq $hAlpha) 'isi skills\alpha harus utuh setelah rerun'

    # Cleanup (junction dilepas dulu agar Remove-Item tidak menelusuri ke target)
    Remove-JunctionSafely $jAlpha
    Remove-Item -LiteralPath $tmpBase -Recurse -Force
}
catch {
    Write-Host ('FAIL: {0}' -f $_.Exception.Message)
    exit 1
}

Write-Host 'Semua assertion New-SkillLibrary lulus'
exit 0
