#Requires -RunAsAdministrator
# Install-DevStack.ps1
# Self-hosted / local-first AI-enabled Windows development stack
# Focus: IDEs, CLIs, runtimes, databases, containers/K8s tooling, observability, WSL
# Run: powershell -ExecutionPolicy Bypass -File .\Install-DevStack.ps1

$ErrorActionPreference = "Continue"
$ProgressPreference = "SilentlyContinue"

function Write-Section($msg) {
    Write-Host "`n========================================" -ForegroundColor Cyan
    Write-Host " $msg" -ForegroundColor Cyan
    Write-Host "========================================`n" -ForegroundColor Cyan
}

function Install-WingetPkg {
    param(
        [Parameter(Mandatory=$true)][string]$Id,
        [string]$Name = $Id
    )
    Write-Host "→ Installing $Name ($Id) ..." -ForegroundColor Yellow
    try {
        winget install -e --id $Id --accept-package-agreements --accept-source-agreements --disable-interactivity
        if ($LASTEXITCODE -eq 0) {
            Write-Host "  ✓ $Name installed" -ForegroundColor Green
        } else {
            Write-Host "  ⚠ $Name may already be installed or failed (exit $LASTEXITCODE)" -ForegroundColor DarkYellow
        }
    } catch {
        Write-Host "  ✗ Failed: $_" -ForegroundColor Red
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
    if ($current -notlike "*$Dir*") {
        $new = if ([string]::IsNullOrWhiteSpace($current)) { $Dir } else { "$current;$Dir" }
        [Environment]::SetEnvironmentVariable("Path", $new, $Scope)
        $env:Path += ";$Dir"
        Write-Host "Added to $Scope PATH: $Dir" -ForegroundColor Green
    }
}

function Refresh-Path {
    $env:Path = [System.Environment]::GetEnvironmentVariable("Path","Machine") + ";" +
                [System.Environment]::GetEnvironmentVariable("Path","User")
}

# ------------------------------------------------------------
Write-Section "0. Prerequisites – winget + basic tools"
# ------------------------------------------------------------
if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
    Write-Host "winget not found. Install 'App Installer' from the Microsoft Store, then re-run." -ForegroundColor Red
    exit 1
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
        Invoke-WebRequest -Uri $oiAsset.browser_download_url -OutFile $oiPath
        if ($oiPath -match "\.msi$") {
            Start-Process msiexec.exe -ArgumentList "/i `"$oiPath`" /qn" -Wait
        } else {
            Start-Process $oiPath -ArgumentList "/S" -Wait
        }
        Write-Host "  ✓ OpenIDEA installer launched" -ForegroundColor Green
    } else {
        Write-Host "  ⚠ Could not locate OpenIDEA Windows asset – download manually from https://openidea.sh or GitHub releases" -ForegroundColor DarkYellow
    }
} catch {
    Write-Host "  ⚠ OpenIDEA download failed: $_ – install manually from https://openidea.sh" -ForegroundColor DarkYellow
}

Install-WingetPkg -Id "ZedIndustries.Zed" -Name "Zed"

# Theia IDE (Eclipse Theia desktop) – download official Windows setup
Write-Host "→ Theia IDE: downloading latest Windows installer ..." -ForegroundColor Yellow
try {
    $theiaUrl = "https://download.eclipse.org/theia/ide/latest/windows/TheiaIDESetup.exe"
    $theiaPath = "$env:TEMP\TheiaIDESetup.exe"
    Invoke-WebRequest -Uri $theiaUrl -OutFile $theiaPath -ErrorAction Stop
    Start-Process $theiaPath -ArgumentList "/S" -Wait
    Write-Host "  ✓ Theia IDE installer launched (silent if supported)" -ForegroundColor Green
} catch {
    Write-Host "  ⚠ Theia download failed. Get it from https://theia-ide.org/ or https://download.eclipse.org/theia/ide/latest/windows/" -ForegroundColor DarkYellow
}

# ------------------------------------------------------------
Write-Section "6. Runtimes – Node, Python"
# ------------------------------------------------------------
Install-WingetPkg -Id "OpenJS.NodeJS.LTS" -Name "Node.js LTS"

Install-WingetPkg -Id "9NQ7512CXL7T" -Name "Python Install Manager (PEP 773)"
py install default

Refresh-Path

# ------------------------------------------------------------
Write-Section "2. Git + GitHub CLI + Forgejo CLI (fj)"
# ------------------------------------------------------------
Install-WingetPkg -Id "Git.Git" -Name "Git"
Install-WingetPkg -Id "GitHub.cli" -Name "GitHub CLI (gh)"

# fj (Forgejo CLI) – pre-built Windows binary from Codeberg/forgejo-contrib
Write-Host "→ fj (Forgejo CLI): downloading Windows binary ..." -ForegroundColor Yellow
try {
    $fjDir = "$env:LOCALAPPDATA\fj"
    New-Item -ItemType Directory -Force -Path $fjDir | Out-Null
    # Using the known forgejo-cli releases pattern (x86_64 Windows)
    $fjRel = Invoke-RestMethod -Uri "https://codeberg.org/api/v1/repos/forgejo-contrib/forgejo-cli/releases/latest" -Headers @{ "User-Agent" = "DevStack" }
    $fjAsset = $fjRel.assets | Where-Object { $_.name -match "windows|win.*x86_64|x86_64.*windows" -or $_.name -match "\.exe$" } | Select-Object -First 1
    if (-not $fjAsset) {
        # fallback: try common naming
        Write-Host "  Looking for binary on releases page..." -ForegroundColor DarkYellow
    }
    if ($fjAsset) {
        $fjPath = "$fjDir\fj.exe"
        Invoke-WebRequest -Uri $fjAsset.browser_download_url -OutFile $fjPath
        # Add to user PATH if not present
        $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
        if ($userPath -notlike "*$fjDir*") {
            [Environment]::SetEnvironmentVariable("Path", "$userPath;$fjDir", "User")
        }
        Write-Host "  ✓ fj installed to $fjDir" -ForegroundColor Green
    } else {
        Write-Host "  ⚠ fj binary not auto-detected. Download from https://codeberg.org/forgejo-contrib/forgejo-cli/releases and place fj.exe in PATH" -ForegroundColor DarkYellow
        Write-Host "    Alternative: cargo install --locked forgejo-cli (requires Rust)" -ForegroundColor DarkYellow
    }
} catch {
    Write-Host "  ⚠ fj install skipped: $_" -ForegroundColor DarkYellow
}

# ------------------------------------------------------------
Write-Section "3. Podman + Podman Desktop"
# ------------------------------------------------------------
Install-WingetPkg -Id "RedHat.Podman" -Name "Podman"
Install-WingetPkg -Id "RedHat.Podman-Desktop" -Name "Podman Desktop"

# ------------------------------------------------------------
Write-Section "4. Agent / AI CLIs – Copilot, Cline, OpenCode, Open WebUI"
# ------------------------------------------------------------
# GitHub Copilot CLI (requires gh + authentication later)
Write-Host "→ GitHub Copilot CLI (via gh extension) ..." -ForegroundColor Yellow
try {
    gh extension install github/gh-copilot 2>$null
    Write-Host "  ✓ gh-copilot extension installed (run 'gh copilot' after 'gh auth login')" -ForegroundColor Green
} catch {
    Write-Host "  ⚠ Install GitHub CLI first, then: gh extension install github/gh-copilot" -ForegroundColor DarkYellow
}

Write-Host "→ Cline CLI (npm) ..." -ForegroundColor Yellow
try {
    npm install -g cline
    Write-Host "  ✓ Cline CLI installed (cline auth / cline)" -ForegroundColor Green
} catch {
    Write-Host "  ⚠ Cline CLI failed – ensure Node is on PATH and retry: npm i -g cline" -ForegroundColor DarkYellow
}

Write-Host "→ OpenCode CLI (npm) ..." -ForegroundColor Yellow
try {
    npm install -g @opencode/cli
    Write-Host "  ✓ OpenCode CLI installed" -ForegroundColor Green
} catch {
    Write-Host "  ⚠ OpenCode CLI failed. Alternatives: scoop install opencode or download from https://opencode.ai/download" -ForegroundColor DarkYellow
}

# Open WebUI – typically run via container (Podman) or pip; we prepare both
Write-Host "→ Open WebUI: preparing container-friendly install notes + optional pip ..." -ForegroundColor Yellow
Write-Host "  Recommended (after Podman is running):" -ForegroundColor Cyan
Write-Host "    podman run -d -p 3000:8080 -v open-webui:/app/backend/data --name open-webui --restart always ghcr.io/open-webui/open-webui:main" -ForegroundColor White
Write-Host "  Or pip (Python required): pip install open-webui" -ForegroundColor White

# ------------------------------------------------------------
Write-Section "5. Databases – SQLite, PostgreSQL, DuckDB"
# ------------------------------------------------------------
# SQLite is usually already present or comes with many tools; install CLI if available
Install-WingetPkg -Id "SQLite.SQLite" -Name "SQLite"   # may vary; fallback below
Write-Host "→ DuckDB CLI ..." -ForegroundColor Yellow
try {
    # DuckDB has winget in many cases
    winget install -e --id DuckDB.cli --accept-package-agreements --accept-source-agreements --disable-interactivity 2>$null
    if ($LASTEXITCODE -ne 0) {
        # manual fallback
        $duckUrl = "https://github.com/duckdb/duckdb/releases/latest/download/duckdb_cli-windows-amd64.zip"
        $duckZip = "$env:TEMP\duckdb.zip"
        $duckDir = "$env:LOCALAPPDATA\duckdb"
        Invoke-WebRequest -Uri $duckUrl -OutFile $duckZip
        Expand-Archive -Path $duckZip -DestinationPath $duckDir -Force
        $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
        if ($userPath -notlike "*$duckDir*") {
            [Environment]::SetEnvironmentVariable("Path", "$userPath;$duckDir", "User")
        }
        Write-Host "  ✓ DuckDB CLI extracted to $duckDir" -ForegroundColor Green
    }
} catch {
    Write-Host "  ⚠ DuckDB: download from https://duckdb.org/docs/installation/" -ForegroundColor DarkYellow
}

Install-WingetPkg -Id "PostgreSQL.PostgreSQL" -Name "PostgreSQL"   # installs server + tools; adjust version if prompted

# ------------------------------------------------------------
Write-Section "7. Java ecosystem – JDK, Maven, Tomcat + environment variables"
# ------------------------------------------------------------
Write-Host "`n=== Java toolchain (JDK 25 LTS + Maven + Tomcat) ===" -ForegroundColor Yellow

# Install current LTS JDK (Eclipse Temurin 25)
Install-WingetPkg -Id "EclipseAdoptium.Temurin.25.JDK" -Name "Eclipse Temurin JDK 25 (LTS)"

# Detect installed JDK path (Temurin default location)
$jdkRoot = Get-ChildItem "C:\Program Files\Eclipse Adoptium" -Directory -Filter "jdk-25*" -ErrorAction SilentlyContinue |
           Sort-Object Name -Descending |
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
    Write-Warning "Could not auto-detect JDK installation path. Please set JAVA_HOME manually after install."
}

# Maven – download latest binary distribution (winget support is limited/unreliable)
$mavenVersion = "3.9.9"   # update as needed; check https://maven.apache.org/download.cgi
$mavenZip = "$env:TEMP\apache-maven-$mavenVersion-bin.zip"
$mavenRoot = "C:\Tools\apache-maven-$mavenVersion"

if (-not (Test-Path "$mavenRoot\bin\mvn.cmd")) {
    Write-Host "Downloading Apache Maven $mavenVersion ..." -ForegroundColor Cyan
    Invoke-WebRequest -Uri "https://dlcdn.apache.org/maven/maven-3/$mavenVersion/binaries/apache-maven-$mavenVersion-bin.zip" `
                      -OutFile $mavenZip -UseBasicParsing
    New-Item -ItemType Directory -Path "C:\Tools" -Force | Out-Null
    Expand-Archive -Path $mavenZip -DestinationPath "C:\Tools" -Force
    Remove-Item $mavenZip -Force
}

if (Test-Path "$mavenRoot\bin\mvn.cmd") {
    Set-PermanentEnv -Name "MAVEN_HOME" -Value $mavenRoot -Scope Machine
    Add-ToPath -Dir "$mavenRoot\bin" -Scope Machine
    Write-Host "Maven installed at $mavenRoot" -ForegroundColor Green
}

# Tomcat – download current stable (11.x recommended for modern Jakarta EE)
$tomcatVersion = "11.0.30"   # update as needed; check https://tomcat.apache.org/
$tomcatZip = "$env:TEMP\apache-tomcat-$tomcatVersion-windows-x64.zip"
$tomcatRoot = "C:\Tools\apache-tomcat-$tomcatVersion"

if (-not (Test-Path "$tomcatRoot\bin\catalina.bat")) {
    Write-Host "Downloading Apache Tomcat $tomcatVersion ..." -ForegroundColor Cyan
    Invoke-WebRequest -Uri "https://dlcdn.apache.org/tomcat/tomcat-11/v$tomcatVersion/bin/apache-tomcat-$tomcatVersion-windows-x64.zip" `
                      -OutFile $tomcatZip -UseBasicParsing
    New-Item -ItemType Directory -Path "C:\Tools" -Force | Out-Null
    Expand-Archive -Path $tomcatZip -DestinationPath "C:\Tools" -Force
    Remove-Item $tomcatZip -Force
}

if (Test-Path "$tomcatRoot\bin\catalina.bat") {
    Set-PermanentEnv -Name "CATALINA_HOME" -Value $tomcatRoot -Scope Machine
    # Optional: also set CATALINA_BASE if you want a separate instance later
    Add-ToPath -Dir "$tomcatRoot\bin" -Scope Machine
    Write-Host "Tomcat installed at $tomcatRoot (CATALINA_HOME set)" -ForegroundColor Green
}

Refresh-Path

# Quick verification (will show in current session)
Write-Host "`nVerification:" -ForegroundColor Cyan
Write-Host "JAVA_HOME   = $env:JAVA_HOME"
Write-Host "CATALINA_HOME = $env:CATALINA_HOME"
Write-Host "MAVEN_HOME  = $env:MAVEN_HOME"
java -version 2>&1 | Select-Object -First 1
mvn -version 2>&1 | Select-Object -First 3
Write-Host "Tomcat catalina.bat present: $(Test-Path "$env:CATALINA_HOME\bin\catalina.bat")"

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
# k9s
winget install -e --id derailed.k9s --accept-package-agreements --accept-source-agreements --disable-interactivity 2>$null
if ($LASTEXITCODE -ne 0) {
    winget install k9s --accept-package-agreements --accept-source-agreements --disable-interactivity
}

# ------------------------------------------------------------
Write-Section "10. Traefik (binary)"
# ------------------------------------------------------------
Write-Host "→ Traefik: downloading latest Windows binary ..." -ForegroundColor Yellow
try {
    $trRel = Invoke-RestMethod -Uri "https://api.github.com/repos/traefik/traefik/releases/latest" -Headers @{ "User-Agent" = "DevStack" }
    $trAsset = $trRel.assets | Where-Object { $_.name -match "windows_amd64\.zip" } | Select-Object -First 1
    if ($trAsset) {
        $trZip = "$env:TEMP\traefik.zip"
        $trDir = "$env:LOCALAPPDATA\traefik"
        Invoke-WebRequest -Uri $trAsset.browser_download_url -OutFile $trZip
        New-Item -ItemType Directory -Force -Path $trDir | Out-Null
        Expand-Archive -Path $trZip -DestinationPath $trDir -Force
        $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
        if ($userPath -notlike "*$trDir*") {
            [Environment]::SetEnvironmentVariable("Path", "$userPath;$trDir", "User")
        }
        Write-Host "  ✓ Traefik placed in $trDir" -ForegroundColor Green
    }
} catch {
    Write-Host "  ⚠ Traefik: https://github.com/traefik/traefik/releases" -ForegroundColor DarkYellow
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

# Optional native installs via winget if available
winget install -e --id GrafanaLabs.Grafana --accept-package-agreements --accept-source-agreements --disable-interactivity 2>$null
# Prometheus rarely has a clean winget package; prefer container or manual zip from https://prometheus.io/download/

# ------------------------------------------------------------
Write-Section "12. WSL"
# ------------------------------------------------------------
Write-Host "→ Enabling WSL + installing default Ubuntu distro ..." -ForegroundColor Yellow
try {
    wsl --install --no-distribution 2>$null   # enable features
    wsl --install -d Ubuntu                    # or Ubuntu-24.04 etc.
    Write-Host "  ✓ WSL install initiated (reboot may be required)" -ForegroundColor Green
} catch {
    Write-Host "  ⚠ Run manually: wsl --install" -ForegroundColor DarkYellow
    Write-Host "    Then: wsl --install -d Ubuntu" -ForegroundColor DarkYellow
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
   - gh extension install github/gh-copilot   (if not done)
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