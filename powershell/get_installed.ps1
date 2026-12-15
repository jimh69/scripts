<#
.SYNOPSIS
    Fast inventory: harvest winget/choco installs from history, match to registry,
    emit Markdown. No per-app winget/choco calls in the hot path.
#>

# ---------------------------------------------------------------------------
# 1. Harvest install commands from history  (fast: single file read + regex)
# ---------------------------------------------------------------------------
$historyPath = (Get-PSReadlineOption).HistorySavePath
$historyHits = [System.Collections.Generic.List[object]]::new()

if (Test-Path $historyPath) {
    # Precompile regexes once
    $reWinget = [regex]'^\s*winget\s+(?:install|add)\s+(.+)$'
    $reChoco  = [regex]'^\s*choco(?:latey)?(?:\.exe)?\s+install\s+(.+)$'
    $reWingetId = [regex]'--id\s+("?)([^\s"]+)\1'

    foreach ($line in [System.IO.File]::ReadLines($historyPath)) {
        $m = $reWinget.Match($line)
        if ($m.Success) {
            $args = $m.Groups[1].Value
            $pkg = $null
            $idm = $reWingetId.Match($args)
            if ($idm.Success) { $pkg = $idm.Groups[2].Value }
            elseif ($args -match '^\s*("?)([^\s"-][^\s"]*)\1') { $pkg = $Matches[2] }
            if ($pkg) {
                $historyHits.Add([PSCustomObject]@{
                    Source  = 'winget'
                    Package = $pkg
                    Command = "winget install --id $pkg -e"
                })
            }
            continue
        }
        $m = $reChoco.Match($line)
        if ($m.Success) {
            foreach ($tok in ($m.Groups[1].Value -split '\s+')) {
                if ($tok -and $tok -notmatch '^-') {
                    $historyHits.Add([PSCustomObject]@{
                        Source  = 'choco'
                        Package = $tok
                        Command = "choco install $tok -y"
                    })
                }
            }
        }
    }
}

# Deduplicate by source+package; prefer first occurrence
$seen = @{}
$knownByNorm = @{}   # normalized package name -> command (for matching)
foreach ($h in $historyHits) {
    $key = "$($h.Source)|$($h.Package.ToLower())"
    if (-not $seen.ContainsKey($key)) {
        $seen[$key] = $true
        $norm = ($h.Package.ToLower() -replace '[^a-z0-9]', '')
        if ($norm -and -not $knownByNorm.ContainsKey($norm)) {
            $knownByNorm[$norm] = $h.Command
        }
    }
}

# ---------------------------------------------------------------------------
# 2. Registry inventory (fast: registry reads only)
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
# 3. Match registry apps against the known-good command map (string ops only)
# ---------------------------------------------------------------------------
function Normalize ($s) {
    if (-not $s) { return '' }
    ($s.ToLower() -replace '[^a-z0-9]', '')
}

$results = foreach ($app in $uniqueApps) {
    $norm = Normalize $app.DisplayName
    $cmd  = ''

    # Exact normalized match first
    if ($knownByNorm.ContainsKey($norm)) {
        $cmd = $knownByNorm[$norm]
    } else {
        # Substring match: known package name contained in display name or vice versa
        foreach ($k in $knownByNorm.Keys) {
            if ($k.Length -ge 3 -and ($norm.Contains($k) -or $k.Contains($norm))) {
                $cmd = $knownByNorm[$k]
                break
            }
        }
    }

    [PSCustomObject]@{
        DisplayName    = $app.DisplayName
        Version        = $app.DisplayVersion
        InstallCommand = $cmd
    }
}

# ---------------------------------------------------------------------------
# 4. Which history packages were NOT matched to a registry app?
# ---------------------------------------------------------------------------
$matchedCommands = @{}
foreach ($r in $results) { if ($r.InstallCommand) { $matchedCommands[$r.InstallCommand] = $true } }

$unmatchedHistory = foreach ($h in $historyHits) {
    if (-not $matchedCommands.ContainsKey($h.Command)) { $h }
}
$unmatchedHistory = $unmatchedHistory | Sort-Object Source, Package -Unique

# ---------------------------------------------------------------------------
# 5. Markdown output
# ---------------------------------------------------------------------------
$sb = [System.Text.StringBuilder]::new()
[void]$sb.AppendLine('| Application | Version | Install command |')
[void]$sb.AppendLine('|---|---|---|')
foreach ($r in $results) {
    $name = $r.DisplayName -replace '\|', '\|'
    $ver  = $r.Version     -replace '\|', '\|'
    $cmd  = if ($r.InstallCommand) { '`' + ($r.InstallCommand -replace '\|', '\|') + '`' } else { '' }
    [void]$sb.AppendLine("| $name | $ver | $cmd |")
}

if ($unmatchedHistory) {
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('### In history but not matched to a registry entry')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('| Source | Package | Command |')
    [void]$sb.AppendLine('|---|---|---|')
    foreach ($h in $unmatchedHistory) {
        $cmd = '`' + ($h.Command -replace '\|', '\|') + '`'
        [void]$sb.AppendLine("| $($h.Source) | $($h.Package) | $cmd |")
    }
}

$out = "$env:USERPROFILE\Desktop\InstalledSoftware_ReinstallList.md"
$sb.ToString() | Set-Content -Path $out -Encoding UTF8

Write-Host "Wrote: $out" -ForegroundColor Green
Write-Host "  Apps            : $($results.Count)"
Write-Host "  With command    : $(($results | Where-Object InstallCommand).Count)"
Write-Host "  History hits    : $($historyHits.Count)"
Write-Host "  Unmatched hist. : $($unmatchedHistory.Count)"