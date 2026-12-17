#Requires -RunAsAdministrator
# Install-DevStack.ps1
# Self-hosted / local-first AI-enabled Windows development stack
# Focus: IDEs, CLIs, runtimes, databases, containers/K8s tooling, observability, WSL
# Run: powershell -ExecutionPolicy Bypass -File .\Install-DevStack.ps1

param(
    [Parameter(Mandatory=$false)]
    [string]$InstallDir = "C:\Tools\"
)

$ErrorActionPreference = "Continue"
$ProgressPreference = "SilentlyContinue"

# If InstallDir not explicitly provided and running interactively, prompt user
if (-not $PSBoundParameters.ContainsKey('InstallDir') -and [System.Environment]::UserInteractive) {
    $userInput = Read-Host "Enter installation directory for tools (default: C:\Tools\)"
    if (-not [string]::IsNullOrWhiteSpace($userInput)) {
        $InstallDir = $userInput
    }
}

# Ensure InstallDir ends with a backslash
$InstallDir = $InstallDir.TrimEnd('\') + '\'

function Write-Section($msg) {
    Write-Host "`n========================================" -ForegroundColor Cyan
    Write-Host " $msg" -ForegroundColor Cyan
    Write-Host "========================================`n" -ForegroundColor Cyan
}

$script:Failures = New-Object System.Collections.Generic.List[string]
function Add-Failure {
    param([string]$Message)
    $script:Failures.Add($Message)
    Write-Host "  ✗ $Message" -ForegroundColor Red
}

function Test-InstallerSignature {
    param([string]$Path)
    $sig = Get-AuthenticodeSignature -FilePath $Path -ErrorAction SilentlyContinue
    if ($null -eq $sig -or $sig.Status -eq 'NotSigned') {
        Write-Host "  ⚠ Installer is unsigned; continuing without Authenticode verification: $Path" -ForegroundColor DarkYellow
        return $true
    }
    if ($sig.Status -eq 'Valid') { return $true }
    Add-Failure "Installer signature check failed ($($sig.Status)): $Path"
    return $false
}

function Invoke-Installer {
    param(
        [string]$FilePath,
        [string]$Arguments,
        [string]$Name
    )
    $proc = Start-Process $FilePath -ArgumentList $Arguments -Wait -PassThru
    if ($proc.ExitCode -in @(0, 3010)) {
        Write-Host "  ✓ $Name installer finished (exit $($proc.ExitCode))" -ForegroundColor Green
        if ($proc.ExitCode -eq 3010) { Write-Host "    (reboot required to complete)" -ForegroundColor DarkYellow }
    } else {
        Add-Failure "$Name installer failed (exit $($proc.ExitCode))"
    }
}

function Install-WingetPkg {
    param(
        [Parameter(Mandatory=$true)][string]$Id,
        [string]$Name = $Id
    )
    winget list -e --id $Id --accept-source-agreements *> $null
    if ($LASTEXITCODE -eq 0) {
        Write-Host "  ✓ $Name already installed ($Id)" -ForegroundColor Green
        return
    }
    Write-Host "→ Installing $Name ($Id) ..." -ForegroundColor Yellow
    try {
        winget install -e --id $Id --accept-package-agreements --accept-source-agreements --disable-interactivity
        if ($LASTEXITCODE -eq 0) {
            Write-Host "  ✓ $Name installed" -ForegroundColor Green
        } else {
            Add-Failure "$Name install failed (winget exit $LASTEXITCODE, id $Id)"
        }
    } catch {
        Add-Failure "$Name install failed: $_"
    }
}

function Set-PermanentEnv {
    param(
        [string]$Name,
        [string]$Value,
        [ValidateSet("Machine","User")]$Scope = "Machine"
    )
    [Environment]::SetEnvironmentVariable($Name, $Value, $Scope)
    Set-Item -Path "Env:$Name" -Value $Value   # current session
}

function Add-ToPath {
    param(
        [string]$Dir,
        [ValidateSet("Machine","User")]$Scope = "Machine"
    )
    if (-not (Test-Path $Dir)) { return }
    $current = [Environment]::GetEnvironmentVariable("Path", $Scope)
    $parts = @()
    if (-not [string]::IsNullOrWhiteSpace($current)) {
        $parts = @($current -split ';' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    }
    $normalized = $Dir.TrimEnd('\')
    if ($parts | Where-Object { $_.Trim().TrimEnd('\') -ieq $normalized }) { return }
    $parts += $Dir
    try {
        [Environment]::SetEnvironmentVariable("Path", ($parts -join ';'), $Scope)
    } catch {
        Write-Host "  ⚠ Failed to update $Scope PATH for ${Dir}: $_" -ForegroundColor DarkYellow
        return
    }
    $sessionParts = @($env:Path -split ';' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if (-not ($sessionParts | Where-Object { $_.Trim().TrimEnd('\') -ieq $normalized })) {
        $env:Path = (@($sessionParts) + $Dir) -join ';'
    }
    Write-Host "Added to $Scope PATH: $Dir" -ForegroundColor Green
}

# ------------------------------------------------------------
Write-Section "0. Prerequisites – winget + basic tools"
# ------------------------------------------------------------
if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
    Write-Host "winget not found. Install 'App Installer' from the Microsoft Store, then re-run." -ForegroundColor Red
    exit 1
}

# Refresh PATH helper
function Refresh-Path {
    $parts = @('Machine','User') | ForEach-Object {
        $value = [System.Environment]::GetEnvironmentVariable("Path", $_)
        if (-not [string]::IsNullOrWhiteSpace($value)) { $value -split ';' }
    } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    $env:Path = $parts -join ';'
}

# ------------------------------------------------------------
Write-Section "1. IDEs – VS Code, OpenIDEA, Zed, Theia"
# ------------------------------------------------------------
Install-WingetPkg -Id "Microsoft.VisualStudioCode" -Name "Visual Studio Code"
# OpenIDEA (Rust-based IntelliJ-style open-source IDE) – no official winget yet → download latest MSI/setup
Write-Host "→ OpenIDEA: downloading latest Windows installer from GitHub releases ..." -ForegroundColor Yellow
try {
    $oiRel = Invoke-RestMethod -Uri "https://api.github.com/repos/l0ng-ai/openidea/releases/latest" -Headers @{ "User-Agent" = "DevStack" }
    $oiAsset = $oiRel.assets | Where-Object { $_.name -match "x64.*setup\.exe|x64.*\.msi" } | Select-Object -First 1
    if ($oiAsset) {
        $oiPath = "$env:TEMP\$($oiAsset.name)"
        Invoke-WebRequest -Uri $oiAsset.browser_download_url -OutFile $oiPath -ErrorAction Stop
        if (Test-InstallerSignature $oiPath) {
            if ($oiAsset.name -match "\.msi$") {
                Invoke-Installer -FilePath msiexec.exe -Arguments "/i `"$oiPath`" /qn" -Name "OpenIDEA"
            } else {
                Invoke-Installer -FilePath $oiPath -Arguments "/S" -Name "OpenIDEA"
            }
        }
    } else {
        Add-Failure "OpenIDEA: could not locate Windows asset – download manually from https://openidea.sh or GitHub releases"
    }
} catch {
    Add-Failure "OpenIDEA download/install failed: $_ – install manually from https://openidea.sh"
}

Install-WingetPkg -Id "ZedIndustries.Zed" -Name "Zed"
# Theia IDE (Eclipse Theia desktop) – download official Windows setup
Write-Host "→ Theia IDE: downloading latest Windows installer ..." -ForegroundColor Yellow
try {
    $theiaUrl = "https://download.eclipse.org/theia/ide/latest/windows/TheiaIDESetup.exe"
    $theiaPath = "$env:TEMP\TheiaIDESetup.exe"
    Invoke-WebRequest -Uri $theiaUrl -OutFile $theiaPath -ErrorAction Stop
    if (Test-InstallerSignature $theiaPath) {
        Invoke-Installer -FilePath $theiaPath -Arguments "/S" -Name "Theia IDE"
    }
} catch {
    Add-Failure "Theia IDE download/install failed: $_ – get it from https://theia-ide.org/ or https://download.eclipse.org/theia/ide/latest/windows/"
}

# ------------------------------------------------------------
Write-Section "2. Runtimes – Node, Python"
# ------------------------------------------------------------
Install-WingetPkg -Id "OpenJS.NodeJS.LTS" -Name "Node.js LTS"

Install-WingetPkg -Id "9NQ7512CXL7T" -Name "Python Install Manager (PEP 773)"

Refresh-Path
if (Get-Command py -ErrorAction SilentlyContinue) {
    py install default
    if ($LASTEXITCODE -ne 0) {
        Add-Failure "'py install default' failed (exit $LASTEXITCODE)"
    } else {
        Write-Host "  ✓ Python default set (py install default)" -ForegroundColor Green
    }
} else {
    Add-Failure "Python launcher 'py' not found after installing Python Install Manager – reopen the terminal and run: py install default"
}

# ------------------------------------------------------------
Write-Section "3. Git + GitHub CLI + Forgejo CLI (fj)"
# ------------------------------------------------------------
Install-WingetPkg -Id "Git.Git" -Name "Git"
Install-WingetPkg -Id "GitHub.cli" -Name "GitHub CLI (gh)"

# fj (Forgejo CLI) – pre-built Windows binary from Codeberg/forgejo-contrib
Write-Host "→ fj (Forgejo CLI): downloading Windows binary ..." -ForegroundColor Yellow
try {
    $fjDir = Join-Path $InstallDir "fj"
    New-Item -ItemType Directory -Force -Path $fjDir | Out-Null
    $fjRel = Invoke-RestMethod -Uri "https://codeberg.org/api/v1/repos/forgejo-contrib/forgejo-cli/releases/latest" -Headers @{ "User-Agent" = "DevStack" }
    $fjAsset = $fjRel.assets | Where-Object { $_.name -match "x86_64.*windows.*\.zip$|windows.*x86_64.*\.zip$|\.exe$" } | Select-Object -First 1
    if ($fjAsset) {
        $fjDownload = Join-Path $env:TEMP $fjAsset.name
        Invoke-WebRequest -Uri $fjAsset.browser_download_url -OutFile $fjDownload -ErrorAction Stop
        if ($fjAsset.name -match "\.zip$") {
            Expand-Archive -Path $fjDownload -DestinationPath $fjDir -Force
            Remove-Item $fjDownload -Force -ErrorAction SilentlyContinue
        } elseif (-not (Test-Path "$fjDir\fj.exe")) {
            Move-Item $fjDownload "$fjDir\fj.exe" -Force
        }
        $fjExe = Get-ChildItem $fjDir -Recurse -Filter "*.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($fjExe) {
            if ($fjExe.FullName -ne "$fjDir\fj.exe") { Move-Item $fjExe.FullName "$fjDir\fj.exe" -Force }
            Add-ToPath -Dir $fjDir -Scope Machine
            Write-Host "  ✓ fj installed to $fjDir" -ForegroundColor Green
        } else {
            Add-Failure "fj: no .exe found in downloaded asset $($fjAsset.name)"
        }
    } else {
        Add-Failure "fj binary not auto-detected. Download from https://codeberg.org/forgejo-contrib/forgejo-cli/releases and place fj.exe in PATH (alternative: cargo install --locked forgejo-cli)"
    }
} catch {
    Add-Failure "fj install failed: $_"
}

# ------------------------------------------------------------
Write-Section "4. Podman + Podman Desktop"
# ------------------------------------------------------------
Install-WingetPkg -Id "RedHat.Podman" -Name "Podman"
Install-WingetPkg -Id "RedHat.Podman-Desktop" -Name "Podman Desktop"

# ------------------------------------------------------------
Write-Section "5. Agent / AI CLIs – Copilot, Cline, OpenCode, Open WebUI"
# ------------------------------------------------------------
# GitHub Copilot CLI (the gh-copilot extension is archived upstream; use the standalone CLI)
Install-WingetPkg -Id "GitHub.Copilot" -Name "GitHub Copilot CLI"

Write-Host "→ Cline CLI (npm) ..." -ForegroundColor Yellow
try {
    npm install -g cline
    if ($LASTEXITCODE -ne 0) {
        Add-Failure "Cline CLI install failed (npm exit $LASTEXITCODE) – ensure Node is on PATH and retry: npm i -g cline"
    } else {
        Write-Host "  ✓ Cline CLI installed (cline auth / cline)" -ForegroundColor Green
    }
} catch {
    Add-Failure "Cline CLI failed: $_ – ensure Node is on PATH and retry: npm i -g cline"
}

Write-Host "→ OpenCode CLI (npm) ..." -ForegroundColor Yellow
try {
    npm install -g @opencode/cli
    if ($LASTEXITCODE -ne 0) {
        Add-Failure "OpenCode CLI install failed (npm exit $LASTEXITCODE). Alternatives: scoop install opencode or download from https://opencode.ai/download"
    } else {
        Write-Host "  ✓ OpenCode CLI installed" -ForegroundColor Green
    }
} catch {
    Add-Failure "OpenCode CLI failed: $_ – alternatives: scoop install opencode or https://opencode.ai/download"
}

# Open WebUI – typically run via container (Podman) or pip; we prepare both
Write-Host "→ Open WebUI: preparing container-friendly install notes + optional pip ..." -ForegroundColor Yellow
Write-Host "  Recommended (after Podman is running):" -ForegroundColor Cyan
Write-Host "    podman run -d -p 3000:8080 -v open-webui:/app/backend/data --name open-webui --restart always ghcr.io/open-webui/open-webui:main" -ForegroundColor White
Write-Host "  Or pip (Python required): pip install open-webui" -ForegroundColor White

# ------------------------------------------------------------
Write-Section "6. Databases – SQLite, PostgreSQL, DuckDB"
# ------------------------------------------------------------
# SQLite is usually already present or comes with many tools; install CLI if available
Install-WingetPkg -Id "SQLite.SQLite" -Name "SQLite"   # may vary; fallback below
Write-Host "→ DuckDB CLI ..." -ForegroundColor Yellow
try {
    winget list -e --id DuckDB.cli --accept-source-agreements *> $null
    if ($LASTEXITCODE -eq 0) {
        Write-Host "  ✓ DuckDB CLI already installed" -ForegroundColor Green
    } else {
        winget install -e --id DuckDB.cli --accept-package-agreements --accept-source-agreements --disable-interactivity
        if ($LASTEXITCODE -eq 0) {
            Write-Host "  ✓ DuckDB CLI installed (winget)" -ForegroundColor Green
        } else {
            # manual fallback
            $duckUrl = "https://github.com/duckdb/duckdb/releases/latest/download/duckdb-cli-windows-amd64.zip"
            $duckZip = "$env:TEMP\duckdb.zip"
            $duckDir = Join-Path $InstallDir "duckdb"
            Invoke-WebRequest -Uri $duckUrl -OutFile $duckZip -ErrorAction Stop
            Expand-Archive -Path $duckZip -DestinationPath $duckDir -Force
            Remove-Item $duckZip -Force -ErrorAction SilentlyContinue
            Add-ToPath -Dir $duckDir -Scope Machine
            Write-Host "  ✓ DuckDB CLI extracted to $duckDir" -ForegroundColor Green
        }
    }
} catch {
    Add-Failure "DuckDB CLI install failed: $_ – download from https://duckdb.org/docs/installation/"
}

Install-WingetPkg -Id "PostgreSQL.PostgreSQL.17" -Name "PostgreSQL 17"   # installs server + tools; adjust versioned ID if prompted

# ------------------------------------------------------------
Write-Section "7. Java ecosystem – JDK, Maven, Tomcat + environment variables"
# ------------------------------------------------------------
Write-Host "`n=== Java toolchain (JDK 25 LTS + Maven + Tomcat) ===" -ForegroundColor Yellow

# Install current LTS JDK (Eclipse Temurin 25)
Install-WingetPkg -Id "EclipseAdoptium.Temurin.25.JDK" -Name "Eclipse Temurin JDK 25 (LTS)"

# Detect installed JDK path (Temurin default location); sort by parsed version, not name
$jdkRoot = Get-ChildItem "C:\Program Files\Eclipse Adoptium" -Directory -Filter "jdk-25*" -ErrorAction SilentlyContinue |
           Sort-Object -Descending -Property { if ($_.Name -match 'jdk-(\d+\.\d+\.\d+)') { [version]$Matches[1] } else { [version]'0.0.0' } } |
           Select-Object -First 1 -ExpandProperty FullName

if (-not $jdkRoot) {
    # Fallback common locations
    $candidates = @(
        "C:\Program Files\Eclipse Adoptium\jdk-25*",
        "C:\Program Files\Microsoft\jdk-25*",
        "C:\Program Files\Java\jdk-25*"
    )
    foreach ($c in $candidates) {
        $found = Get-Item $c -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found) { $jdkRoot = $found.FullName; break }
    }
}

if ($jdkRoot -and (Test-Path "$jdkRoot\bin\java.exe")) {
    Write-Host "Detected JAVA_HOME candidate: $jdkRoot" -ForegroundColor Green
    Set-PermanentEnv -Name "JAVA_HOME" -Value $jdkRoot -Scope Machine
    Add-ToPath -Dir "$jdkRoot\bin" -Scope Machine
} else {
    Add-Failure "Could not auto-detect JDK 25 installation path – set JAVA_HOME manually after install"
}

# Maven – pinned binary distribution from the Apache archive (dlcdn only keeps current releases)
$mavenVersion = "3.9.9"   # update version + hash together; check https://maven.apache.org/download.cgi
$mavenSha256 = "4EC3F26FB1A692473AEA0235C300BD20F0F9FE741947C82C1234CEFD76AC3A3C"
$mavenZip = "$env:TEMP\apache-maven-$mavenVersion-bin.zip"
$mavenRoot = Join-Path $InstallDir "apache-maven-$mavenVersion"

if (-not (Test-Path "$mavenRoot\bin\mvn.cmd")) {
    Write-Host "Downloading Apache Maven $mavenVersion ..." -ForegroundColor Cyan
    try {
        Invoke-WebRequest -Uri "https://archive.apache.org/dist/maven/maven-3/$mavenVersion/binaries/apache-maven-$mavenVersion-bin.zip" `
                          -OutFile $mavenZip -UseBasicParsing -ErrorAction Stop
        $mavenActual = (Get-FileHash $mavenZip -Algorithm SHA256).Hash
        if ($mavenActual -ne $mavenSha256) { throw "SHA256 mismatch for Maven zip (expected $mavenSha256, got $mavenActual)" }
        New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
        Expand-Archive -Path $mavenZip -DestinationPath $InstallDir -Force
        Remove-Item $mavenZip -Force
    } catch {
        Remove-Item $mavenZip -Force -ErrorAction SilentlyContinue
        Write-Host "  ⚠ Maven download/extract failed: $_" -ForegroundColor DarkYellow
    }
}

if (Test-Path "$mavenRoot\bin\mvn.cmd") {
    Set-PermanentEnv -Name "MAVEN_HOME" -Value $mavenRoot -Scope Machine
    Add-ToPath -Dir "$mavenRoot\bin" -Scope Machine
    Write-Host "Maven installed at $mavenRoot" -ForegroundColor Green
} else {
    Add-Failure "Maven not present at $mavenRoot\bin\mvn.cmd after install attempt"
}

# Tomcat – pinned release from the Apache archive (11.x for modern Jakarta EE)
$tomcatVersion = "11.0.30"   # update version + hash together; check https://tomcat.apache.org/
$tomcatSha256 = "7DD0A748ABB3F572DBE6CC69778373F9579BDADB5FE78E046837DB0593150E41"
$tomcatZip = "$env:TEMP\apache-tomcat-$tomcatVersion-windows-x64.zip"
$tomcatRoot = Join-Path $InstallDir "apache-tomcat-$tomcatVersion"

if (-not (Test-Path "$tomcatRoot\bin\catalina.bat")) {
    Write-Host "Downloading Apache Tomcat $tomcatVersion ..." -ForegroundColor Cyan
    try {
        Invoke-WebRequest -Uri "https://archive.apache.org/dist/tomcat/tomcat-11/v$tomcatVersion/bin/apache-tomcat-$tomcatVersion-windows-x64.zip" `
                          -OutFile $tomcatZip -UseBasicParsing -ErrorAction Stop
        $tomcatActual = (Get-FileHash $tomcatZip -Algorithm SHA256).Hash
        if ($tomcatActual -ne $tomcatSha256) { throw "SHA256 mismatch for Tomcat zip (expected $tomcatSha256, got $tomcatActual)" }
        New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
        Expand-Archive -Path $tomcatZip -DestinationPath $InstallDir -Force
        Remove-Item $tomcatZip -Force
    } catch {
        Remove-Item $tomcatZip -Force -ErrorAction SilentlyContinue
        Write-Host "  ⚠ Tomcat download/extract failed: $_" -ForegroundColor DarkYellow
    }
}

if (Test-Path "$tomcatRoot\bin\catalina.bat") {
    Set-PermanentEnv -Name "CATALINA_HOME" -Value $tomcatRoot -Scope Machine
    # Optional: also set CATALINA_BASE if you want a separate instance later
    Add-ToPath -Dir "$tomcatRoot\bin" -Scope Machine
    Write-Host "Tomcat installed at $tomcatRoot (CATALINA_HOME set)" -ForegroundColor Green
} else {
    Add-Failure "Tomcat not present at $tomcatRoot\bin\catalina.bat after install attempt"
}

Refresh-Path

# Quick verification based on the files this script installs (not pre-existing session env)
Write-Host "`nVerification:" -ForegroundColor Cyan
# Presence failures above already recorded a failure each; here we only report the script's own roots
$javaExeOk = $jdkRoot -and (Test-Path "$jdkRoot\bin\java.exe")
Write-Host "JAVA_HOME set by script: $javaExeOk ($jdkRoot)"
$mvnOk = Test-Path "$mavenRoot\bin\mvn.cmd"
Write-Host "MAVEN_HOME set by script: $mvnOk ($mavenRoot)"
$catalinaOk = Test-Path "$tomcatRoot\bin\catalina.bat"
Write-Host "CATALINA_HOME set by script: $catalinaOk ($tomcatRoot)"
if (Get-Command java -ErrorAction SilentlyContinue) { java -version 2>&1 | Select-Object -First 1 }
if (Get-Command mvn -ErrorAction SilentlyContinue) { mvn -version 2>&1 | Select-Object -First 3 }

# ------------------------------------------------------------
Write-Section "8. Bruno (API client)"
# ------------------------------------------------------------
Install-WingetPkg -Id "Bruno.Bruno" -Name "Bruno"

# ------------------------------------------------------------
Write-Section "9. Kubernetes & IaC – k9s, kubectl, Helm, Terraform"
# ------------------------------------------------------------
Install-WingetPkg -Id "Kubernetes.kubectl" -Name "kubectl"
Install-WingetPkg -Id "Helm.Helm" -Name "Helm"
Install-WingetPkg -Id "Hashicorp.Terraform" -Name "Terraform"
Install-WingetPkg -Id "Derailed.k9s" -Name "k9s"

# ------------------------------------------------------------
Write-Section "10. Traefik (binary)"
# ------------------------------------------------------------
Write-Host "→ Traefik: downloading latest Windows binary ..." -ForegroundColor Yellow
try {
    $trRel = Invoke-RestMethod -Uri "https://api.github.com/repos/traefik/traefik/releases/latest" -Headers @{ "User-Agent" = "DevStack" }
    $trAsset = $trRel.assets | Where-Object { $_.name -match "windows_amd64\.zip" } | Select-Object -First 1
    if ($trAsset) {
        $trZip = "$env:TEMP\traefik.zip"
        $trDir = Join-Path $InstallDir "traefik"
        Invoke-WebRequest -Uri $trAsset.browser_download_url -OutFile $trZip -ErrorAction Stop
        # Verify against the release checksums file before extracting/running anything
        $trSumsUrl = $trAsset.browser_download_url -replace '_windows_amd64\.zip$', '_checksums.txt'
        $trSumsPath = "$env:TEMP\traefik-checksums.txt"
        Invoke-WebRequest -Uri $trSumsUrl -OutFile $trSumsPath -ErrorAction Stop
        $expected = (Get-Content $trSumsPath | Where-Object { $_ -match [regex]::Escape($trAsset.name) } | Select-Object -First 1) -split '\s+' | Select-Object -First 1
        Remove-Item $trSumsPath -Force -ErrorAction SilentlyContinue
        if (-not $expected) { throw "Could not find checksum for $($trAsset.name) in release checksums file" }
        $trActual = (Get-FileHash $trZip -Algorithm SHA256).Hash
        if ($trActual -ine $expected) { throw "SHA256 mismatch for Traefik zip (expected $expected, got $trActual)" }
        New-Item -ItemType Directory -Force -Path $trDir | Out-Null
        Expand-Archive -Path $trZip -DestinationPath $trDir -Force
        Remove-Item $trZip -Force -ErrorAction SilentlyContinue
        Add-ToPath -Dir $trDir -Scope Machine
        Write-Host "  ✓ Traefik placed in $trDir (checksum verified)" -ForegroundColor Green
    } else {
        Add-Failure "Traefik: no windows_amd64 asset found in latest release – see https://github.com/traefik/traefik/releases"
    }
} catch {
    Add-Failure "Traefik download/verification failed: $_ – see https://github.com/traefik/traefik/releases"
}

# ------------------------------------------------------------
Write-Section "11. Monitoring – Prometheus + Grafana (binaries / notes)"
# ------------------------------------------------------------
Write-Host "→ Prometheus + Grafana are best run as containers for local use." -ForegroundColor Cyan
Write-Host "  After Podman is ready you can use:" -ForegroundColor White
Write-Host @"
  # Prometheus
  podman run -d --name prometheus -p 9090:9090 prom/prometheus

  # Grafana
  podman run -d --name grafana -p 3000:3000 grafana/grafana-oss
"@ -ForegroundColor Gray

# Optional native install via winget
Install-WingetPkg -Id "GrafanaLabs.Grafana.OSS" -Name "Grafana OSS"
# Prometheus rarely has a clean winget package; prefer container or manual zip from https://prometheus.io/download/

# ------------------------------------------------------------
Write-Section "12. WSL"
# ------------------------------------------------------------
Write-Host "→ Enabling WSL + installing default Ubuntu distro ..." -ForegroundColor Yellow
try {
    wsl --install --no-distribution   # enable features
    if ($LASTEXITCODE -ne 0) {
        Add-Failure "WSL feature enable failed (exit $LASTEXITCODE) – run manually: wsl --install"
    } else {
        wsl --install -d Ubuntu        # or Ubuntu-24.04 etc.
        if ($LASTEXITCODE -ne 0) {
            Add-Failure "WSL Ubuntu install failed (exit $LASTEXITCODE) – reboot if prompted, then run: wsl --install -d Ubuntu"
        } else {
            Write-Host "  ✓ WSL + Ubuntu install initiated (reboot may be required, then finish Ubuntu setup on first launch)" -ForegroundColor Green
        }
    }
} catch {
    Add-Failure "WSL setup failed: $_ – run manually: wsl --install, then: wsl --install -d Ubuntu"
}

# ------------------------------------------------------------
Write-Section "Post-install notes & verification"
# ------------------------------------------------------------
Refresh-Path
Write-Host @"
Recommended next steps:

1. Restart the terminal (or reboot) so PATH changes take effect.
2. Authenticate tools:
   - gh auth login
   - copilot   (GitHub Copilot CLI; sign in on first run)
   - cline auth
   - fj auth login   (point at your local Forgejo)
3. Start Podman Desktop and initialize a Podman machine if needed.
4. For local Forgejo + CI (GitHub-like UI):
   Use the earlier docker-compose / podman-compose snippet for Forgejo + Actions.
5. Open WebUI (local LLM UI):
   podman run -d -p 3000:8080 -v open-webui:/app/backend/data --name open-webui --restart always ghcr.io/open-webui/open-webui:main
6. Verify key binaries:
   code --version
   zed --version
   node -v ; npm -v
   python --version
   java -version
   mvn -v
   kubectl version --client
   helm version
   terraform version
   k9s version
   bruno --version   (or launch the app)
   gh --version
   podman --version

Optional: install k3d / k3s inside WSL or via Podman for a local cluster.
Optional: Ollama for local models – winget install Ollama.Ollama (or download from ollama.com)

Script finished. Some downloaders (OpenIDEA, Theia, Tomcat, fj, Traefik) may need manual confirmation or version pinning.
"@ -ForegroundColor Green

if ($script:Failures.Count -gt 0) {
    Write-Host "`nCompleted WITH $($script:Failures.Count) failure(s):" -ForegroundColor Red
    $script:Failures | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
    $host.SetShouldExit(1)
} else {
    Write-Host "`nAll tracked installations succeeded." -ForegroundColor Green
}