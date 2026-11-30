param([switch]$Restart)

$ErrorActionPreference = 'Stop'

function Write-MirrorFile([string]$Path, [string]$Content, [switch]$CreateOnly) {
  $temp = $Path + '.' + [Guid]::NewGuid().ToString('N') + '.tmp'
  try {
    [IO.File]::WriteAllText($temp, $Content, [Text.UTF8Encoding]::new($false))
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
      try {
        if ([IO.File]::Exists($Path)) {
          if ($CreateOnly) { return }
          [IO.File]::Replace($temp, $Path, [Management.Automation.Language.NullString]::Value)
        } else {
          [IO.File]::Move($temp, $Path)
        }
        return
      } catch [IO.IOException] {
        if ($attempt -eq 2) { throw }
      }
    }
  } finally { [IO.File]::Delete($temp) }
}

$appDir = Split-Path $PSScriptRoot -Parent
$package = Get-Content -LiteralPath (Join-Path $appDir 'package.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$version = [string]$package.version
if ($version -notmatch '^\d+\.\d+\.\d+$') { throw 'Invalid version in package.json.' }
$mirrorStateDir = Join-Path $appDir 'state'
New-Item -ItemType Directory -Path $mirrorStateDir -Force | Out-Null

# Portable synchronization of installation.json and .mcp.json for open-source / moved clones
$installFile = Join-Path $appDir 'installation.json'
$mcpFile = Join-Path $appDir '.mcp.json'
$existingCfg = $null
if (Test-Path -LiteralPath $installFile) {
  try { $existingCfg = Get-Content -LiteralPath $installFile -Raw -Encoding UTF8 | ConvertFrom-Json } catch {}
}

$nodePath = $null
if ($existingCfg -and $existingCfg.nodePath -and (Test-Path -LiteralPath ([string]$existingCfg.nodePath))) {
  $nodePath = [string]$existingCfg.nodePath
} else {
  $nodeCmd = Get-Command 'node.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($nodeCmd) { $nodePath = $nodeCmd.Source }
  if (-not $nodePath) {
    $bundledNode = Join-Path $env:USERPROFILE '.cache\codex-runtimes\codex-primary-runtime\dependencies\node\bin\node.exe'
    if (Test-Path -LiteralPath $bundledNode) { $nodePath = $bundledNode }
  }
}

$codexPath = $null
if ($existingCfg -and $existingCfg.codexPath -and (Test-Path -LiteralPath ([string]$existingCfg.codexPath))) {
  $codexPath = [string]$existingCfg.codexPath
} else {
  $codexCmd = Get-Command 'codex.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($codexCmd) { $codexPath = $codexCmd.Source }
  if (-not $codexPath) {
    $codexCandidates = Get-ChildItem -LiteralPath (Join-Path $env:LOCALAPPDATA 'OpenAI\Codex\bin') -Filter 'codex.exe' -File -Recurse -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
    if ($codexCandidates) { $codexPath = $codexCandidates.FullName }
  }
}

$startupShortcut = Join-Path ([Environment]::GetFolderPath('Startup')) 'GPT Niang Mirror.lnk'
$installedAt = if ($existingCfg -and $existingCfg.installedAt) { [string]$existingCfg.installedAt } else { [DateTime]::UtcNow.ToString('o') }

$expectedCfg = [ordered]@{
  nodePath = $nodePath
  startupShortcut = $startupShortcut
  updateAgent = (Join-Path $env:LOCALAPPDATA 'GPTNiangMirror\update-agent')
  updaterSchema = 1
  version = $version
  marketplaceRoot = $appDir
  installedAt = $installedAt
  codexPath = $codexPath
  dataDir = $mirrorStateDir
  appDir = $appDir
}
Write-MirrorFile $installFile ($expectedCfg | ConvertTo-Json -Depth 5)

$mcpServerObj = [ordered]@{
  mcpServers = [ordered]@{
    'gpt-niang-usage' = [ordered]@{
      args = @((Join-Path $appDir 'runtime\mcp.mjs'))
      command = $nodePath
    }
  }
}
Write-MirrorFile $mcpFile ($mcpServerObj | ConvertTo-Json -Depth 6)

$aniBridgePath = Join-Path $appDir 'runtime\ani-bridge.ps1'
if (Test-Path -LiteralPath $aniBridgePath) {
  . $aniBridgePath
}

function Test-VerifiedMirrorRunning {
  param([string]$StateDir, [string]$ExpectedAppDir)
  $rtFile = Join-Path $StateDir 'runtime.json'
  if (-not (Test-Path -LiteralPath $rtFile)) { return $false }
  try {
    $rt = Get-Content -LiteralPath $rtFile -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $rt -or -not $rt.pid -or -not $rt.processStartedAt) { return $false }
    $targetPid = [int]$rt.pid
    $expectedStart = [DateTime]::Parse([string]$rt.processStartedAt, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
    $cim = Get-CimInstance Win32_Process -Filter "ProcessId=$targetPid" -ErrorAction SilentlyContinue
    if (-not $cim -or ($cim.Name -notmatch '^(powershell|pwsh)(\.exe)?$')) { return $false }
    $cmd = [string]$cim.CommandLine
    if (Get-Command Test-WidgetCommandLineMatch -ErrorAction SilentlyContinue) {
      if (-not (Test-WidgetCommandLineMatch -CommandLine $cmd -AppDir $ExpectedAppDir)) { return $false }
    } else {
      if ($cmd -notmatch '(?i)(?:^|\s)-File\s+(?:"([^"]+)"|([^\s"]+))') { return $false }
      $argPath = if ($Matches[1]) { $Matches[1] } else { $Matches[2] }
      $expectedWidget = [IO.Path]::GetFullPath((Join-Path $ExpectedAppDir 'widget.ps1'))
      if (-not [string]::Equals([IO.Path]::GetFullPath($argPath.Replace('/', '\')), $expectedWidget, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    }
    $osProc = Get-Process -Id $targetPid -ErrorAction Stop
    try {
      if ([Math]::Abs(($osProc.StartTime.ToUniversalTime() - $expectedStart).TotalSeconds) -gt 2.5) { return $false }
    } finally { $osProc.Dispose() }
    return $true
  } catch {
    return $false
  }
}

$alreadyRunning = Test-VerifiedMirrorRunning -StateDir $mirrorStateDir -ExpectedAppDir $appDir
if ($alreadyRunning -and -not $Restart) {
  $nowMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
  Write-MirrorFile (Join-Path $mirrorStateDir 'refresh.flag') ([DateTime]::UtcNow.ToString('o') + ' ' + [Guid]::NewGuid().ToString('N'))
  $req = @{ mode = 'quota'; nonce = [Guid]::NewGuid().ToString('N'); at = $nowMs }
  Write-MirrorFile (Join-Path $mirrorStateDir 'display-request.json') ($req | ConvertTo-Json -Compress)
  return
}

# Verified stop on explicit restart or lingering companion
$script:appDir = $appDir
foreach ($statePath in @($mirrorStateDir, (Join-Path $mirrorStateDir 'companion-state'))) {
  if (Get-Command Stop-VerifiedWidgetProcess -ErrorAction SilentlyContinue) {
    $null = Stop-VerifiedWidgetProcess -StateDir $statePath -WaitMs 2000
  }
}
Start-Sleep -Milliseconds 300
Remove-Item -LiteralPath (Join-Path $mirrorStateDir 'stop.flag') -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath (Join-Path $mirrorStateDir 'supervisor-pause.json') -Force -ErrorAction SilentlyContinue

# Initialize default mirror settings if not yet created
$settingsFile = Join-Path $mirrorStateDir 'settings.json'
if (-not (Test-Path -LiteralPath $settingsFile)) {
  $initSettings = @{
    layoutVersion = 2
    followHost = $false
    desktopTopmost = $true
    desktopLeft = $null
    desktopTop = $null
    scale = 1.0
    bubbleScale = 1.0
    characterId = 'gemini-cat'
    collapsed = $false
    soundOn = $true
    soundVolume = 0.5
    autoSwitchByHost = $true
    alertPinEnabled = $true
    taskCompletionBubble = $true
  }
  Write-MirrorFile $settingsFile ($initSettings | ConvertTo-Json -Depth 6) -CreateOnly
}

$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
$psi.Arguments = "-NoLogo -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$appDir\widget.ps1`" -AppDir `"$appDir`""
$psi.WorkingDirectory = $appDir
$psi.UseShellExecute = $false
$psi.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
$psi.CreateNoWindow = $true
[System.Diagnostics.Process]::Start($psi) | Out-Null
