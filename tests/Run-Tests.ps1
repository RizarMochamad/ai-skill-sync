# Runs every tests\Test-*.ps1 in its own child PowerShell process.
# Prints one PASS/FAIL line per file. Exits 1 if any file fails.
# No Pester, PowerShell 5.1 compatible.

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$testDir = $PSScriptRoot
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
if (-not (Test-Path -LiteralPath $psExe)) { $psExe = 'powershell.exe' }

$files = @(Get-ChildItem -LiteralPath $testDir -Filter 'Test-*.ps1' -File | Sort-Object Name)
if ($files.Count -eq 0) {
    Write-Host 'FAIL: tidak ada file tests\Test-*.ps1'
    exit 1
}

$failed = 0
foreach ($file in $files) {
    $outFile = [System.IO.Path]::GetTempFileName()
    $errFile = [System.IO.Path]::GetTempFileName()
    $exitCode = 1
    $lines = @()
    try {
        $procArgs = @(
            '-NoProfile'
            '-ExecutionPolicy', 'Bypass'
            '-File', ('"{0}"' -f $file.FullName)
        )
        $proc = Start-Process -FilePath $psExe -ArgumentList $procArgs -NoNewWindow -Wait -PassThru `
            -RedirectStandardOutput $outFile -RedirectStandardError $errFile
        $exitCode = $proc.ExitCode
        $lines += @(Get-Content -LiteralPath $outFile -ErrorAction SilentlyContinue)
        $stderr = @(Get-Content -LiteralPath $errFile -ErrorAction SilentlyContinue)
        $lines += $stderr

        # A test file that leaks an unhandled PowerShell error can still exit 0
        # (e.g. dot-sourcing a missing file). Treat formatted error output as failure.
        if ($exitCode -eq 0 -and (@($stderr | Where-Object { $_ -match 'CategoryInfo|FullyQualifiedErrorId' }).Count -gt 0)) {
            $exitCode = 99
        }
    }
    finally {
        Remove-Item -LiteralPath $outFile, $errFile -Force -ErrorAction SilentlyContinue
    }

    if ($exitCode -eq 0) {
        Write-Host ('PASS {0}' -f $file.Name)
    }
    else {
        $failed++
        Write-Host ('FAIL {0} (exit {1})' -f $file.Name, $exitCode)
        foreach ($line in $lines) { Write-Host ('     {0}' -f $line) }
    }
}

if ($failed -gt 0) {
    Write-Host ('FAILED: {0} dari {1} file test gagal' -f $failed, $files.Count)
    exit 1
}

Write-Host ('PASSED: {0} file test lulus' -f $files.Count)
exit 0
