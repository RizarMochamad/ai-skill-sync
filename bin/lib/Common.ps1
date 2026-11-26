# Common.ps1 - shared safety harness primitives for the skill-sync tooling.
# PowerShell 5.1 compatible. Dot-source from scripts/tests:
#   . "$PSScriptRoot\..\bin\lib\Common.ps1"
#
# Protected-folder rule: paths with a segment exactly equal to one of $DenySegments
# (case-insensitive) are NEVER read, written, hashed or removed. Edit $DenySegments
# below for your own off-limits folder names. Names that merely contain them are allowed.

$script:DenySegments = @('AI Agent', 'AI Agent Secret')

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) {
        throw ('ASSERT FAILED: {0}' -f $Message)
    }
}

function Test-IsDeniedPath([string]$Path) {
    if ([string]::IsNullOrEmpty($Path)) { return $false }
    $segments = $Path -split '[\\/]+' | Where-Object { $_ -ne '' }
    foreach ($s in $segments) {
        # Win32 membuang spasi/titik di akhir nama folder, jadi 'AI Agent ' harus
        # dianggap sama dengan 'AI Agent'.
        $segment = $s.TrimEnd(' ', '.')
        foreach ($d in $script:DenySegments) {
            if ([string]::Equals($segment, $d, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
        }
    }
    return $false
}

function Assert-AllowedPath([string]$Path) {
    if ([string]::IsNullOrEmpty($Path)) {
        throw 'Path kosong tidak diizinkan.'
    }
    if (Test-IsDeniedPath $Path) {
        throw ('Path terlarang (AI Agent / AI Agent Secret): {0}' -f $Path)
    }
}

function Get-TreeHash([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if (-not $item.PSIsContainer) {
        throw ('Get-TreeHash membutuhkan folder: {0}' -f $Path)
    }
    $root = $item.FullName
    Assert-AllowedPath $root

    $entries = New-Object 'System.Collections.Generic.List[string]'
    $stack = New-Object 'System.Collections.Generic.Stack[string]'
    $stack.Push($root)

    # Manual traversal so junctions/symlinks are not followed (avoids loops and
    # keeps the hash a function of real files only).
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        foreach ($child in (Get-ChildItem -LiteralPath $dir -Force -ErrorAction Stop)) {
            # Deny-list berlaku untuk seluruh isi tree, bukan hanya root: jangan
            # pernah membaca folder terlarang yang kebetulan ada di dalamnya.
            if (Test-IsDeniedPath $child.FullName) {
                throw ('Path terlarang di dalam tree, hashing dibatalkan: {0}' -f $child.FullName)
            }
            $isReparse = [bool]($child.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
            if ($child.PSIsContainer) {
                if (-not $isReparse) { $stack.Push($child.FullName) }
                continue
            }
            if ($isReparse) { continue }

            $relative = $child.FullName.Substring($root.Length).TrimStart('\', '/')
            $relative = $relative -replace '\\', '/'
            $fileHash = (Get-FileHash -LiteralPath $child.FullName -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
            $entries.Add(('{0}|{1}' -f $relative, $fileHash))
        }
    }

    $entries.Sort([System.StringComparer]::Ordinal)
    $payload = ($entries -join "`n")
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hashBytes = $sha.ComputeHash($bytes)
    }
    finally {
        $sha.Dispose()
    }
    return (($hashBytes | ForEach-Object { $_.ToString('x2') }) -join '')
}

$script:WorkspaceRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

function Resolve-WorkspacePath([string]$Path) {
    # PS 5.1: di skrip [CmdletBinding()], $PSScriptRoot kosong saat default param()
    # dievaluasi, sehingga "$PSScriptRoot\..\skills" menjadi "\..\skills" (= C:\skills).
    if ($Path -match '^[\\/]\.\.[\\/](.*)$') {
        return (Join-Path $script:WorkspaceRoot $Matches[1])
    }
    return $Path
}

function Invoke-NativeCapture([string]$Exe, [string[]]$Arguments) {
    # PS 5.1 + ErrorActionPreference=Stop mengubah baris stderr exe (mis. warning
    # preload codebase-memory) menjadi error fatal. Tangkap stdout/stderr terpisah;
    # gagal/tidaknya ditentukan exit code.
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $all = @(& $Exe @Arguments 2>&1)
        $code = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prev
    }
    $isErr = { $_ -is [System.Management.Automation.ErrorRecord] }
    return [PSCustomObject]@{
        ExitCode = $code
        Stdout   = @($all | Where-Object { -not (& $isErr) } | ForEach-Object { "$_" })
        Stderr   = @($all | Where-Object $isErr | ForEach-Object { $_.ToString() })
    }
}

function Test-IsReparsePoint([string]$Path) {
    # Junction/symlink: menyalin "dari" path ini setelah menghapus tujuannya bisa
    # menghapus sumbernya sendiri (junction ke pustaka). Pemanggil wajib cek ini.
    try {
        $attributes = [System.IO.File]::GetAttributes($Path)
    }
    catch {
        return $false
    }
    return (($attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
}

function New-JunctionSafely([string]$Path, [string]$Target) {
    Assert-AllowedPath $Path
    Assert-AllowedPath $Target
    if ((Test-Path -LiteralPath $Path) -or (Test-IsReparsePoint $Path)) {
        throw ('Path junction sudah ada: {0}' -f $Path)
    }
    $parent = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    New-Item -ItemType Junction -Path $Path -Target $Target -ErrorAction Stop | Out-Null
}

function Remove-JunctionSafely([string]$Path) {
    if ([string]::IsNullOrEmpty($Path)) { return }
    Assert-AllowedPath $Path

    $attributes = $null
    try {
        $attributes = [System.IO.File]::GetAttributes($Path)
    }
    catch {
        return   # sudah tidak ada (idempoten)
    }

    if (($attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) {
        throw ('Bukan junction/reparse point, menolak menghapus: {0}' -f $Path)
    }

    $null = & cmd.exe /c rmdir "$Path"
    if ($LASTEXITCODE -ne 0) {
        throw ('cmd rmdir gagal (exit {0}): {1}' -f $LASTEXITCODE, $Path)
    }
}

function Read-TextPreserveBom([string]$Path) {
    Assert-AllowedPath $Path
    # StreamReader mendeteksi dan melepas BOM; isi (termasuk newline) tetap utuh.
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Write-TextPreserveBom([string]$Path, [string]$Text) {
    Assert-AllowedPath $Path

    $hasBom = $false
    if ([System.IO.File]::Exists($Path)) {
        $existing = [System.IO.File]::ReadAllBytes($Path)
        if ($existing.Length -ge 3 -and $existing[0] -eq 0xEF -and $existing[1] -eq 0xBB -and $existing[2] -eq 0xBF) {
            $hasBom = $true
        }
    }

    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }

    $encoding = New-Object System.Text.UTF8Encoding($hasBom)
    [System.IO.File]::WriteAllText($Path, $Text, $encoding)
}
