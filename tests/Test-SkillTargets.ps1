# Tests for bin\Install-SkillTargets.ps1 and Restore-Skills.ps1
# Run via tests\Run-Tests.ps1

$ErrorActionPreference = 'Stop'

try {
    . "$PSScriptRoot\..\bin\lib\Common.ps1"
    $installScript = "$PSScriptRoot\..\bin\Install-SkillTargets.ps1"
    $restoreScript = "$PSScriptRoot\..\bin\Restore-Skills.ps1"
    Assert-True (Test-Path -LiteralPath $installScript) 'Script bin\Install-SkillTargets.ps1 harus ada'
    Assert-True (Test-Path -LiteralPath $restoreScript) 'Script bin\Restore-Skills.ps1 harus ada'
    . $installScript
    . $restoreScript

    $tmpBase = Join-Path $env:TEMP ('skilltargets-test-' + [guid]::NewGuid())
    $libRoot = Join-Path $tmpBase 'lib-skills'
    $fakeHome = Join-Path $tmpBase 'home'
    $backupPath = Join-Path $tmpBase 'backups\backup.zip'
    $quarantineRoot = Join-Path $tmpBase 'quarantine'

    # Buat skill kanonik di LibraryRoot
    $alphaLib = Join-Path $libRoot 'alpha'
    $betaLib = Join-Path $libRoot 'beta'
    New-Item -ItemType Directory -Path $alphaLib -Force | Out-Null
    New-Item -ItemType Directory -Path $betaLib -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $alphaLib 'SKILL.md') -Value 'Alpha Kanonik' -NoNewline
    Set-Content -LiteralPath (Join-Path $betaLib 'SKILL.md') -Value 'Beta Kanonik' -NoNewline

    # Buat struktur fake home
    $claudeSkills = Join-Path $fakeHome '.claude\skills'
    $codexSkills = Join-Path $fakeHome '.codex\skills'
    $agentsSkills = Join-Path $fakeHome '.agents\skills'

    New-Item -ItemType Directory -Path $claudeSkills -Force | Out-Null
    New-Item -ItemType Directory -Path $codexSkills -Force | Out-Null
    New-Item -ItemType Directory -Path $agentsSkills -Force | Out-Null

    # 1. home/.claude/skills/alpha (isi beda dari kanonik)
    $claudeAlpha = Join-Path $claudeSkills 'alpha'
    New-Item -ItemType Directory -Path $claudeAlpha -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $claudeAlpha 'SKILL.md') -Value 'Alpha Lama Berbeda' -NoNewline

    # 2. home/.codex/skills/alpha (junction benar menunjuk ke alphaLib)
    $codexAlpha = Join-Path $codexSkills 'alpha'
    $cmd = "cmd /c mklink /J `"$codexAlpha`" `"$alphaLib`""
    Invoke-Expression $cmd | Out-Null

    # 3. home/.agents/skills/beta (direktori biasa)
    $agentsBeta = Join-Path $agentsSkills 'beta'
    New-Item -ItemType Directory -Path $agentsBeta -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $agentsBeta 'SKILL.md') -Value 'Beta Lama' -NoNewline

    $targets = @{
        claude  = $claudeSkills
        codex   = $codexSkills
        agents  = $agentsSkills
    }

    # Hash awal untuk rollback drill (junction tidak ikut di-hash; codex hanya junction)
    $hClaudeBefore = Get-TreeHash $claudeSkills
    $hAgentsBefore = Get-TreeHash $agentsSkills

    # Jalankan Install-SkillTargets
    $results = Install-SkillTargets -LibraryRoot $libRoot -Targets $targets -BackupPath $backupPath -QuarantineRoot $quarantineRoot

    # Backup mixed real data + junctions must never contain linked library content.
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [System.IO.Compression.ZipFile]::OpenRead($backupPath)
    try {
        $zipNames = @($zip.Entries | ForEach-Object { $_.FullName.Replace('\', '/') })
        Assert-True ($zipNames -contains 'junctions.json') 'backup harus mempunyai junctions.json'
        Assert-True (-not ($zipNames -contains 'codex/alpha/SKILL.md')) 'backup tidak boleh menyalin isi junction'
        $reader = New-Object System.IO.StreamReader($zip.GetEntry('junctions.json').Open())
        try { $manifest = $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
        Assert-True ($manifest.codex[0].name -eq 'alpha') 'manifest mencatat nama junction'
        Assert-True ($manifest.codex[0].target -eq $alphaLib) 'manifest mencatat target junction'
        Assert-True ($zipNames -contains 'claude/alpha/SKILL.md') 'folder nyata harus disalin'
    }
    finally { $zip.Dispose() }

    # Assertions
    # alpha di claude harus dikarantina lalu jadi junction
    $resClaudeAlpha = $results | Where-Object { $_.Tool -eq 'claude' -and $_.Skill -eq 'alpha' }
    Assert-True ($resClaudeAlpha.Action -eq 'quarantine-and-create-junction') 'alpha di claude harus dikarantina'
    $itemClaudeAlpha = Get-Item -LiteralPath (Join-Path $claudeSkills 'alpha') -Force
    Assert-True ([bool]($itemClaudeAlpha.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) 'alpha di claude harus jadi junction'

    # alpha di codex sudah junction benar -> skip
    $resCodexAlpha = $results | Where-Object { $_.Tool -eq 'codex' -and $_.Skill -eq 'alpha' }
    Assert-True ($resCodexAlpha.Action -eq 'skip-junction-exists') 'alpha di codex harus skip'

    # Jalankan dua kali -> idempoten
    $results2 = Install-SkillTargets -LibraryRoot $libRoot -Targets $targets -BackupPath $backupPath -QuarantineRoot $quarantineRoot
    $resCodexAlpha2 = $results2 | Where-Object { $_.Tool -eq 'codex' -and $_.Skill -eq 'alpha' }
    Assert-True ($resCodexAlpha2.Action -eq 'skip-junction-exists') 'eksekusi kedua harus idempoten'

    # Test Restore-Skills
    Restore-Skills -BackupPath $backupPath -Targets $targets

    # Setelah restore, alpha di claude harus kembali jadi direktori (dari backup) atau tidak lagi junction
    $itemRestored = Get-Item -LiteralPath (Join-Path $claudeSkills 'alpha') -Force
    Assert-True (-not [bool]($itemRestored.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) 'setelah restore, alpha di claude bukan lagi junction'
    Assert-True ((Get-Content -Raw -LiteralPath (Join-Path $alphaLib 'SKILL.md')) -eq 'Alpha Kanonik') 'restore tidak boleh menghapus isi pustaka'
    Assert-True ((Get-TreeHash $claudeSkills) -eq $hClaudeBefore) 'rollback drill: ~/.claude/skills harus identik dengan kondisi awal'
    Assert-True ((Get-TreeHash $agentsSkills) -eq $hAgentsBefore) 'rollback drill: ~/.agents/skills harus identik dengan kondisi awal'

    Assert-True (Test-IsReparsePoint $codexAlpha) 'restore harus membuat ulang junction codex'
    # $env:TEMP may be an 8.3 short path (e.g. C:\Users\RUNNER~1 on CI) while the junction target
    # is stored as the long path, so compare both as long paths.
    if (-not ('Win32LongPath' -as [type])) {
        Add-Type -Namespace '' -Name Win32LongPath -MemberDefinition '[DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern uint GetLongPathName(string s, System.Text.StringBuilder b, uint n);'
    }
    $toLong = {
        param([string]$p)
        $sb = New-Object System.Text.StringBuilder 1024
        if ([Win32LongPath]::GetLongPathName($p, $sb, 1024) -gt 0) { $sb.ToString() } else { $p }
    }
    $restoredTarget = (Get-Item -LiteralPath $codexAlpha -Force).Target[0]
    Assert-True ((& $toLong $restoredTarget) -eq (& $toLong $alphaLib)) ("target junction setelah restore harus sama (got '{0}', want '{1}')" -f $restoredTarget, $alphaLib)

    # Root junction, nested junction, hidden file, empty directory, absent target.
    $rootLink = Join-Path $tmpBase 'root-link'
    New-Item -ItemType Junction -Path $rootLink -Target $alphaLib | Out-Null
    $mixed = Join-Path $tmpBase 'mixed'
    New-Item -ItemType Directory -Path (Join-Path $mixed 'nested'), (Join-Path $mixed 'empty') -Force | Out-Null
    New-Item -ItemType Junction -Path (Join-Path $mixed 'nested/link') -Target $betaLib | Out-Null
    Set-Content -LiteralPath (Join-Path $mixed '.hidden') -Value 'real data' -NoNewline
    (Get-Item -LiteralPath (Join-Path $mixed '.hidden') -Force).Attributes = 'Hidden'
    $specialTargets = @{ root = $rootLink; mixed = $mixed; absent = (Join-Path $tmpBase 'absent') }
    $specialZip = Join-Path $tmpBase 'special.zip'
    $dryZip = Join-Path $tmpBase 'dry/never.zip'
    Backup-SkillTargets -Targets $specialTargets -BackupPath $dryZip -DryRun
    Assert-True (-not (Test-Path -LiteralPath (Split-Path -Parent $dryZip))) 'backup DryRun tidak menulis'
    Backup-SkillTargets -Targets $specialTargets -BackupPath $specialZip
    $zip = [System.IO.Compression.ZipFile]::OpenRead($specialZip)
    try {
        Assert-True ($null -eq $zip.GetEntry('root/SKILL.md')) 'root junction tidak disalin'
        Assert-True ($null -eq $zip.GetEntry('mixed/nested/link/SKILL.md')) 'nested junction tidak disalin'
    } finally { $zip.Dispose() }
    Restore-Skills -BackupPath $specialZip -Targets $specialTargets -DryRun
    Assert-True (Test-IsReparsePoint $rootLink) 'restore DryRun tidak mengubah junction'
    Restore-Skills -BackupPath $specialZip -Targets $specialTargets
    Assert-True (Test-IsReparsePoint $rootLink) 'root junction harus dipulihkan'
    Assert-True ((Get-Item -LiteralPath $rootLink -Force).Target[0] -eq $alphaLib) 'root junction mempertahankan target'
    Assert-True (Test-IsReparsePoint (Join-Path $mixed 'nested/link')) 'nested junction harus dipulihkan'
    Assert-True ((Get-Content -Raw -LiteralPath (Join-Path $mixed '.hidden') -Force) -eq 'real data') 'file tersembunyi harus utuh'
    Assert-True (Test-Path -LiteralPath (Join-Path $mixed 'empty')) 'folder kosong harus utuh'
    Assert-True (-not (Test-Path -LiteralPath $specialTargets.absent)) 'target awal tidak ada tetap tidak ada'
    Remove-JunctionSafely $rootLink
    Remove-JunctionSafely (Join-Path $mixed 'nested/link')

    # Legacy ZIP without manifest must restore real directories as before.
    $legacyDir = Join-Path $tmpBase 'legacy-source'
    New-Item -ItemType Directory -Path (Join-Path $legacyDir 'codex/old') -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $legacyDir 'codex/old/SKILL.md') -Value 'legacy' -NoNewline
    $legacyZip = Join-Path $tmpBase 'legacy.zip'
    [System.IO.Compression.ZipFile]::CreateFromDirectory($legacyDir, $legacyZip)
    Restore-Skills -BackupPath $legacyZip -Targets @{ codex = $codexSkills }
    Assert-True ((Get-Content -Raw -LiteralPath (Join-Path $codexSkills 'old/SKILL.md')) -eq 'legacy') 'ZIP lama harus pulih tanpa manifest'
    Assert-True ((Get-Content -Raw -LiteralPath (Join-Path $alphaLib 'SKILL.md')) -eq 'Alpha Kanonik') 'restore legacy tidak menyentuh pustaka'

    # Clear-AgentsSkills: junction dilepas, salinan identik dihapus, versi asing dikarantina
    $agents2 = Join-Path $tmpBase 'home2\.agents\skills'
    New-Item -ItemType Directory -Path $agents2 -Force | Out-Null
    $null = & cmd.exe /c mklink /J "$(Join-Path $agents2 'alpha')" "$alphaLib"
    Copy-Item -LiteralPath $betaLib -Destination (Join-Path $agents2 'beta') -Recurse
    New-Item -ItemType Directory -Path (Join-Path $agents2 'gamma') -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $agents2 'gamma\SKILL.md') -Value 'Gamma belum di pustaka' -NoNewline

    $dry = @(Clear-AgentsSkills -AgentsRoot $agents2 -LibraryRoot $libRoot -QuarantineRoot $quarantineRoot -DryRun)
    Assert-True ($dry.Count -eq 3) 'DryRun Clear-AgentsSkills harus melaporkan 3 entri'
    Assert-True (Test-Path -LiteralPath (Join-Path $agents2 'gamma')) 'DryRun tidak boleh memindahkan apa pun'

    $cleared = @(Clear-AgentsSkills -AgentsRoot $agents2 -LibraryRoot $libRoot -QuarantineRoot $quarantineRoot)
    $act = @{}
    foreach ($c in $cleared) { $act[$c.Skill] = $c.Action }
    Assert-True ($act['alpha'] -eq 'remove-junction') 'junction alpha harus dilepas'
    Assert-True ($act['beta'] -eq 'remove-identical-dir') 'salinan identik beta harus dihapus'
    Assert-True ($act['gamma'] -eq 'quarantine') 'gamma yang belum di pustaka harus dikarantina'
    Assert-True (@(Get-ChildItem -LiteralPath $agents2 -Force).Count -eq 0) '.agents\skills harus kosong'
    Assert-True ((Get-Content -Raw -LiteralPath (Join-Path $alphaLib 'SKILL.md')) -eq 'Alpha Kanonik') 'melepas junction tidak boleh menyentuh pustaka'
    Assert-True (@(Get-ChildItem -LiteralPath (Join-Path $quarantineRoot 'agents') -Filter 'gamma-*').Count -eq 1) 'gamma harus ada di karantina'

    # Cleanup: detach links before deleting the temporary fixture.
    foreach ($target in $targets.Values) {
        foreach ($child in @(Get-ChildItem -LiteralPath $target -Force)) {
            if (Test-IsReparsePoint $child.FullName) { Remove-JunctionSafely $child.FullName }
        }
    }
    Assert-True ([IO.Path]::GetFullPath($tmpBase).StartsWith([IO.Path]::GetFullPath($env:TEMP) + '\')) 'cleanup hanya di TEMP'
    # Cleanup
    Remove-Item -LiteralPath $tmpBase -Recurse -Force
}
catch {
    Write-Host ('FAIL: {0}' -f $_.Exception.Message)
    exit 1
}

Write-Host 'Semua assertion Test-SkillTargets lulus'
exit 0
