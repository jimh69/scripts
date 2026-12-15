<#
.SYNOPSIS
    Inventories installed software, resolves an install command via winget then choco,
    and cross-references PowerShell command history for prior winget/choco usage.
    Output: Markdown table.
#>

# ---------------------------------------------------------------------------
# 1. Registry inventory (all four uninstall keys)
# ---------------------------------------------------------------------------
$paths = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKCU:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)

$rawApps = foreach ($path in $paths) {
    Get-ItemProperty $path -ErrorAction SilentlyContinue | Where-Object {
        $_.DisplayName -and -not $_.SystemComponent -and
        $_.DisplayName -notmatch '^(KB\d+|Security Update|Cumulative Update|Update for|Microsoft Visual C\+\+)'
    } | Select-Object DisplayName, DisplayVersion
}
$uniqueApps = $rawApps | Sort-Object DisplayName -Unique

# ---------------------------------------------------------------------------
# 2. Command history scan
#    Collect every winget/choco invocation from PSReadLine history.
# ---------------------------------------------------------------------------
$historyPath = (Get-PSReadlineOption).HistorySavePath
$historyHits = @()

if (Test-Path $historyPath) {
    $historyLines = Get-Content $historyPath
    foreach ($line in $historyLines) {
        # winget install / winget add  -> capture the id or name argument
        if ($line -match '^\s*winget\s+(?:install|add)\s+(.+)$') {
            $args = $Matches[1]
            # Pull --id/-e style ids first, else first non-flag token
            $pkg = $null
            if ($args -match '--id\s+("?)([^\s"]+)\1') { $pkg = $Matches[2] }
            elseif ($args -match '^\s*("?)([^\s"-][^\s"]*)\1') { $pkg = $Matches[2] }
            if ($pkg) { $historyHits += [PSCustomObject]@{ Source='winget'; Package=$pkg; Raw=$line.Trim() } }
        }
        # choco install -> capture package name(s)
        elseif ($line -match '^\s*choco(?:latey)?\s+install\s+(.+)$') {
            $args = $Matches[1] -split '\s+'
            foreach ($tok in $args) {
                if ($tok -notmatch '^-') {
                    $historyHits += [PSCustomObject]@{ Source='choco'; Package=$tok; Raw=$line.Trim() }
                }
            }
        }
    }
}

# Dedupe history hits by source+package (keep one)
$historyHits = $historyHits | Sort-Object Source, Package -Unique

# ---------------------------------------------------------------------------
# 3. Resolve install command for each registered app (winget -> choco -> blank)
# ---------------------------------------------------------------------------
$chocoAvailable = $null -ne (Get-Command choco -ErrorAction SilentlyContinue)

function Normalize ($s) {
    if (-not $s) { return '' }
    ($s.ToLower() -replace '[^a-z0-9]', '')
}

function Resolve-Winget ($displayName) {
    try {
        $rows = winget search --name "$displayName" --accept-source-agreements --disable-interactivity 2>$null
        if (-not $rows) { return $null }
        foreach ($line in ($rows | Select-Object -Skip 2)) {
            $cols = $line -split '\s{2,}'
            if ($cols.Count -lt 2) { continue }
            $id = $cols[0].Trim(); $name = $cols[1].Trim()
            if ((Normalize $name) -eq (Normalize $displayName)) { return $id }
        }
        return $null
    } catch { return $null }
}

function Resolve-Choco ($displayName) {
    if (-not $chocoAvailable) { return $null }
    try {
        $rows = choco search "$displayName" --exact --limit-output 2>$null
        if (-not $rows) { return $null }
        foreach ($line in $rows) {
            $pkg = ($line -split '\|')[0].Trim()
            if ($pkg -and $pkg -notmatch 'packages found') { return $pkg }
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

    $wingetId = Resolve-Winget $app.DisplayName
    $command  = ''
    if ($wingetId) {
        $command = "winget install --id $wingetId -e"
    } else {
        $chocoPkg = Resolve-Choco $app.DisplayName
        if ($chocoPkg) { $command = "choco install $chocoPkg -y" }
    }

    $results += [PSCustomObject]@{
        DisplayName    = $app.DisplayName
        Version        = $app.DisplayVersion
        InstallCommand = $command       # blank => user resolves by hand
    }
}

# ---------------------------------------------------------------------------
# 4. Mark apps that also appear in history (matched by normalized name/id)
# ---------------------------------------------------------------------------
$installedNames = $results | ForEach-Object { Normalize $_.DisplayName }

$historyPackages = $historyHits | ForEach-Object {
    [PSCustomObject]@{
        Source   = $_.Source
        Package  = $_.Package
        # Best-effort link to a registry DisplayName
        MatchedDisplayName = ($results |
            Where-Object { (Normalize $_.DisplayName) -like "*$(Normalize $historyHits[0].Package)*" } |
            Select-Object -First 1).DisplayName
    }
}

# ---------------------------------------------------------------------------
# 5. Emit Markdown table
# ---------------------------------------------------------------------------
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine('| Application | Version | Install command |')
[void]$sb.AppendLine('|---|---|---|')

foreach ($r in $results) {
    $name = $r.DisplayName -replace '\|', '\|'
    $ver  = ($r.Version -replace '\|', '\|')
    $cmd  = if ($r.InstallCommand) { '`' + ($r.InstallCommand -replace '\|', '\|') + '`' } else { '' }
    [void]$sb.AppendLine("| $name | $ver | $cmd |")
}

# Separate section listing history hits that could not be tied to a registered app
$unmatchedHistory = $historyHits | Where-Object {
    $p = $_.Package
    -not ($installedNames | Where-Object { $_ -and ($_ -like "*$(Normalize $p)*" -or (Normalize $p) -like "*$_*") })
}

if ($unmatchedHistory) {
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('### Installed via history (not matched to a registry entry)')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('| Source | Package | Command used |')
    [void]$sb.AppendLine('|---|---|---|')
    foreach ($h in $unmatchedHistory) {
        $raw = '`' + ($h.Raw -replace '\|', '\|') + '`'
        [void]$sb.AppendLine("| $($h.Source) | $($h.Package) | $raw |")
    }
}

$out = "$env:USERPROFILE\Desktop\InstalledSoftware_ReinstallList.md"
$sb.ToString() | Set-Content -Path $out -Encoding UTF8

Write-Host "Wrote Markdown table to: $out" -ForegroundColor Green
Write-Host "  Apps inventoried : $($results.Count)"
Write-Host "  Resolved command : $(($results | Where-Object InstallCommand).Count)"
Write-Host "  History hits     : $($historyHits.Count)"
Write-Host "  Unmatched history: $($unmatchedHistory.Count)"