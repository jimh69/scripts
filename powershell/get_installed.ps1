<#
.SYNOPSIS
    Fast inventory: harvest winget/choco installs from history, match to registry,
    emit one merged Markdown table. No per-app external calls.
#>

# ---------------------------------------------------------------------------
# 1. Harvest install commands from history
# ---------------------------------------------------------------------------
$historyPath = (Get-PSReadlineOption).HistorySavePath
$historyHits = [System.Collections.Generic.List[object]]::new()

if (Test-Path $historyPath) {
    $reWinget   = [regex]'^\s*winget\s+(?:install|add)\s+(.+)$'
    $reChoco    = [regex]'^\s*choco(?:latey)?(?:\.exe)?\s+install\s+(.+)$'
    $reWingetId = [regex]'--id\s+("?)([^\s"]+)\1'

    foreach ($line in [System.IO.File]::ReadLines($historyPath)) {
        $m = $reWinget.Match($line)
        if ($m.Success) {
            $args = $m.Groups[1].Value<#
.SYNOPSIS
    Fast inventory: harvest winget/choco installs from history, match to registry,
    emit one merged Markdown table. No per-app external calls.
#>

# ---------------------------------------------------------------------------
# 0. Manual alias table
#    Key   = normalized registry DisplayName
#    Value = normalized known package name (from history)
#    Use when a display name and its package ID are semantically the same but
#    don't share enough tokens for the automatic matcher to link them.
# ---------------------------------------------------------------------------
$manualAliases = @{
    'copilotcli'            = 'githubcopilot'
    'jetbrainsmononerdfont' = 'devcomjetbrainsmononerdfont'
	'starship' = 'starshipstarship'
	'flux' = 'fluxcdflux'
	'powershell76110x64' = 'microsoftpowershell'
}

# ---------------------------------------------------------------------------
# 1. Harvest install commands from history
# ---------------------------------------------------------------------------
$historyPath = (Get-PSReadlineOption).HistorySavePath
$historyHits = [System.Collections.Generic.List[object]]::new()

if (Test-Path $historyPath) {
    $reWinget   = [regex]'^\s*winget\s+(?:install|add)\s+(.+)$'
    $reChoco    = [regex]'^\s*choco(?:latey)?(?:\.exe)?\s+install\s+(.+)$'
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

# Deduplicate; build a list of known packages (original + normalized + tokens)
$seen  = @{}
$known = [System.Collections.Generic.List[object]]::new()
$knownByNorm = @{}   # normalized -> Command, for O(1) alias lookups

foreach ($h in $historyHits) {
    $key = "$($h.Source)|$($h.Package.ToLower())"
    if ($seen.ContainsKey($key)) { continue }
    $seen[$key] = $true

    $orig = $h.Package
    $norm = ($orig.ToLower() -replace '[^a-z0-9]', '')

    $tokens = @(
        $orig -split '[^A-Za-z0-9]+' |
        ForEach-Object { $_ -split '(?<=[a-z0-9])(?=[A-Z])' } |
        Where-Object { $_ } |
        ForEach-Object { $_.ToLower() }
    )

    $known.Add([PSCustomObject]@{
        Package = $orig
        Norm    = $norm
        Tokens  = $tokens
        Command = $h.Command
    })

    if ($norm -and -not $knownByNorm.ContainsKey($norm)) {
        $knownByNorm[$norm] = $h.Command
    }
}

# ---------------------------------------------------------------------------
# 2. Registry inventory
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
# 3. Match each registry app against the known list
#    Tier 0: manual alias table
#    Tier 1: exact normalized match
#    Tier 2: whole-token subset (short side must be fully covered, min token len 3)
# ---------------------------------------------------------------------------
function Normalize ($s) { if (-not $s) { return '' }; ($s.ToLower() -replace '[^a-z0-9]', '') }

function Get-AppTokens ($s) {
    if (-not $s) { return @() }
    @(
        $s -split '[^A-Za-z0-9]+' |
        ForEach-Object { $_ -split '(?<=[a-z0-9])(?=[A-Z])' } |
        Where-Object { $_ } |
        ForEach-Object { $_.ToLower() }
    )
}

$results      = [System.Collections.Generic.List[object]]::new()
$usedCommands = @{}

foreach ($app in $uniqueApps) {
    $norm   = Normalize $app.DisplayName
    $tokens = Get-AppTokens $app.DisplayName
    $cmd    = ''

    # --- Tier 0: manual alias ---
    if ($manualAliases.ContainsKey($norm)) {
        $targetNorm = $manualAliases[$norm]
        if ($knownByNorm.ContainsKey($targetNorm)) {
            $cmd = $knownByNorm[$targetNorm]
        }
    }

    # --- Tier 1: exact normalized match ---
    if (-not $cmd) {
        $exact = $known | Where-Object { $_.Norm -eq $norm } | Select-Object -First 1
        if ($exact) { $cmd = $exact.Command }
    }

    # --- Tier 2: whole-token subset ---
    if (-not $cmd) {
        $candidates = foreach ($k in $known) {
            if (-not $k.Tokens -or -not $tokens) { continue }
            $short, $long = if ($k.Tokens.Count -le $tokens.Count) { $k.Tokens, $tokens } else { $tokens, $k.Tokens }
            $allIn = $true
            foreach ($t in $short) { if ($long -notcontains $t) { $allIn = $false; break } }
            if (-not $allIn) { continue }
            if (-not ($short | Where-Object { $_.Length -ge 3 })) { continue }
            [PSCustomObject]@{ Known = $k; Score = $short.Count }
        }
        $best = $candidates | Sort-Object Score -Descending | Select-Object -First 1
        if ($best) { $cmd = $best.Known.Command }
    }

    $results.Add([PSCustomObject]@{
        DisplayName    = $app.DisplayName
        Version        = $app.DisplayVersion
        InstallCommand = $cmd
    })
    if ($cmd) { $usedCommands[$cmd] = $true }
}

# ---------------------------------------------------------------------------
# 4. Merge in unmatched history entries as extra rows
# ---------------------------------------------------------------------------
foreach ($h in ($historyHits | Sort-Object Source, Package -Unique)) {
    if ($usedCommands.ContainsKey($h.Command)) { continue }
    $results.Add([PSCustomObject]@{
        DisplayName    = $h.Package
        Version        = ''          # blank per request
        InstallCommand = $h.Command
    })
}

# ---------------------------------------------------------------------------
# 5. Markdown: one table
# ---------------------------------------------------------------------------
$results = $results | Sort-Object DisplayName

$sb = [System.Text.StringBuilder]::new()
[void]$sb.AppendLine('| Application | Version | Install command |')
[void]$sb.AppendLine('|---|---|---|')
foreach ($r in $results) {
    $name = $r.DisplayName -replace '\|', '\|'
    $ver  = $r.Version     -replace '\|', '\|'
    $cmd  = if ($r.InstallCommand) { '`' + ($r.InstallCommand -replace '\|', '\|') + '`' } else { '' }
    [void]$sb.AppendLine("| $name | $ver | $cmd |")
}

$out = "$env:USERPROFILE\Desktop\InstalledSoftware_ReinstallList.md"
$sb.ToString() | Set-Content -Path $out -Encoding UTF8

Write-Host "Wrote: $out" -ForegroundColor Green
Write-Host "  Rows            : $($results.Count)"
Write-Host "  With command    : $(($results | Where-Object InstallCommand).Count)"
Write-Host "  History-only    : $(($results | Where-Object { -not $_.Version -and $_.InstallCommand }).Count)"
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

# Deduplicate; build a list of known packages (original + normalized + tokens)
$seen = @{}
$known = [System.Collections.Generic.List[object]]::new()
foreach ($h in $historyHits) {
    $key = "$($h.Source)|$($h.Package.ToLower())"
    if ($seen.ContainsKey($key)) { continue }
    $seen[$key] = $true

    $orig = $h.Package
    $norm = ($orig.ToLower() -replace '[^a-z0-9]', '')

    # Tokens: split on non-alphanumerics, then split camelCase transitions
    $tokens = @(
        $orig -split '[^A-Za-z0-9]+' |
        ForEach-Object { $_ -split '(?<=[a-z0-9])(?=[A-Z])' } |
        Where-Object { $_ } |
        ForEach-Object { $_.ToLower() }
    )

    $known.Add([PSCustomObject]@{
        Package  = $orig
        Norm     = $norm
        Tokens   = $tokens
        Command  = $h.Command
    })
}

# ---------------------------------------------------------------------------
# 2. Registry inventory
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
# 3. Match each registry app against the known list
# ---------------------------------------------------------------------------
function Normalize ($s) { if (-not $s) { return '' }; ($s.ToLower() -replace '[^a-z0-9]', '') }

function Get-AppTokens ($s) {
    if (-not $s) { return @() }
    @(
        $s -split '[^A-Za-z0-9]+' |
        ForEach-Object { $_ -split '(?<=[a-z0-9])(?=[A-Z])' } |
        Where-Object { $_ } |
        ForEach-Object { $_.ToLower() }
    )
}

$results = [System.Collections.Generic.List[object]]::new()
$usedCommands = @{}

foreach ($app in $uniqueApps) {
    $norm   = Normalize $app.DisplayName
    $tokens = Get-AppTokens $app.DisplayName
    $cmd    = ''

    # Tier 1: exact normalized match
    $exact = $known | Where-Object { $_.Norm -eq $norm } | Select-Object -First 1
    if ($exact) {
        $cmd = $exact.Command
    } else {
        # Tier 2: whole-token overlap (registry tokens vs package tokens).
        # Accept only if the shorter token set is a subset of the longer one
        # AND the shorter has >=1 token of length >= 3 (avoids "git" -> "github").
        $candidates = foreach ($k in $known) {
            if (-not $k.Tokens -or -not $tokens) { continue }
            $short, $long = if ($k.Tokens.Count -le $tokens.Count) { $k.Tokens, $tokens } else { $tokens, $k.Tokens }
            # every token of the short side must appear in the long side
            $allIn = $true
            foreach ($t in $short) { if ($long -notcontains $t) { $allIn = $false; break } }
            if (-not $allIn) { continue }
            if (-not ($short | Where-Object { $_.Length -ge 3 })) { continue }
            [PSCustomObject]@{ Known = $k; Score = $short.Count }
        }
        # Prefer the most specific (highest token count of the short side)
        $best = $candidates | Sort-Object Score -Descending | Select-Object -First 1
        if ($best) { $cmd = $best.Known.Command }
    }

    $results.Add([PSCustomObject]@{
        DisplayName    = $app.DisplayName
        Version        = $app.DisplayVersion
        InstallCommand = $cmd
    })
    if ($cmd) { $usedCommands[$cmd] = $true }
}

# ---------------------------------------------------------------------------
# 4. Merge in unmatched history entries as extra rows
# ---------------------------------------------------------------------------
foreach ($h in ($historyHits | Sort-Object Source, Package -Unique)) {
    if ($usedCommands.ContainsKey($h.Command)) { continue }
    $results.Add([PSCustomObject]@{
        DisplayName    = $h.Package
        Version        = ''          # blank per request
        InstallCommand = $h.Command
    })
}

# ---------------------------------------------------------------------------
# 5. Markdown: one table
# ---------------------------------------------------------------------------
$results = $results | Sort-Object DisplayName

$sb = [System.Text.StringBuilder]::new()
[void]$sb.AppendLine('| Application | Version | Install command |')
[void]$sb.AppendLine('|---|---|---|')
foreach ($r in $results) {
    $name = $r.DisplayName -replace '\|', '\|'
    $ver  = $r.Version     -replace '\|', '\|'
    $cmd  = if ($r.InstallCommand) { '`' + ($r.InstallCommand -replace '\|', '\|') + '`' } else { '' }
    [void]$sb.AppendLine("| $name | $ver | $cmd |")
}

$out = "$env:USERPROFILE\Desktop\InstalledSoftware_ReinstallList.md"
$sb.ToString() | Set-Content -Path $out -Encoding UTF8

Write-Host "Wrote: $out" -ForegroundColor Green
Write-Host "  Rows            : $($results.Count)"
Write-Host "  With command    : $(($results | Where-Object InstallCommand).Count)"
Write-Host "  History-only    : $(($results | Where-Object { -not $_.Version -and $_.InstallCommand }).Count)"