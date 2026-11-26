[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$InventoryPath = "$PSScriptRoot\..\manifests\skills-inventory.json",

    [Parameter(Mandatory = $false)]
    [string]$LibraryRoot = "$PSScriptRoot\..\skills",

    [Parameter(Mandatory = $false)]
    [string]$VariantsRoot = "$PSScriptRoot\..\_variants",

    [Parameter(Mandatory = $false)]
    [string]$ProvenancePath = "$PSScriptRoot\..\manifests\skills-provenance.json",

    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

. "$PSScriptRoot\lib\Common.ps1"
$InventoryPath = Resolve-WorkspacePath $InventoryPath
$LibraryRoot = Resolve-WorkspacePath $LibraryRoot
$VariantsRoot = Resolve-WorkspacePath $VariantsRoot
$ProvenancePath = Resolve-WorkspacePath $ProvenancePath

function New-SkillLibrary {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$InventoryPath,

        [Parameter(Mandatory = $true)]
        [string]$LibraryRoot,

        [Parameter(Mandatory = $true)]
        [string]$VariantsRoot,

        [Parameter(Mandatory = $false)]
        [string]$ProvenancePath,

        [switch]$DryRun
    )

    Assert-AllowedPath $LibraryRoot
    Assert-AllowedPath $VariantsRoot
    if ($ProvenancePath) {
        Assert-AllowedPath $ProvenancePath
    }

    if (-not (Test-Path -LiteralPath $InventoryPath)) {
        throw "Inventory file tidak ditemukan: $InventoryPath"
    }

    $raw = Read-TextPreserveBom $InventoryPath
    $inventory = $raw | ConvertFrom-Json

    $precedence = @{
        'claude' = 0
        'codex'  = 1
        'agents' = 2
        'orca'   = 3
    }

    $validEntries = @($inventory | Where-Object { $_.valid -eq $true })
    $groups = $validEntries | Group-Object -Property name

    $provenanceList = @()

    Write-Host ("Membangun pustaka skill kanonik di: {0}" -f $LibraryRoot)
    if ($DryRun) {
        Write-Host "MODE: -DryRun aktif (tidak ada perubahan disk yang dilakukan)."
    }

    foreach ($g in $groups) {
        $skillName = $g.Name

        # Urutkan berdasarkan presedensi
        $sorted = @($g.Group | Sort-Object {
            if ($precedence.ContainsKey($_.source)) { $precedence[$_.source] } else { 99 }
        })

        $winner = $sorted[0]
        Assert-AllowedPath $winner.path

        $sourcesPresent = @()
        $variantsList = @()

        foreach ($entry in $sorted) {
            $sourcesPresent += $entry.source

            # Cek varian yang berbeda hash dari pemenang
            if ($entry.sha256 -ne $winner.sha256) {
                $variantDest = Join-Path (Join-Path $VariantsRoot $entry.source) $skillName
                Assert-AllowedPath $variantDest

                $variantsList += [PSCustomObject]@{
                    source = $entry.source
                    sha256 = $entry.sha256
                    path   = $entry.path
                }

                if (-not $DryRun) {
                    if (Test-Path -LiteralPath $variantDest) {
                        Remove-Item -LiteralPath $variantDest -Recurse -Force
                    }
                    $parent = Split-Path -Path $variantDest -Parent
                    if (-not (Test-Path -LiteralPath $parent)) {
                        New-Item -ItemType Directory -Path $parent -Force | Out-Null
                    }
                    Copy-Item -LiteralPath $entry.path -Destination $variantDest -Recurse -Force

                    # Verifikasi integritas hash
                    $varHash = Get-TreeHash $variantDest
                    if ($varHash -ne $entry.sha256) {
                        throw "Integritas hash varian gagal untuk '$variantDest'. Diharapkan $($entry.sha256), aktual $varHash"
                    }
                }
                else {
                    Write-Host ("[DryRun] Simpan varian: {0} ({1}) -> {2}" -f $skillName, $entry.source, $variantDest)
                }
            }
        }

        # Salin pemenang ke LibraryRoot
        $destPath = Join-Path $LibraryRoot $skillName
        Assert-AllowedPath $destPath

        if ($DryRun) {
            Write-Host ("[DryRun] Salin kanonik: {0} (dari {1}) -> {2}" -f $skillName, $winner.source, $destPath)
        }
        elseif (Test-IsReparsePoint $winner.path) {
            # Sumber sudah junction (setelah Install-SkillTargets), biasanya ke $destPath
            # sendiri. Menghapus $destPath lalu menyalin akan mengosongkan pustaka.
            if (-not (Test-Path -LiteralPath $destPath)) {
                throw "Sumber '$($winner.path)' adalah junction tetapi '$destPath' tidak ada di pustaka."
            }
            $destHash = Get-TreeHash $destPath
            if ($destHash -ne $winner.sha256) {
                throw "Sumber '$($winner.path)' adalah junction dengan hash berbeda dari '$destPath'; pustaka tidak ditimpa."
            }
        }
        else {
            if (Test-Path -LiteralPath $destPath) {
                Remove-Item -LiteralPath $destPath -Recurse -Force
            }
            $parent = Split-Path -Path $destPath -Parent
            if (-not (Test-Path -LiteralPath $parent)) {
                New-Item -ItemType Directory -Path $parent -Force | Out-Null
            }
            Copy-Item -LiteralPath $winner.path -Destination $destPath -Recurse -Force

            # Verifikasi integritas hash
            $destHash = Get-TreeHash $destPath
            if ($destHash -ne $winner.sha256) {
                throw "Integritas hash pustaka gagal untuk '$destPath'. Diharapkan $($winner.sha256), aktual $destHash"
            }
        }

        $provEntry = [ordered]@{
            name          = $skillName
            winningSource = $winner.source
            winningPath   = $winner.path
            sha256        = $winner.sha256
            description   = $winner.description
            sources       = $sourcesPresent
            variants      = $variantsList
        }

        $provenanceList += [PSCustomObject]$provEntry
    }

    if (-not $DryRun -and $ProvenancePath) {
        $json = $provenanceList | ConvertTo-Json -Depth 5
        Write-TextPreserveBom $ProvenancePath $json
        Write-Host ("Provenance skill berhasil disimpan ke: {0}" -f $ProvenancePath)
    }

    return $provenanceList
}

# Eksekusi bila dipanggil langsung via CLI
if ($MyInvocation.InvocationName -ne '.' -and ($MyInvocation.Line -eq $null -or -not $MyInvocation.Line.TrimStart().StartsWith('.'))) {
    $callParams = @{
        InventoryPath  = $InventoryPath
        LibraryRoot    = $LibraryRoot
        VariantsRoot   = $VariantsRoot
        ProvenancePath = $ProvenancePath
    }
    if ($DryRun) { $callParams['DryRun'] = $true }
    New-SkillLibrary @callParams
}
