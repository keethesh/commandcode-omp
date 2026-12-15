# Windows installer for all three Command Code pieces for omp:
#   1. local commandcode-proxy (git clone + Windows service via WinSW)
#   2. command-code provider/login extension
#   3. commandcode-usage extension
# Both extensions ship as one omp plugin (this repo).
#
# Run:
#   powershell -NoProfile -ExecutionPolicy Bypass -Command "irm https://raw.githubusercontent.com/keethesh/commandcode-omp/main/install.ps1 | iex"
$ErrorActionPreference = "Stop"
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  Write-Host "Administrator rights are required to install the Windows service. Requesting elevation..."
  $cmd = if ($PSCommandPath) { "& '$PSCommandPath'" } else { "irm https://raw.githubusercontent.com/keethesh/commandcode-omp/main/install.ps1 | iex" }
  try {
    Start-Process powershell.exe -Verb RunAs -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-NoExit", "-Command", $cmd)
  } catch {
    throw "Run this from an elevated PowerShell (Run as Administrator)."
  }
  exit
}

$ProxyRepo = if ($env:COMMANDCODE_PROXY_REPO) { $env:COMMANDCODE_PROXY_REPO } else { "https://github.com/keethesh/commandcode-proxy.git" }
$PluginRepo = if ($env:COMMANDCODE_OMP_REPO) { $env:COMMANDCODE_OMP_REPO } else { "github:keethesh/commandcode-omp" }
$ProxyDir = if ($env:COMMANDCODE_PROXY_DIR) { $env:COMMANDCODE_PROXY_DIR } else { Join-Path $HOME "commandcode-proxy" }
$AgentDir = if ($env:PI_CODING_AGENT_DIR) { $env:PI_CODING_AGENT_DIR } else { Join-Path $HOME ".omp\agent" }

function Refresh-Path {
  $machine = [Environment]::GetEnvironmentVariable("Path", "Machine")
  $user = [Environment]::GetEnvironmentVariable("Path", "User")
  $env:Path = "$machine;$user"
}

function Find-Exe([string]$name, [string[]]$candidates) {
  $cmd = Get-Command $name -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }
  foreach ($c in $candidates) {
    if (Test-Path -LiteralPath $c) { return $c }
  }
  return $null
}

function Run-Checked([string]$file, [string[]]$arguments) {
  & $file @arguments
  if ($LASTEXITCODE -ne 0) { throw "Command failed ($LASTEXITCODE): $file $($arguments -join ' ')" }
}

Write-Host "==> Ensuring tools (git, bun, omp)"

if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
  if (Get-Command winget -ErrorAction SilentlyContinue) {
    Write-Host "    installing git via winget"
    try {
      & winget install --id Git.Git -e --source winget --accept-package-agreements --accept-source-agreements --silent | Out-Null
      Refresh-Path
    } catch {}
  }
  if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
    Write-Host "    installing Git for Windows from GitHub release"
    $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/git-for-windows/git/releases/latest" -Headers @{ "User-Agent" = "commandcode-omp-installer" } -UseBasicParsing
    $asset = $rel.assets | Where-Object { $_.name -match '^Git-64-bit-[0-9.]+\.exe$' } | Select-Object -First 1
    if (-not $asset) { throw "git is required (https://git-scm.com/download/win)" }
    $gitInstaller = Join-Path $env:TEMP $asset.name
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $gitInstaller -UseBasicParsing
    $gitProc = Start-Process -FilePath $gitInstaller -ArgumentList @("/VERYSILENT", "/NORESTART", "/NOCANCEL", "/SP-", "/CLOSEAPPLICATIONS") -Wait -PassThru
    if ($gitProc.ExitCode -ne 0) { throw "Git installer failed ($($gitProc.ExitCode))" }
    $gitCmd = "C:\Program Files\Git\cmd"
    if (Test-Path -LiteralPath (Join-Path $gitCmd "git.exe")) { $env:Path = "$gitCmd;$env:Path" }
    Refresh-Path
  }
  if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
    throw "git is required (https://git-scm.com/download/win)"
  }
}

$BunExe = Find-Exe "bun" @("$HOME\.bun\bin\bun.exe")
if (-not $BunExe) {
  Write-Host "    installing bun"
  Invoke-RestMethod https://bun.sh/install.ps1 | Invoke-Expression
  Refresh-Path
  $env:Path = "$HOME\.bun\bin;$env:Path"
  $BunExe = Find-Exe "bun" @("$HOME\.bun\bin\bun.exe")
}
if (-not $BunExe) { throw "bun install failed (https://bun.sh)" }

$OmpExe = Find-Exe "omp" @("$env:LOCALAPPDATA\omp\omp.exe")
if (-not $OmpExe) {
  Write-Host "    installing omp"
  Invoke-RestMethod https://omp.sh/install.ps1 | Invoke-Expression
  $env:Path = "$env:LOCALAPPDATA\omp;$env:Path"
  $OmpExe = Find-Exe "omp" @("$env:LOCALAPPDATA\omp\omp.exe")
}
if (-not $OmpExe) { throw "omp install failed (https://omp.sh)" }

Write-Host "==> 1/3 commandcode-proxy"
if (-not (Test-Path -LiteralPath (Join-Path $ProxyDir ".git"))) {
  $parent = Split-Path -Parent $ProxyDir
  if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
  Run-Checked "git" @("clone", "--depth", "1", $ProxyRepo, $ProxyDir)
} else {
  Write-Host "    already present at $ProxyDir"
}

Push-Location $ProxyDir
try {
  $portOut = & $BunExe -e "const c = await Bun.file('config.json').json().catch(() => ({})); console.log(Number(c.port) || 3050)"
} finally {
  Pop-Location
}
$Port = [int](($portOut | Select-Object -Last 1).Trim())
if ($Port -le 0) { $Port = 3050 }
$ProxyScript = Join-Path $ProxyDir "proxy.mjs"
$ServiceExe = Join-Path $ProxyDir "commandcode-proxy-service.exe"
$ServiceXml = Join-Path $ProxyDir "commandcode-proxy-service.xml"
$AgentDb = Join-Path $AgentDir "agent.db"

# Remove the old logon launcher/shortcut if present.
$startupLnk = Join-Path ([Environment]::GetFolderPath("Startup")) "CommandCodeProxy.lnk"
Remove-Item -LiteralPath $startupLnk -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath (Join-Path $ProxyDir "start-proxy.cmd") -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath (Join-Path $ProxyDir "start-proxy-hidden.vbs") -Force -ErrorAction SilentlyContinue

# Stop an existing proxy listener.
try {
  $listener = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction Stop | Select-Object -First 1
  if ($listener) { Stop-Process -Id $listener.OwningProcess -Force -ErrorAction SilentlyContinue; Start-Sleep -Milliseconds 500 }
} catch {}

if (-not (Test-Path -LiteralPath $ServiceExe)) {
  Write-Host "    downloading WinSW service wrapper"
  Invoke-WebRequest -UseBasicParsing -Uri "https://github.com/winsw/winsw/releases/download/v2.15.0/WinSW-x64.exe" -OutFile $ServiceExe
}

function XmlEsc([string]$s) { return [System.Security.SecurityElement]::Escape($s) }
$xDir = XmlEsc $ProxyDir
$xBun = XmlEsc $BunExe
$xScript = XmlEsc $ProxyScript
$xDb = XmlEsc $AgentDb
$serviceXmlContent = @"
<service>
  <id>CommandCodeProxy</id>
  <name>Command Code Proxy</name>
  <description>Local Command Code proxy for omp</description>
  <executable>$xBun</executable>
  <arguments>"$xScript"</arguments>
  <workingdirectory>$xDir</workingdirectory>
  <env name="CC_KEY_POOL_DB" value="$xDb"/>
  <logpath>$xDir</logpath>
  <log mode="append"/>
  <onfailure action="restart" delay="5 sec"/>
  <startmode>Automatic</startmode>
  <autostart>true</autostart>
</service>
"@
Set-Content -LiteralPath $ServiceXml -Value $serviceXmlContent -Encoding UTF8

# Reinstall the service so the XML config is reloaded.
if (Get-Service -Name "CommandCodeProxy" -ErrorAction SilentlyContinue) {
  & $ServiceExe stop 2>$null | Out-Null
  Start-Sleep -Milliseconds 1500
  & $ServiceExe uninstall 2>$null | Out-Null
  Start-Sleep -Milliseconds 500
}
Run-Checked $ServiceExe @("install")
Run-Checked $ServiceExe @("start")
& sc.exe config CommandCodeProxy start= auto | Out-Null
& sc.exe failure CommandCodeProxy reset= 86400 actions= restart/5000/restart/5000/restart/5000 | Out-Null

$healthy = $false
for ($i = 0; $i -lt 40; $i++) {
  try {
    $r = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$Port/health" -TimeoutSec 1
    if ($r.StatusCode -eq 200) { $healthy = $true; break }
  } catch {}
  Start-Sleep -Milliseconds 500
}
if (-not $healthy) { throw "proxy service did not become healthy on port $Port" }
Write-Host "    CommandCodeProxy service running and healthy on 127.0.0.1:$Port"

Write-Host "==> 2/3 omp plugin (provider + usage extensions)"
$localScriptDir = ""
if ($PSScriptRoot -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot "package.json")) -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot "extensions"))) {
  $localScriptDir = $PSScriptRoot
}
if ($localScriptDir) {
  Run-Checked $OmpExe @("plugin", "link", $localScriptDir)
} else {
  Run-Checked $OmpExe @("plugin", "install", $PluginRepo)
}

# Ensure models.yml declares command-code discovery; the runtime extension supplies
# login/baseUrl, but this YAML block is what makes the provider's models discoverable.
$ModelsYml = Join-Path $AgentDir "models.yml"
$modelsBlock = @(
  "providers:",
  "  command-code:",
  "    baseUrl: http://127.0.0.1:$Port/v1",
  "    api: openai-completions",
  "    auth: oauth",
  "    discovery:",
  "      type: openai-models-list"
)
if (-not (Test-Path -LiteralPath $ModelsYml)) {
  if (-not (Test-Path -LiteralPath $AgentDir)) { New-Item -ItemType Directory -Force -Path $AgentDir | Out-Null }
  Set-Content -LiteralPath $ModelsYml -Value $modelsBlock -Encoding ASCII
} else {
  $modelLines = Get-Content -LiteralPath $ModelsYml
  $hasProvider = $false
  foreach ($ml in $modelLines) { if ($ml -match '^\s{2}command-code:\s*$') { $hasProvider = $true; break } }
  if (-not $hasProvider) {
    $inserted = $false
    $newModelLines = New-Object 'System.Collections.Generic.List[string]'
    foreach ($ml in $modelLines) {
      [void]$newModelLines.Add($ml)
      if (-not $inserted -and $ml -match '^providers:\s*$') {
        foreach ($b in @($modelsBlock | Select-Object -Skip 1)) { [void]$newModelLines.Add($b) }
        $inserted = $true
      }
    }
    if (-not $inserted) {
      [void]$newModelLines.Add("providers:")
      foreach ($b in @($modelsBlock | Select-Object -Skip 1)) { [void]$newModelLines.Add($b) }
    }
    Copy-Item -LiteralPath $ModelsYml -Destination "$ModelsYml.bak-commandcode" -Force
    Set-Content -LiteralPath $ModelsYml -Value $newModelLines -Encoding ASCII
  }
}

# Migrate old loose extension entries/files so they are not registered twice.
$Config = Join-Path $AgentDir "config.yml"
if (Test-Path -LiteralPath $Config) {
  $lines = Get-Content -LiteralPath $Config
  $out = New-Object 'System.Collections.Generic.List[string]'
  $inExt = $false
  $buf = New-Object 'System.Collections.Generic.List[string]'
  $kept = 0
  $changed = $false
  foreach ($line in $lines) {
    if ($line -match '^extensions:\s*$') {
      $inExt = $true; $buf.Clear(); [void]$buf.Add($line); $kept = 0; continue
    }
    if ($inExt -and $line -match '^\s+-\s') {
      if ($line -match '(command-code|commandcode-usage)\.ts\s*$') { $changed = $true; continue }
      [void]$buf.Add($line); $kept++; continue
    }
    if ($inExt) {
      $inExt = $false
      if ($kept -gt 0) { foreach ($b in $buf) { [void]$out.Add($b) } }
      $buf.Clear(); $kept = 0
    }
    [void]$out.Add($line)
  }
  if ($inExt -and $kept -gt 0) { foreach ($b in $buf) { [void]$out.Add($b) } }
  if ($changed) {
    Copy-Item -LiteralPath $Config -Destination "$Config.bak-commandcode" -Force
    Set-Content -LiteralPath $Config -Value $out -Encoding ASCII
  }
}
$legacyProvider = Join-Path $AgentDir "extensions\command-code.ts"
if (Test-Path -LiteralPath $legacyProvider) {
  Move-Item -LiteralPath $legacyProvider -Destination "$legacyProvider.bak-commandcode" -Force
}
$legacyUsage = Join-Path $HOME ".omp\extensions\commandcode-usage.ts"
if (Test-Path -LiteralPath $legacyUsage) {
  Move-Item -LiteralPath $legacyUsage -Destination "$legacyUsage.bak-commandcode" -Force
}

Write-Host "==> 3/3 done"
Write-Host "Restart omp, then: /login command-code (one key per account) and omp models refresh"
