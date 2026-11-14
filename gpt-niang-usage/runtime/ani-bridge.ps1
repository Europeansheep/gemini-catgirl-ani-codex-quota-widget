# Antigravity (ANI) Dynamic Multi-Model & Dual-Agent Bridge for GPT-Niang-Mirror
# Tracks Antigravity real quota via agy-quota.mjs, monitors transcript completions & activity,
# detects foreground Codex vs Antigravity windows, and provides safe verified process stopping.

if(!('AniNativeBridge' -as [type])){
  Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Diagnostics;
using System.Runtime.InteropServices;

public static class AniNativeBridge {
  static readonly int Session = CurrentSession();
  static int CurrentSession() { using (var p = Process.GetCurrentProcess()) return p.SessionId; }
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder b, int n);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder b, int n);
  [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);
  [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr hWnd, int id);

  static readonly string[] DeniedHostNames = new[] {
    "chrome", "msedge", "brave", "firefox", "opera", "vivaldi",
    "powershell", "pwsh", "cmd", "conhost", "windowsterminal", "explorer"
  };

  public static bool IsAntigravityProcess(string name, string file) {
    string procName = (name ?? "").Trim();
    string exePath = (file ?? "").Trim();
    foreach (string denied in DeniedHostNames) {
      if (procName.Equals(denied, StringComparison.OrdinalIgnoreCase)) return false;
    }
    if (!procName.Equals("Antigravity", StringComparison.OrdinalIgnoreCase)) return false;
    if (String.IsNullOrEmpty(exePath)) return false;
    return exePath.IndexOf("\\Programs\\Antigravity\\Antigravity.exe", StringComparison.OrdinalIgnoreCase) >= 0 ||
           exePath.IndexOf("\\Program Files\\Antigravity\\Antigravity.exe", StringComparison.OrdinalIgnoreCase) >= 0 ||
           exePath.IndexOf("\\Program Files (x86)\\Antigravity\\Antigravity.exe", StringComparison.OrdinalIgnoreCase) >= 0 ||
           exePath.IndexOf("\\AppData\\Local\\Antigravity\\Antigravity.exe", StringComparison.OrdinalIgnoreCase) >= 0;
  }

  public static string DetectHostKind(IntPtr hwnd) {
    if (hwnd == IntPtr.Zero) return null;
    var cls = new StringBuilder(128);
    GetClassName(hwnd, cls, 128);
    if (cls.ToString() != "Chrome_WidgetWin_1") return null;
    uint pid;
    GetWindowThreadProcessId(hwnd, out pid);
    try {
      using (var p = Process.GetProcessById((int)pid)) {
        if (p.SessionId != Session) return null;
        string name = p.ProcessName ?? "";
        string file = "";
        try { file = p.MainModule.FileName ?? ""; } catch {}
        if (IsAntigravityProcess(name, file)) {
          return "antigravity";
        }
        if ((name.Equals("Codex", StringComparison.OrdinalIgnoreCase) || name.Equals("ChatGPT", StringComparison.OrdinalIgnoreCase)) &&
            (file.IndexOf("\\OpenAI.Codex_", StringComparison.OrdinalIgnoreCase) >= 0 || file.IndexOf("\\OpenAI\\Codex\\", StringComparison.OrdinalIgnoreCase) >= 0)) {
          return "codex";
        }
      }
    } catch {}
    return null;
  }
}
'@
}

function Get-DefaultAgyQuotaGroupNames([string]$OrderMode = 'argon-first') {
  if ($OrderMode -eq 'gemini-first') {
    return @('Gemini Models', 'Gemini 4 Argon', 'Claude and GPT models')
  }
  return @('Gemini 4 Argon', 'Gemini Models', 'Claude and GPT models')
}

function Get-AgyGroupSortWeight($Group, [string]$OrderMode = 'argon-first') {
  if ($null -eq $Group) { return 999 }
  $id = ([string]$Group.id).Trim().ToLowerInvariant()
  $name = ([string]$Group.displayName).Trim()
  $isArgon = ($id -eq 'gemini-4-argon') -or ($name -match '(?i)\bArgon\b')
  $isGemini = ($id -eq 'gemini-models') -or (($name -match '(?i)^Gemini\b') -and -not $isArgon)
  $isClaudeGpt = ($id -eq 'claude-and-gpt-models') -or ($name -match '(?i)\b(Claude|GPT)\b')
  if ($OrderMode -eq 'gemini-first') {
    if ($isGemini) { return 0 }
    if ($isArgon) { return 1 }
    if ($isClaudeGpt) { return 2 }
    return 3
  }
  if ($isArgon) { return 0 }
  if ($isGemini) { return 1 }
  if ($isClaudeGpt) { return 2 }
  return 3
}

function Get-OrderedAgyGroups($Groups, [string]$OrderMode = $script:agyQuotaOrder) {
  $list = @($Groups | Where-Object { $null -ne $_ })
  if ($list.Count -le 1) { return $list }
  $mode = if ($OrderMode -in @('argon-first', 'gemini-first')) { $OrderMode } else { 'argon-first' }
  $indexed = for ($i = 0; $i -lt $list.Count; $i++) {
    [pscustomobject]@{
      weight = Get-AgyGroupSortWeight $list[$i] $mode
      idx = $i
      item = $list[$i]
    }
  }
  return @($indexed | Sort-Object weight, idx | ForEach-Object { $_.item })
}

function Set-AgyQuotaOrder([string]$OrderMode) {
  if ($OrderMode -notin @('argon-first', 'gemini-first')) { return }
  $script:agyQuotaOrder = $OrderMode
  $script:agyQuotaGroups = Get-DefaultAgyQuotaGroupNames $OrderMode
  $script:agyQuotaGroupIndex = 0
  $script:agyModelViewIndex = 0
  if (Get-Command Save-Settings -ErrorAction SilentlyContinue) { Save-Settings }
  if ($script:characterId -eq 'gemini-cat') {
    if (Get-Command Update-Quota -ErrorAction SilentlyContinue) { Update-Quota }
    if (-not $script:collapsed -and $script:bubbleMode -eq 'quota' -and (Get-Command Restart-SceneTtl -ErrorAction SilentlyContinue)) {
      Restart-SceneTtl
    }
  }
}

function Initialize-AniBridgeState($Settings = $null) {
  $script:autoSwitchByHost = if ($null -ne $Settings.autoSwitchByHost) { [bool]$Settings.autoSwitchByHost } else { $true }
  $script:alertPinEnabled = if ($null -ne $Settings.alertPinEnabled) { [bool]$Settings.alertPinEnabled } else { $true }
  $script:alertLeft = if ($null -ne $Settings.alertLeft) { [double]$Settings.alertLeft } else { $null }
  $script:alertTop = if ($null -ne $Settings.alertTop) { [double]$Settings.alertTop } else { $null }
  $script:agyQuotaOrder = if ($Settings -and $Settings.agyQuotaOrder -in @('argon-first', 'gemini-first')) { [string]$Settings.agyQuotaOrder } else { 'argon-first' }
  $script:savedBeforeAlert = $null
  $script:agyStatus = $null
  $script:agyLastScan = 0
  $script:agyModelViewIndex = 0
  $script:agyLastCompletionAt = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
  $script:agyConvoLastStep = @{}
  $script:agyNotifiedSteps = @{}
  $script:agyBaselineDone = $false
  $script:agyBaselineTimeUtc = $null
  $script:agyTranscriptCache = @{}
  $script:agyQuotaGroups = Get-DefaultAgyQuotaGroupNames $script:agyQuotaOrder
  $script:agyQuotaGroupIndex = 0
  $script:agyQuotaCache = $null
  $script:agyQuotaFileStamp = 0
  $script:agyQuotaLastFetchAt = [DateTime]::MinValue
  $script:agyQuotaLastFetchOk = $true
  $script:agyQuotaProc = $null
  $script:agyQuotaSyncAttempted = $false
  $script:companionProcess = $null
}

function Trigger-CompletionNotification([int]$Count = 1, [string]$Source = 'antigravity') {
  if ($Count -le 0) { return }
  if ($script:completionNotificationsEnabled) {
    $script:completionReceived += $Count
    $script:completionPending = $true
    $script:lastCompletionSource = $Source
  }
}

function Get-AntigravityDynamicStatus {
  param(
    [string]$BrainDir = $null,
    [switch]$Force
  )
  $nowUtc = [DateTime]::UtcNow
  $nowMs = [DateTimeOffset]::new($nowUtc).ToUnixTimeMilliseconds()
  if (-not $Force -and $script:agyStatus -and ($nowMs - $script:agyLastScan -lt 800)) {
    return $script:agyStatus
  }
  $script:agyLastScan = $nowMs
  if ($null -eq $script:agyConvoLastStep) { $script:agyConvoLastStep = @{} }
  if ($null -eq $script:agyNotifiedSteps) { $script:agyNotifiedSteps = @{} }
  if ($null -eq $script:agyTranscriptCache) { $script:agyTranscriptCache = @{} }

  $resolvedBrainDir = if ($BrainDir) { $BrainDir } else { Join-Path $env:USERPROFILE '.gemini\antigravity\brain' }
  $fiveHoursAgo = $nowUtc.AddHours(-5)
  $sevenDaysAgo = $nowUtc.AddDays(-7)

  $currentModel = 'Gemini (Auto)'
  $modelStats = @{}
  $total5hTurns = 0
  $total5hSteps = 0
  $total7dTurns = 0
  $newCompletions = 0
  $latestReplyMs = 0
  $latestConvoTime = [DateTime]::MinValue

  if (Test-Path -LiteralPath $resolvedBrainDir) {
    $dirs = Get-ChildItem -LiteralPath $resolvedBrainDir -Directory -ErrorAction SilentlyContinue
    $candidates = New-Object 'System.Collections.Generic.List[object]'
    foreach ($dir in $dirs) {
      $logFile = Join-Path $dir.FullName '.system_generated\logs\transcript.jsonl'
      if (-not [IO.File]::Exists($logFile)) { continue }
      try {
        $logInfo = [IO.FileInfo]::new($logFile)
        if ($logInfo.LastWriteTimeUtc -lt $sevenDaysAgo) { continue }
        $candidates.Add([pscustomobject]@{
          Dir = $dir
          LogFile = $logFile
          LogInfo = $logInfo
          LastWriteTimeUtc = $logInfo.LastWriteTimeUtc
        })
      } catch {}
    }

    foreach ($item in ($candidates | Sort-Object LastWriteTimeUtc -Descending)) {
      $dir = $item.Dir
      $logFile = $item.LogFile
      $logInfo = $item.LogInfo
      try {
        $ticks = $logInfo.LastWriteTimeUtc.Ticks
        $len = $logInfo.Length
        $cached = $script:agyTranscriptCache[$dir.Name]

        if ($cached -and $cached.lastWriteTicks -eq $ticks -and $cached.length -eq $len) {
          $entry = $cached
        } else {
          $lines = [IO.File]::ReadAllLines($logFile, [Text.Encoding]::UTF8)
          $convoModel = 'Gemini (Default)'
          $userTimestamps = New-Object 'System.Collections.Generic.List[DateTime]'
          $plannerTimestamps = New-Object 'System.Collections.Generic.List[DateTime]'
          $completedSteps = New-Object 'System.Collections.Generic.List[object]'
          $lastStepKey = $null
          $lastIsFinalReply = $false
          $lastEndTs = $logInfo.LastWriteTimeUtc
          $nonEmptyIdx = 0

          foreach ($line in $lines) {
            if (-not $line -or -not $line.Trim()) { continue }
            $nonEmptyIdx++
            $obj = $null
            try { $obj = $line | ConvertFrom-Json -ErrorAction Stop } catch { $obj = $null }

            $rowType = if ($null -ne $obj -and $null -ne $obj.type) { [string]$obj.type } else { '' }
            $rowStatus = if ($null -ne $obj -and $null -ne $obj.status) { [string]$obj.status } else { '' }
            $rowStepKey = if ($null -ne $obj -and $null -ne $obj.step_index) { [string]$obj.step_index } else { "$nonEmptyIdx" }

            $ts = $null
            if ($null -ne $obj -and $null -ne $obj.created_at) {
              if ($obj.created_at -is [DateTime]) {
                $ts = $obj.created_at.ToUniversalTime()
              } else {
                try { $ts = [DateTime]::Parse([string]$obj.created_at, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime() } catch {}
              }
            }
            if ($null -eq $ts) { $ts = $logInfo.LastWriteTimeUtc }

            if ($null -ne $obj) {
              if ($rowType -eq 'USER_INPUT') {
                $userTimestamps.Add($ts)
                if ($obj.content -is [string] -and $obj.content -match 'Model Selection` from .*? to ([^.\r\n`"]+)') {
                  $convoModel = $Matches[1].Trim()
                }
              } elseif ($rowType -eq 'PLANNER_RESPONSE') {
                $plannerTimestamps.Add($ts)
              }
            }

            $hasToolCalls = ($null -ne $obj -and $null -ne $obj.tool_calls -and @($obj.tool_calls).Count -gt 0)
            $isRowFinal = ($null -ne $obj) -and ($rowType -eq 'PLANNER_RESPONSE') -and ($rowStatus -eq 'DONE') -and (-not $hasToolCalls)
            if ($isRowFinal) {
              $completedSteps.Add([pscustomobject]@{ stepKey = $rowStepKey; endTs = $ts })
            }

            $lastStepKey = $rowStepKey
            $lastIsFinalReply = $isRowFinal
            $lastEndTs = $ts
          }

          if ($null -eq $lastStepKey) { $lastStepKey = "$($lines.Count)" }

          $entry = @{
            lastWriteTicks = $ticks
            length = $len
            convoModel = $convoModel
            userTimestamps = $userTimestamps
            plannerTimestamps = $plannerTimestamps
            completedSteps = $completedSteps.ToArray()
            stepKey = $lastStepKey
            isFinalReply = [bool]$lastIsFinalReply
            endTs = $lastEndTs
          }
          $script:agyTranscriptCache[$dir.Name] = $entry
        }

        $convoModel = $entry.convoModel
        foreach ($uTs in $entry.userTimestamps) {
          if ($uTs -ge $sevenDaysAgo) {
            if (-not $modelStats.ContainsKey($convoModel)) {
              $modelStats[$convoModel] = @{ name = $convoModel; turns5h = 0; turns7d = 0; steps5h = 0; lastUsed = $uTs }
            }
            $modelStats[$convoModel].turns7d++
            $total7dTurns++
            if ($uTs -ge $fiveHoursAgo) {
              $modelStats[$convoModel].turns5h++
              $total5hTurns++
            }
            if ($uTs -gt $modelStats[$convoModel].lastUsed) {
              $modelStats[$convoModel].lastUsed = $uTs
            }
          }
        }
        foreach ($pTs in $entry.plannerTimestamps) {
          if ($pTs -ge $fiveHoursAgo) {
            $total5hSteps++
            if ($modelStats.ContainsKey($convoModel)) {
              $modelStats[$convoModel].steps5h++
            }
          }
        }

        $stepKey = $entry.stepKey
        $isFinalReply = $entry.isFinalReply
        $doneState = "${stepKey}:done"
        $runningState = "${stepKey}:running"
        $dirCompleted = $entry.completedSteps

        if (-not $script:agyBaselineDone) {
          if ($null -eq $script:agyBaselineTimeUtc) { $script:agyBaselineTimeUtc = $nowUtc }
          foreach ($cs in $dirCompleted) {
            $csId = "$($dir.Name):$($cs.stepKey)"
            $script:agyNotifiedSteps[$csId] = $true
          }
          if ($isFinalReply) {
            $script:agyConvoLastStep[$dir.Name] = $doneState
            $script:agyNotifiedSteps["$($dir.Name):$stepKey"] = $true
          } else {
            $script:agyConvoLastStep[$dir.Name] = $runningState
          }
        } else {
          $prevState = $script:agyConvoLastStep[$dir.Name]
          foreach ($cs in $dirCompleted) {
            $csKey = [string]$cs.stepKey
            $csEndTs = $cs.endTs
            $csId = "$($dir.Name):$csKey"
            $csDoneState = "${csKey}:done"
            if (-not $script:agyNotifiedSteps.ContainsKey($csId)) {
              $isTransition = ($null -ne $prevState -and $prevState -ne $csDoneState)
              $isFreshNew = ($null -eq $prevState -and $csEndTs -ge $script:agyBaselineTimeUtc.AddSeconds(-30))
              $script:agyNotifiedSteps[$csId] = $true
              if ($isTransition -or $isFreshNew) {
                $newCompletions++
                $replyMs = [DateTimeOffset]::new($csEndTs).ToUnixTimeMilliseconds()
                if ($replyMs -gt $latestReplyMs) { $latestReplyMs = $replyMs }
              }
            }
          }
          if ($isFinalReply) {
            $script:agyConvoLastStep[$dir.Name] = $doneState
          } else {
            $script:agyConvoLastStep[$dir.Name] = $runningState
          }
        }

        if ($logInfo.LastWriteTimeUtc -gt $latestConvoTime) {
          $latestConvoTime = $logInfo.LastWriteTimeUtc
          $currentModel = $convoModel
        }
      } catch {}
    }
  }

  if (-not $script:agyBaselineDone -and $null -eq $script:agyBaselineTimeUtc) {
    $script:agyBaselineTimeUtc = $nowUtc
  }
  $script:agyBaselineDone = $true

  $modelsList = @($modelStats.Values | Sort-Object @{Expression={$_.turns5h};Descending=$true}, @{Expression={$_.turns7d};Descending=$true})
  if ($modelsList.Count -eq 0) {
    $modelsList = @(@{ name = $currentModel; turns5h = 0; turns7d = 0; steps5h = 0; lastUsed = $nowUtc })
  }

  if ($newCompletions -gt 0) {
    if ($latestReplyMs -gt $script:agyLastCompletionAt) {
      $script:agyLastCompletionAt = $latestReplyMs
    }
    if (Get-Command Trigger-CompletionNotification -ErrorAction SilentlyContinue) {
      Trigger-CompletionNotification $newCompletions 'antigravity'
    } elseif ($script:completionNotificationsEnabled) {
      $script:completionReceived += $newCompletions
      $script:completionPending = $true
      $script:lastCompletionSource = 'antigravity'
    }
  }

  $result = [pscustomobject]@{
    ok = $true
    observedAt = $nowMs
    currentModel = $currentModel
    selectedModel = $currentModel
    total5hTurns = $total5hTurns
    total5hSteps = $total5hSteps
    total7dTurns = $total7dTurns
    newCompletions = [int]$newCompletions
    latestCompletionAt = [long]$latestReplyMs
    models = $modelsList
  }
  $script:agyStatus = [pscustomobject]@{
    ok = $true
    observedAt = $nowMs
    currentModel = $currentModel
    selectedModel = $currentModel
    total5hTurns = $total5hTurns
    total5hSteps = $total5hSteps
    total7dTurns = $total7dTurns
    newCompletions = 0
    latestCompletionAt = [long]$latestReplyMs
    models = $modelsList
  }
  return $result
}

function Get-AntigravityUsageStats {
  param([string]$BrainDir = $null, [switch]$Force)
  return (Get-AntigravityDynamicStatus -BrainDir $BrainDir -Force:$Force)
}

function Get-AgyStatusPath {
  $baseDir = if ($script:config -and $script:config.dataDir) { [string]$script:config.dataDir } elseif ($script:dataDir) { [string]$script:dataDir } else { Join-Path $script:appDir 'state' }
  return (Join-Path $baseDir 'agy-status.json')
}

function Request-AntigravityQuotaRefresh {
  param(
    [switch]$Force,
    [switch]$Sync
  )
  if ($script:checkOnlyMode) { return $false }
  $scriptPath = Join-Path $script:appDir 'runtime\agy-quota.mjs'
  if (-not (Test-Path -LiteralPath $scriptPath)) { return $false }

  $nodeExe = $null
  if ($script:config -and $script:config.nodePath -and (Test-Path -LiteralPath ([string]$script:config.nodePath))) {
    $nodeExe = [string]$script:config.nodePath
  } else {
    $cmd = Get-Command 'node.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { $nodeExe = $cmd.Source }
  }
  if (-not $nodeExe) { return $false }

  if ($script:agyQuotaProc) {
    try {
      if (-not $script:agyQuotaProc.HasExited) {
        if ($Sync) { $null = $script:agyQuotaProc.WaitForExit(3500) }
        return $true
      }
    } catch {}
    try { $script:agyQuotaProc.Dispose() } catch {}
    $script:agyQuotaProc = $null
  }

  $ttlSec = if ($script:agyQuotaLastFetchOk -eq $false) { 15 } else { 60 }
  if (-not $Force -and $script:agyQuotaLastFetchAt -ne [DateTime]::MinValue) {
    if (([DateTime]::UtcNow - $script:agyQuotaLastFetchAt).TotalSeconds -lt $ttlSec) {
      return $false
    }
  }

  $outPath = Get-AgyStatusPath
  $script:agyQuotaLastFetchAt = [DateTime]::UtcNow
  $psi = New-Object Diagnostics.ProcessStartInfo
  $psi.FileName = $nodeExe
  $psi.Arguments = "`"$scriptPath`" --out `"$outPath`""
  $psi.WorkingDirectory = $script:appDir
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
  try {
    $proc = [Diagnostics.Process]::Start($psi)
    if ($Sync -and $proc) {
      $null = $proc.WaitForExit(3500)
      if ($proc.HasExited) {
        $proc.Dispose()
        $script:agyQuotaProc = $null
        return $true
      }
    }
    $script:agyQuotaProc = $proc
    return $true
  } catch {
    $script:agyQuotaLastFetchOk = $false
    return $false
  }
}

function Get-AntigravityQuotaStatus {
  param(
    [string]$PreferredGroup = $null,
    [string]$StatusFilePath = $null
  )
  $path = if ($StatusFilePath) { $StatusFilePath } else { Get-AgyStatusPath }
  if (-not $StatusFilePath -and -not $script:checkOnlyMode) {
    if (-not (Test-Path -LiteralPath $path) -and -not $script:agyQuotaSyncAttempted) {
      $script:agyQuotaSyncAttempted = $true
      $null = Request-AntigravityQuotaRefresh -Force -Sync
    } else {
      $null = Request-AntigravityQuotaRefresh
    }
  }

  $raw = $null
  if (Test-Path -LiteralPath $path) {
    try {
      $stamp = [IO.File]::GetLastWriteTimeUtc($path).Ticks
      if ($script:agyQuotaCache -and $stamp -eq $script:agyQuotaFileStamp -and -not $StatusFilePath) {
        $raw = $script:agyQuotaCache
      } else {
        $raw = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        if (-not $StatusFilePath) {
          $script:agyQuotaCache = $raw
          $script:agyQuotaFileStamp = $stamp
        }
      }
    } catch { $raw = $null }
  }

  $fallbackNames = Get-DefaultAgyQuotaGroupNames $script:agyQuotaOrder
  if ($null -eq $raw) {
    $script:agyQuotaLastFetchOk = $false
    $idx = [int]$script:agyQuotaGroupIndex % $fallbackNames.Count
    return [pscustomobject]@{
      provider = 'antigravity'
      updatedAt = $null
      observedAt = 0
      ok = $false
      queryOk = $false
      error = '無法取得 Antigravity 額度'
      plan = $null
      planLabel = $null
      groupName = $fallbackNames[$idx]
      description = ''
      windows = @()
      allGroups = @()
    }
  }

  $script:agyQuotaLastFetchOk = [bool]$raw.ok -and [bool]$raw.queryOk
  $groups = @(Get-OrderedAgyGroups @($raw.groups | Where-Object { $null -ne $_ }) $script:agyQuotaOrder)
  if ($groups.Count -eq 0 -or -not ($raw.ok -eq $true -and $raw.queryOk -eq $true)) {
    $idx = [int]$script:agyQuotaGroupIndex % $fallbackNames.Count
    return [pscustomobject]@{
      provider = 'antigravity'
      updatedAt = $raw.updatedAt
      observedAt = if ($raw.observedAt) { [long]$raw.observedAt } else { 0 }
      ok = $false
      queryOk = $false
      error = if ($raw.error) { [string]$raw.error } else { '無法取得 Antigravity 額度' }
      plan = $raw.plan
      planLabel = $raw.planLabel
      groupName = $fallbackNames[$idx]
      description = ''
      windows = @()
      allGroups = @()
    }
  }

  $script:agyQuotaGroups = @($groups | ForEach-Object { [string]$_.displayName })
  $selectedGroup = $null
  if ($PreferredGroup) {
    foreach ($g in $groups) {
      if ([string]::Equals([string]$g.displayName, $PreferredGroup, [StringComparison]::OrdinalIgnoreCase) -or
          [string]::Equals([string]$g.id, $PreferredGroup, [StringComparison]::OrdinalIgnoreCase)) {
        $selectedGroup = $g
        break
      }
    }
  }
  if ($null -eq $selectedGroup) {
    if ($script:agyQuotaGroupIndex -lt 0 -or $script:agyQuotaGroupIndex -ge $groups.Count) {
      $script:agyQuotaGroupIndex = 0
    }
    $selectedGroup = $groups[$script:agyQuotaGroupIndex]
  }

  return [pscustomobject]@{
    provider = 'antigravity'
    updatedAt = $raw.updatedAt
    observedAt = if ($raw.observedAt) { [long]$raw.observedAt } else { [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() }
    ok = $true
    queryOk = $true
    error = $null
    plan = $raw.plan
    planLabel = $raw.planLabel
    groupName = [string]$selectedGroup.displayName
    description = [string]$selectedGroup.description
    windows = @($selectedGroup.windows | Where-Object { $null -ne $_ })
    allGroups = $groups
  }
}

function Test-WidgetCommandLineMatch {
  param(
    [string]$CommandLine,
    [string]$AppDir
  )
  if ([string]::IsNullOrWhiteSpace($CommandLine)) { return $false }
  if ($CommandLine -match '(?i)(?:^|\s)-(?:c|command|enc|encodedcommand)\b.*-File\b') { return $false }
  if ($CommandLine -notmatch '(?i)(?:^|\s)-File\s+(?:"([^"]+)"|([^\s"]+))') { return $false }
  $scriptArg = if ($Matches[1]) { $Matches[1] } else { $Matches[2] }
  if ([string]::IsNullOrWhiteSpace($scriptArg)) { return $false }
  try {
    $resolvedArg = [IO.Path]::GetFullPath($scriptArg.Replace('/', '\'))
    if ($AppDir) {
      $expectedWidget = [IO.Path]::GetFullPath((Join-Path $AppDir 'widget.ps1'))
      return [string]::Equals($resolvedArg, $expectedWidget, [StringComparison]::OrdinalIgnoreCase)
    }
    return [string]::Equals([IO.Path]::GetFileName($resolvedArg), 'widget.ps1', [StringComparison]::OrdinalIgnoreCase)
  } catch {
    return $false
  }
}

function Stop-VerifiedWidgetProcess {
  param(
    [string]$StateDir,
    [int]$WaitMs = 2000
  )
  if (-not $StateDir -or -not (Test-Path -LiteralPath $StateDir)) { return $false }
  $rtFile = Join-Path $StateDir 'runtime.json'
  if (-not (Test-Path -LiteralPath $rtFile)) { return $false }
  $rt = $null
  try { $rt = Get-Content -LiteralPath $rtFile -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return $false }
  if (-not $rt -or -not $rt.pid -or -not $rt.processStartedAt) { return $false }
  $targetPid = [int]$rt.pid
  if ($targetPid -le 0 -or $targetPid -eq $PID) { return $false }

  $verified = $false
  $expectedStart = $null
  try {
    $expectedStart = [DateTime]::Parse([string]$rt.processStartedAt, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
    $cimProc = Get-CimInstance Win32_Process -Filter "ProcessId=$targetPid" -ErrorAction SilentlyContinue
    if ($cimProc -and ($cimProc.Name -match '^(powershell|pwsh)(\.exe)?$')) {
      $cmd = [string]$cimProc.CommandLine
      if (Test-WidgetCommandLineMatch -CommandLine $cmd -AppDir $script:appDir) {
        $osProc = Get-Process -Id $targetPid -ErrorAction Stop
        try {
          $actualStart = $osProc.StartTime.ToUniversalTime()
          if ([Math]::Abs(($actualStart - $expectedStart).TotalSeconds) -le 2.5) {
            $verified = $true
          }
        } finally { $osProc.Dispose() }
      }
    }
  } catch { $verified = $false }

  if (-not $verified) { return $false }

  $stopFlag = Join-Path $StateDir 'stop.flag'
  try { [IO.File]::WriteAllText($stopFlag, [DateTime]::UtcNow.ToString('o'), [Text.UTF8Encoding]::new($false)) } catch {}

  $deadline = [DateTime]::UtcNow.AddMilliseconds($WaitMs)
  while ([DateTime]::UtcNow -lt $deadline) {
    if (-not (Get-Process -Id $targetPid -ErrorAction SilentlyContinue)) {
      return $true
    }
    Start-Sleep -Milliseconds 100
  }

  $recheckProc = Get-Process -Id $targetPid -ErrorAction SilentlyContinue
  if ($recheckProc) {
    try {
      $recheckStart = $recheckProc.StartTime.ToUniversalTime()
      if ([Math]::Abs(($recheckStart - $expectedStart).TotalSeconds) -le 2.5) {
        Stop-Process -Id $targetPid -Force -ErrorAction SilentlyContinue
        return $true
      }
      return $false
    } catch {
      return $false
    } finally {
      $recheckProc.Dispose()
    }
  }
  return $true
}

function Switch-PartnerCharacter([string]$TargetId = $null) {
  if (!$TargetId) {
    $TargetId = if ($script:characterId -eq 'gemini-cat') { 'gpt-dragon' } else { 'gemini-cat' }
  }
  if ($script:characterId -ne $TargetId) {
    try { $null = Set-WidgetCharacter $TargetId } catch {}
  }
  if ($TargetId -eq 'gemini-cat') {
    $script:agyQuotaGroupIndex = 0
    $script:agyModelViewIndex = 0
  }
  Update-Quota
  if (!$script:collapsed -and $script:bubbleMode -eq 'quota') {
    Restart-SceneTtl
  } else {
    Show-Quota
  }
}

function Cycle-AgyModelView {
  param([switch]$ForceRefresh)
  $count = if ($script:status -and $script:status.provider -eq 'antigravity' -and $script:status.allGroups -and @($script:status.allGroups).Count -gt 0) {
    @($script:status.allGroups).Count
  } else {
    [Math]::Max(1, @($script:agyQuotaGroups).Count)
  }
  $script:agyQuotaGroupIndex = ($script:agyQuotaGroupIndex + 1) % $count
  $script:agyModelViewIndex = $script:agyQuotaGroupIndex
  if ($ForceRefresh) {
    $null = Request-AntigravityQuotaRefresh -Force
  }
  Update-Quota
  Restart-SceneTtl
  if ($script:status -and $script:status.groupName) {
    return [string]$script:status.groupName
  }
  return [string]$script:agyQuotaGroups[$script:agyQuotaGroupIndex % $script:agyQuotaGroups.Count]
}

function Invoke-CatgirlCharacterTap {
  if ($script:bubbleMode -ne 'quota') {
    $script:agyQuotaGroupIndex = 0
    $script:agyModelViewIndex = 0
    Update-Quota
    Switch-Scene 'quota'
    return
  }
  $count = if ($script:status -and $script:status.provider -eq 'antigravity' -and $script:status.allGroups -and @($script:status.allGroups).Count -gt 0) {
    @($script:status.allGroups).Count
  } else {
    [Math]::Max(1, @($script:agyQuotaGroups).Count)
  }
  if (($script:agyQuotaGroupIndex + 1) -lt $count) {
    $script:agyQuotaGroupIndex = $script:agyQuotaGroupIndex + 1
    $script:agyModelViewIndex = $script:agyQuotaGroupIndex
    Update-Quota
    Restart-SceneTtl
  } else {
    Switch-Scene 'quote'
  }
}

function Toggle-DualCompanionWindow {
  $companionDir = Join-Path $script:config.dataDir 'companion-state'
  if ($script:companionProcess -and !$script:companionProcess.HasExited) {
    $stopped = Stop-VerifiedWidgetProcess -StateDir $companionDir -WaitMs 1200
    if (-not $stopped) {
      try { $script:companionProcess.Kill() } catch {}
    }
    $script:companionProcess = $null
    return
  }
  $otherId = if ($script:characterId -eq 'gemini-cat') { 'gpt-dragon' } else { 'gemini-cat' }
  $null = New-Item -ItemType Directory -Path $companionDir -Force
  $null = Stop-VerifiedWidgetProcess -StateDir $companionDir -WaitMs 1000
  Remove-Item -LiteralPath (Join-Path $companionDir 'stop.flag') -Force -ErrorAction SilentlyContinue
  $companionSettingsPath = Join-Path $companionDir 'settings.json'
  $rect = New-Object GptWidgetNative+Rect
  $hasRect = [GptWidgetNative]::GetWindowRect($script:widgetHandle, [ref]$rect)
  $baseLeft = if ($hasRect) { $rect.Left } elseif ($null -ne $script:desktopLeft) { [int]$script:desktopLeft } else { 900 }
  $baseTop = if ($hasRect) { $rect.Top } elseif ($null -ne $script:desktopTop) { [int]$script:desktopTop } else { 500 }
  $leftPos = [Math]::Max(20, $baseLeft - 320)
  $topPos = $baseTop
  $compSettings = @{
    layoutVersion = 2
    followHost = $false
    desktopTopmost = $script:desktopTopmost
    desktopLeft = $leftPos
    desktopTop = $topPos
    side = 'right'
    collapsed = $false
    bubbleMode = 'quota'
    scale = $script:scale
    bubbleScale = $script:bubbleScale
    characterId = $otherId
    autoSwitchByHost = $false
    agyQuotaOrder = $script:agyQuotaOrder
    soundOn = $script:soundOn
    soundVolume = $script:soundVolume
  }
  [IO.File]::WriteAllText($companionSettingsPath, ($compSettings | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
  $psi = New-Object Diagnostics.ProcessStartInfo
  $psi.FileName = 'powershell.exe'
  $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$($script:appDir)\widget.ps1`" -AppDir `"$($script:appDir)`" -CompanionMode"
  $psi.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
  $psi.CreateNoWindow = $true
  $script:companionProcess = [Diagnostics.Process]::Start($psi)
}

function Set-CurrentPositionAsAlertPin {
  $rect = New-Object GptWidgetNative+Rect
  if ([GptWidgetNative]::GetWindowRect($script:widgetHandle, [ref]$rect)) {
    $script:alertLeft = [double]$rect.Left
    $script:alertTop = [double]$rect.Top
    Save-Settings
  }
}

function Enter-PinnedAlertPosition {
  if (!$script:alertPinEnabled -or $script:savedBeforeAlert) { return }
  $rect = New-Object GptWidgetNative+Rect
  if ([GptWidgetNative]::GetWindowRect($script:widgetHandle, [ref]$rect)) {
    $script:savedBeforeAlert = @{
      left = $rect.Left
      top = $rect.Top
      desktopLeft = $script:desktopLeft
      desktopTop = $script:desktopTop
      followHost = $script:followHost
      topmost = $script:window.Topmost
    }
  }
  $screen = [Windows.Forms.Screen]::FromHandle($script:widgetHandle).WorkingArea
  $dpi = Get-WidgetPlacementDpi
  $w = [int]($script:designWidth * $script:displayScale * $dpi)
  $h = [int]($script:designHeight * $script:displayScale * $dpi)
  $targetX = if ($null -ne $script:alertLeft) { [int]$script:alertLeft } else { [int]($screen.Right - $w - 36) }
  $targetY = if ($null -ne $script:alertTop) { [int]$script:alertTop } else { [int]($screen.Bottom - $h - 36) }
  $script:followHost = $false
  $script:desktopLeft = $targetX
  $script:desktopTop = $targetY
  $script:window.Topmost = $true
  [GptWidgetNative]::SetWindowPos($script:widgetHandle, [IntPtr](-1), $targetX, $targetY, 0, 0, 0x0015) | Out-Null
}

function Exit-PinnedAlertPosition {
  if (!$script:savedBeforeAlert) { return }
  $prev = $script:savedBeforeAlert
  $script:savedBeforeAlert = $null
  $script:followHost = $prev.followHost
  $script:desktopLeft = $prev.desktopLeft
  $script:desktopTop = $prev.desktopTop
  $script:window.Topmost = [bool]$script:desktopTopmost
  $band = if ($script:desktopTopmost) { [IntPtr](-1) } else { [IntPtr](-2) }
  [GptWidgetNative]::SetWindowPos($script:widgetHandle, $band, [int]$prev.left, [int]$prev.top, 0, 0, 0x0015) | Out-Null
  $script:lastPosition = $null
}
