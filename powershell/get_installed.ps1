<#
.SYNOPSIS
    Inventories installed software and resolves an install command via winget, then choco, else leaves it for manual handling.
	see https://chat.deepseek.com/a/chat/s/bf5f52c6-2f47-49a1-9a2c-b464aa5f35ed
#>

$paths = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKCU:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)

$rawApps = foreach ($path in $paths) {
    Get-ItemProperty $path -ErrorAction SilentlyContinue | Where-Object {
        $_.DisplayName -and -not $_.SystemComponent -and $_.DisplayName -notmatch '^(KB\d+|Security Update|Cumulative Update|Update for|Microsoft Visual C\+\+)'
    } | Select-Object DisplayName, DisplayVersion, Publisher
}
$uniqueApps = $rawApps | Sort-Object DisplayName -Unique

# --- Preflight: is choco available? ---
$chocoAvailable = $null -ne (Get-Command choco -ErrorAction SilentlyContinue)

# --- Helper: normalize a name for comparison ---
function Normalize ($s) {
    if (-not $s) { return '' }
    ($s.ToLower() -replace '[^a-z0-9]', '')
}

# --- Helper: try winget, return exact-ish Id or $null ---
function Resolve-Winget ($displayName) {
    try {
        $rows = winget search --name "$displayName" --accept-source-agreements --disable-interactivity 2>$null
        if (-not $rows) { return $null }
        # Skip header + separator lines; parse remaining rows
        $data = $rows | Select-Object -Skip 2
        foreach ($line in $data) {
            # Winget columns are space-padded; split on 2+ spaces
            $cols = $line -split '\s{2,}'
            if ($cols.Count -lt 2) { continue }
            $id = $cols[0].Trim()
            $name = $cols[1].Trim()
            # Accept only a strong name match to avoid installing the wrong thing
            if ((Normalize $name) -eq (Normalize $displayName)) {
                return $id
            }
        }
        return $null
    } catch { return $null }
}

# --- Helper: try choco, return package name or $null ---
function Resolve-Choco ($displayName) {
    if (-not $chocoAvailable) { return $null }
    try {
        # choco search returns lines like: "pkgname version [Approved] Downloads - ..."
        $rows = choco search "$displayName" --exact --limit-output 2>$null
        if (-not $rows) { return $null }
        foreach ($line in $rows) {
            $parts = $line -split '\|'
            if ($parts.Count -lt 1) { continue }
            $pkg = $parts[0].Trim()
            # --exact already constrains the name; accept first hit
            if ($pkg -and $pkg -notmatch '^\d+\s+packages found') {
                return $pkg
            }
        }
        return $null
    } catch { return $null }
}

$results = @()
$i = 0
foreach ($app in $uniqueApps) {
    $i++
    Write-Progress -Activity "Resolving install commands" -Status $app.DisplayName `
        -PercentComplete (($i / $uniqueApps.Count) * 100)

    $wingetId   = Resolve-Winget $app.DisplayName
    $chocoPkg   = $null
    $method     = 'MANUAL'
    $command    = ''

    if ($wingetId) {
        $method  = 'winget'
        $command = "winget install --id $wingetId -e"
    } else {
        $chocoPkg = Resolve-Choco $app.DisplayName
        if ($chocoPkg) {
            $method  = 'choco'
            $command = "choco install $chocoPkg -y"
        }
        # else: leave method='MANUAL', command='' — user resolves
    }

    $results += [PSCustomObject]@{
        DisplayName    = $app.DisplayName
        Version        = $app.DisplayVersion
        Publisher      = $app.Publisher
        Method         = $method        # winget | choco | MANUAL
        PackageId      = if ($wingetId) { $wingetId } elseif ($chocoPkg) { $chocoPkg } else { '' }
        InstallCommand = $command       # blank when MANUAL
    }
}

$out = "$env:USERPROFILE\Desktop\InstalledSoftware_ReinstallList.csv"
$results | Export-Csv -Path $out -NoTypeInformation -Encoding UTF8

$manual = ($results | Where-Object Method -eq 'MANUAL').Count
Write-Host "Done. Wrote $($results.Count) rows to $out" -ForegroundColor Green
Write-Host "  winget: $(($results | Where-Object Method -eq 'winget').Count)" -ForegroundColor Cyan
Write-Host "  choco : $(($results | Where-Object Method -eq 'choco').Count)"  -ForegroundColor Cyan
Write-Host "  MANUAL: $manual (no package-manager match; resolve these by hand)" -ForegroundColor Yellow