# Tests for bin\lib\Common.ps1 - safety harness primitives.
# Run via tests\Run-Tests.ps1 (one child PowerShell process per test file).
# Convention: every test file wraps its body in try/catch and exits 1 on failure,
# otherwise PowerShell -File exits 0 even when commands were not found.

$ErrorActionPreference = 'Stop'

try {
    . "$PSScriptRoot\..\bin\lib\Common.ps1"

    # --- Deny-list / allow-list ---------------------------------------------

    Assert-True (Test-IsDeniedPath 'C:\work\AI Agent\secret.txt') 'path AI Agent harus ditolak'
    Assert-True (Test-IsDeniedPath 'C:\work\ai agent secret') 'case-insensitive harus ditolak'
    Assert-True (-not (Test-IsDeniedPath 'C:\work\Hermes AI Agent Codex')) 'nama yang hanya mengandung kata itu harus diizinkan'
    Assert-True (-not (Test-IsDeniedPath 'C:\work\Normal Project')) 'folder normal harus diizinkan'

    $threw = $false
    try { Assert-AllowedPath 'C:\work\AI Agent' } catch { $threw = $true }
    Assert-True $threw 'Assert-AllowedPath harus throw untuk path terlarang'

    $threw = $false   # kontrol negatif: pola $threw harus tetap false untuk path sah
    try { Assert-AllowedPath 'C:\work\Normal Project' } catch { $threw = $true }
    Assert-True (-not $threw) 'kontrol negatif: path sah tidak boleh throw'

    Assert-AllowedPath 'C:\work\Hermes AI Agent Codex'
    Assert-True (-not (Test-IsDeniedPath '')) 'path kosong bukan path terlarang'
    Assert-True (Test-IsDeniedPath 'C:/work/AI Agent/x') 'separator / juga harus ditolak'
    Assert-True (Test-IsDeniedPath 'C:\work\AI Agent \x') 'spasi di akhir nama folder bukan bypass'

    # --- Get-TreeHash -------------------------------------------------------

    $tmp = Join-Path $env:TEMP ('hash-' + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $tmp | Out-Null
    Set-Content -LiteralPath (Join-Path $tmp 'a.txt') -Value 'x' -NoNewline
    $h1 = Get-TreeHash $tmp
    Set-Content -LiteralPath (Join-Path $tmp 'a.txt') -Value 'y' -NoNewline
    $h2 = Get-TreeHash $tmp
    Assert-True ($h1 -ne $h2) 'hash harus berubah saat isi berubah'
    Remove-Item -LiteralPath $tmp -Recurse -Force

    $tree = Join-Path $env:TEMP ('tree-' + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $tree | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $tree 'sub\deep') | Out-Null
    Set-Content -LiteralPath (Join-Path $tree 'a.txt') -Value 'a' -NoNewline
    Set-Content -LiteralPath (Join-Path $tree 'sub\b.txt') -Value 'b' -NoNewline
    $ha = Get-TreeHash $tree
    $hb = Get-TreeHash $tree
    Assert-True ($ha -eq $hb) 'hash harus stabil antar pemanggilan'
    Assert-True ($ha -match '^[0-9a-f]{64}$') 'hash harus hex SHA256'
    Assert-True ((Get-TreeHash (Join-Path $tree 'sub')) -ne $ha) 'hash subfolder harus beda dari root'
    Move-Item -LiteralPath (Join-Path $tree 'sub\b.txt') -Destination (Join-Path $tree 'sub\c.txt')
    Assert-True ((Get-TreeHash $tree) -ne $ha) 'hash harus berubah saat nama file berubah'
    Remove-Item -LiteralPath $tree -Recurse -Force

    $threw = $false
    try { Get-TreeHash (Join-Path $env:TEMP ('missing-' + [guid]::NewGuid())) } catch { $threw = $true }
    Assert-True $threw 'Get-TreeHash harus throw untuk path yang tidak ada'

    # Tree yang berisi folder terlarang harus ditolak, bukan di-hash sebagian.
    $poison = Join-Path $env:TEMP ('poison-' + [guid]::NewGuid())
    New-Item -ItemType Directory -Path (Join-Path $poison 'AI Agent') -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $poison 'AI Agent\x.txt') -Value 'rahasia' -NoNewline
    Set-Content -LiteralPath (Join-Path $poison 'ok.txt') -Value 'ok' -NoNewline
    $threw = $false
    try { Get-TreeHash $poison } catch { $threw = $true }
    Assert-True $threw 'Get-TreeHash harus throw bila tree memuat folder AI Agent'
    Remove-Item -LiteralPath $poison -Recurse -Force

    # --- Read/Write-TextPreserveBom ----------------------------------------

    $bomDir = Join-Path $env:TEMP ('bom-' + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $bomDir | Out-Null

    $withBom = Join-Path $bomDir 'with-bom.md'
    [System.IO.File]::WriteAllText($withBom, "hello`r`n", (New-Object System.Text.UTF8Encoding($true)))
    Write-TextPreserveBom $withBom "world`r`n"
    $b1 = [System.IO.File]::ReadAllBytes($withBom)
    Assert-True ($b1.Length -ge 3 -and $b1[0] -eq 0xEF -and $b1[1] -eq 0xBB -and $b1[2] -eq 0xBF) 'BOM harus dipertahankan'
    Assert-True ((Read-TextPreserveBom $withBom) -ceq "world`r`n") 'isi dengan BOM harus utuh (termasuk newline)'

    $noBom = Join-Path $bomDir 'no-bom.md'
    [System.IO.File]::WriteAllText($noBom, "hello`r`n", (New-Object System.Text.UTF8Encoding($false)))
    Write-TextPreserveBom $noBom "world`r`n"
    $b2 = [System.IO.File]::ReadAllBytes($noBom)
    Assert-True (-not ($b2.Length -ge 3 -and $b2[0] -eq 0xEF -and $b2[1] -eq 0xBB -and $b2[2] -eq 0xBF)) 'tanpa BOM harus tetap tanpa BOM'
    Assert-True ((Read-TextPreserveBom $noBom) -ceq "world`r`n") 'isi tanpa BOM harus utuh'

    $nested = Join-Path $bomDir 'new\nested\file.md'
    Write-TextPreserveBom $nested 'baru'
    Assert-True ((Read-TextPreserveBom $nested) -ceq 'baru') 'folder induk harus dibuat otomatis'

    $beforeIdem = Get-TreeHash $bomDir
    Write-TextPreserveBom $nested 'baru'
    Assert-True ((Get-TreeHash $bomDir) -eq $beforeIdem) 'penulisan ulang teks sama harus idempoten'
    Remove-Item -LiteralPath $bomDir -Recurse -Force

    # --- Remove-JunctionSafely ---------------------------------------------

    $jroot = Join-Path $env:TEMP ('junc-' + [guid]::NewGuid())
    $target = Join-Path $jroot 'target'
    $link = Join-Path $jroot 'link'
    New-Item -ItemType Directory -Path $target -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $target 'keep.txt') -Value 'keep' -NoNewline
    cmd /c mklink /J "$link" "$target" | Out-Null
    Assert-True (Test-Path -LiteralPath $link) 'junction uji harus berhasil dibuat'
    Remove-JunctionSafely $link
    Assert-True (-not (Test-Path -LiteralPath $link)) 'junction harus hilang'
    Assert-True (Test-Path -LiteralPath (Join-Path $target 'keep.txt')) 'isi target tidak boleh terhapus'

    Remove-JunctionSafely $link   # idempoten: sudah tidak ada
    $threw = $false
    try { Remove-JunctionSafely $target } catch { $threw = $true }
    Assert-True $threw 'Remove-JunctionSafely harus menolak folder biasa'
    Assert-True (Test-Path -LiteralPath (Join-Path $target 'keep.txt')) 'folder biasa harus tetap utuh'
    Assert-True (-not (Test-IsReparsePoint $link)) 'path yang tidak ada bukan reparse point'
    Assert-True (-not (Test-IsReparsePoint $target)) 'folder biasa bukan reparse point'
    cmd /c mklink /J "$link" "$target" | Out-Null
    Assert-True (Test-IsReparsePoint $link) 'junction harus terdeteksi sebagai reparse point'
    Remove-JunctionSafely $link
    Remove-Item -LiteralPath $jroot -Recurse -Force

    # Default param "$PSScriptRoot\..\x" kosong di PS 5.1 [CmdletBinding()] -> harus ke root workspace
    $ws = Split-Path -Parent $PSScriptRoot
    Assert-True ((Resolve-WorkspacePath '\..\skills') -eq (Join-Path $ws 'skills')) 'path \..\skills harus diarahkan ke workspace'
    Assert-True ((Resolve-WorkspacePath 'C:\abc\skills') -eq 'C:\abc\skills') 'path absolut tidak boleh diubah'
    Assert-True ((Resolve-WorkspacePath 'skills') -eq 'skills') 'path relatif biasa tidak boleh diubah'
}
catch {
    Write-Host ('FAIL: {0}' -f $_.Exception.Message)
    exit 1
}

Write-Host 'Semua assertion lulus'
exit 0
