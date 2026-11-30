# Antigravity (ANI) Dynamic Multi-Model & Dual-Agent Bridge for GPT-Niang-Mirror
# Tracks Antigravity real quota via agy-quota.mjs, monitors transcript completions & activity,
# detects foreground Codex vs Antigravity windows, and provides safe verified process stopping.

if(!('AniNativeBridge' -as [type])){
  Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Text;
using System.Diagnostics;
using System.Runtime.InteropServices;

public static class AniNativeBridge {
  static readonly int Session = CurrentSession();
  static int CurrentSession() { using (var p = Process.GetCurrentProcess()) return p.SessionId; }
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint flags);
  [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint command);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder b, int n);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder b, int n);
  [DllImport("user32.dll", EntryPoint="GetWindowLongW")] static extern int GetWindowLong(IntPtr h, int index);
  [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode)] static extern bool QueryFullProcessImageName(IntPtr h, uint flags, StringBuilder path, ref int size);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  public static bool MainWindowStyle(long style, long extended) {
    return (extended & 0x80) == 0 && (extended & 0x08000000) == 0 && (extended & 0x40000) != 0 && (style & 0x10000) != 0;
  }
  public static bool AntigravityMainWindowStyle(long style, long extended) {
    // Antigravity's unowned main window can omit WS_EX_APPWINDOW.
    return (style & 0x40000000) == 0 && (style & 0x10000) != 0 &&
           (extended & 0x80) == 0 && (extended & 0x08000000) == 0;
  }
  [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);
  [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr hWnd, int id);

  static readonly string[] DeniedHostNames = new[] {
    "chrome", "msedge", "brave", "firefox", "opera", "vivaldi",
    "powershell", "pwsh", "cmd", "conhost", "windowsterminal", "explorer"
  };

  public static bool IsAntigravityProcess(string name, string file) {
    string procName = name ?? "";
    string exePath = file ?? "";
    foreach (string denied in DeniedHostNames) {
      if (procName.Equals(denied, StringComparison.OrdinalIgnoreCase)) return false;
    }
    if (!procName.Equals("Antigravity", StringComparison.OrdinalIgnoreCase)) return false;
    if (String.IsNullOrEmpty(exePath)) return false;
    return exePath.EndsWith("\\Programs\\Antigravity\\Antigravity.exe", StringComparison.OrdinalIgnoreCase) ||
           exePath.EndsWith("\\Program Files\\Antigravity\\Antigravity.exe", StringComparison.OrdinalIgnoreCase) ||
           exePath.EndsWith("\\Program Files (x86)\\Antigravity\\Antigravity.exe", StringComparison.OrdinalIgnoreCase) ||
           exePath.EndsWith("\\AppData\\Local\\Antigravity\\Antigravity.exe", StringComparison.OrdinalIgnoreCase);
  }

  static string ProcessImagePath(Process process) {
    // PROCESS_QUERY_LIMITED_INFORMATION avoids requiring access to the module list.
    IntPtr handle = OpenProcess(0x1000, false, process.Id);
    if (handle != IntPtr.Zero) {
      try {
        var path = new StringBuilder(32768);
        int size = path.Capacity;
        if (QueryFullProcessImageName(handle, 0, path, ref size) && size > 0) return path.ToString();
      } finally { CloseHandle(handle); }
    }
    var module = process.MainModule;
    return module == null ? null : module.FileName;
  }

  public static bool IsAntigravity(IntPtr hwnd) {
    return DetectHostKind(hwnd, true) == "antigravity";
  }

  public static string DetectHostKind(IntPtr hwnd) {
    return DetectHostKind(hwnd, false);
  }

  static string DetectHostKind(IntPtr hwnd, bool antigravityOnly) {
    if (hwnd == IntPtr.Zero) return null;
    var cls = new StringBuilder(128);
    GetClassName(hwnd, cls, 128);
    if (cls.ToString() != "Chrome_WidgetWin_1") return null;
    int style = GetWindowLong(hwnd, -16);
    int extended = GetWindowLong(hwnd, -20);
    bool antigravityWindow = AntigravityMainWindowStyle(style, extended) &&
        IsWindowVisible(hwnd) && GetAncestor(hwnd, 2) == hwnd && GetWindow(hwnd, 4) == IntPtr.Zero;
    bool codexWindow = !antigravityOnly && MainWindowStyle(style, extended);
    if (!antigravityWindow && !codexWindow) return null;
    var title = new StringBuilder(256);
    GetWindowText(hwnd, title, title.Capacity);
    if (title.Length == 0) return null;
    uint pid;
    if (GetWindowThreadProcessId(hwnd, out pid) == 0) return null;
    try {
      using (var p = Process.GetProcessById((int)pid)) {
        if (p.SessionId != Session) return null;
        string name = p.ProcessName ?? "";
        if (antigravityWindow && name.Equals("Antigravity", StringComparison.OrdinalIgnoreCase)) {
          return IsAntigravityProcess(name, ProcessImagePath(p)) ? "antigravity" : null;
        }
        if (codexWindow && (name.Equals("Codex", StringComparison.OrdinalIgnoreCase) || name.Equals("ChatGPT", StringComparison.OrdinalIgnoreCase))) {
          string file = ProcessImagePath(p);
          if (file != null && (file.IndexOf("\\OpenAI.Codex_", StringComparison.OrdinalIgnoreCase) >= 0 ||
              file.IndexOf("\\OpenAI\\Codex\\", StringComparison.OrdinalIgnoreCase) >= 0)) return "codex";
        }
      }
    } catch (ArgumentException) {
      // The window's process exited before it could be opened.
    } catch (InvalidOperationException) {
      // The process exited during inspection.
    } catch (Win32Exception) {
      // Identity could not be verified after trying both image path APIs.
    }
    return null;
  }
}
'@
}

function Get-DefaultAgyQuotaGroupNames([string]$OrderMode = $null) {
  return @('Gemini Models', 'Claude and GPT models')
}

function Get-AgyGroupSortWeight($Group, [string]$OrderMode = $null) {
  if ($null -eq $Group) { return 999 }
  $id = ([string]$Group.id).Trim().ToLowerInvariant()
  $name = ([string]$Group.displayName).Trim()
  $isGemini = ($id -eq 'gemini-models') -or ($name -match '(?i)^Gemini\s+Models$')
  $isClaudeGpt = ($id -eq 'claude-and-gpt-models') -or ($name -match '(?i)\b(Claude|GPT)\b')
  if ($isGemini) { return 0 }
  if ($isClaudeGpt) { return 1 }
  if ($name -match '(?i)^Gemini\b') { return 2 }
  return 3
}

function Get-OrderedAgyGroups($Groups, [string]$OrderMode = $null) {
  $list = @($Groups | Where-Object { $null -ne $_ })
  if ($list.Count -le 1) { return $list }
  $indexed = for ($i = 0; $i -lt $list.Count; $i++) {
    [pscustomobject]@{
      weight = Get-AgyGroupSortWeight $list[$i]
      idx = $i
      item = $list[$i]
    }
  }
  return @($indexed | Sort-Object weight, idx | ForEach-Object { $_.item })
}

function Initialize-AniBridgeState($Settings = $null) {
  $script:autoSwitchByHost = if ($null -ne $Settings.autoSwitchByHost) { [bool]$Settings.autoSwitchByHost } else { $true }
  $script:alertPinEnabled = if ($null -ne $Settings.alertPinEnabled) { [bool]$Settings.alertPinEnabled } else { $true }
  $script:alertLeft = if ($null -ne $Settings.alertLeft) { [double]$Settings.alertLeft } else { $null }
  $script:alertTop = if ($null -ne $Settings.alertTop) { [double]$Settings.alertTop } else { $null }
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
  $script:agyQuotaGroups = Get-DefaultAgyQuotaGroupNames
  $script:agyQuotaGroupIndex = 0
  $script:agyQuotaCache = $null
  $script:agyQuotaFileStamp = 0
  $script:agyQuotaLastFetchAt = [DateTime]::MinValue
  $script:agyQuotaLastFetchOk = $true
  $script:agyQuotaProc = $null
  $script:agyQuotaInitialRequested = $false
  $script:agyQuotaForcePending = $false
  $script:companionProcess = $null
}

function Trigger-CompletionNotification([int]$Count = 1, [string]$Source = 'antigravity') {
  if ($Count -le 0 -or !$script:completionNotificationsEnabled) { return }
  if (Get-Command Add-PendingCompletionSource -ErrorAction SilentlyContinue) {
    Add-PendingCompletionSource $Source $Count
  } else {
    $script:completionReceived += $Count
    $script:completionPending = $true
    $script:lastCompletionSource = $Source
  }
}

# A longer file can contain edits anywhere in the parsed prefix. Verify its
# bytes in blocks so only appended rows need UTF-8 decoding and JSON parsing.
function Test-AgyTranscriptPrefix([IO.FileStream]$Stream, $Entry, [long]$End, [switch]$Record) {
  $blockSize = 65536
  if ($Record) {
    $firstBlock = [int][Math]::Floor($Entry.verifiedLength / $blockSize)
    $Entry.blockHashes.RemoveRange($firstBlock, $Entry.blockHashes.Count - $firstBlock)
  } else { $firstBlock = 0 }
  $Stream.Position = [long]$firstBlock * $blockSize
  $buffer = [byte[]]::new($blockSize)
  $sha = [Security.Cryptography.SHA256]::Create()
  try {
    for ($i = $firstBlock; $Stream.Position -lt $End; $i++) {
      $size = [int][Math]::Min([long]$blockSize, $End - $Stream.Position)
      if ($Stream.Read($buffer, 0, $size) -ne $size) { throw 'Transcript changed during read' }
      $hash = [Convert]::ToBase64String($sha.ComputeHash($buffer, 0, $size))
      if ($Record) { $Entry.blockHashes.Add($hash) }
      elseif ($hash -cne $Entry.blockHashes[$i]) { return $false }
    }
    if ($Record) { $Entry.verifiedLength = $End }
    return $true
  } finally { $sha.Dispose() }
}

function Read-AgyTranscript([IO.FileInfo]$LogInfo, $Cached) {
  $stream = [IO.File]::Open($LogInfo.FullName, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
  try {
    $len = $stream.Length
    $append = $cached -and $len -gt $cached.length -and $cached.byteOffset -gt 0 -and
      $cached.path -eq $LogInfo.FullName -and $cached.created -eq $LogInfo.CreationTimeUtc -and
      (Test-AgyTranscriptPrefix $stream $cached $cached.byteOffset)
    if ($append -and $cached.unterminated) {
      $stream.Position = $cached.byteOffset
      $append = $stream.ReadByte() -in @(10, 13)
    }
    if ($append) {
      $entry = $cached
      $offset = $cached.byteOffset
    } else {
      $entry = @{
        path = $LogInfo.FullName; created = $LogInfo.CreationTimeUtc
        convoModel = 'Gemini (Default)'; rowCount = 0
        userTurns = [Collections.Generic.List[object]]::new()
        plannerSteps = [Collections.Generic.List[object]]::new()
        completedSteps = [Collections.Generic.List[object]]::new()
        blockHashes = [Collections.Generic.List[string]]::new(); verifiedLength = 0
        stepKey = '0'; isFinalReply = $false
      }
      $offset = 0
    }
    $stream.Position = $offset
    $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8, ($offset -eq 0), 4096, $true)
    try { $text = $reader.ReadToEnd() } finally { $reader.Dispose() }
    if ($stream.Length -ne $len) { throw 'Transcript grew during read' }
    $lines = [regex]::Split($text, '\r\n|\n|\r')
    $entry.byteOffset = $len
    $entry.unterminated = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
      $line = $lines[$i]
      if (-not $line.Trim()) { continue }
      $obj = $null
      try { $obj = $line | ConvertFrom-Json -ErrorAction Stop } catch {
        if ($i -eq $lines.Count - 1) {
          # Retry the partial row, including an incomplete UTF-8 character.
          $prefixLength = $text.Length - $line.Length
          $entry.byteOffset = $offset + [Text.Encoding]::UTF8.GetByteCount($text.Substring(0, $prefixLength))
          if ($offset -eq 0 -and $len -ge 3) {
            $stream.Position = 0
            if ($stream.ReadByte() -eq 239 -and $stream.ReadByte() -eq 187 -and $stream.ReadByte() -eq 191) { $entry.byteOffset += 3 }
          }
          break
        }
      }
      $entry.rowCount++
      $entry.unterminated = $i -eq $lines.Count - 1
      $rowType = if ($null -ne $obj -and $null -ne $obj.type) { [string]$obj.type } else { '' }
      $rowStatus = if ($null -ne $obj -and $null -ne $obj.status) { [string]$obj.status } else { '' }
      $rowStepKey = if ($null -ne $obj -and $null -ne $obj.step_index) { [string]$obj.step_index } else { [string]$entry.rowCount }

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
          if ($obj.content -is [string] -and $obj.content -match 'Model Selection` from .*? to ([^\r\n`"]+?)(?:\.\s|\.$|$)') {
            $entry.convoModel = $Matches[1].Trim()
          }
          $entry.userTurns.Add(@{ ts = $ts; model = $entry.convoModel })
        } elseif ($rowType -eq 'PLANNER_RESPONSE') {
          if ($obj.model -is [string] -and $obj.model.Trim()) { $entry.convoModel = $obj.model.Trim() }
          $entry.plannerSteps.Add(@{ ts = $ts; model = $entry.convoModel })
        }
      }

      $hasToolCalls = ($null -ne $obj -and $null -ne $obj.tool_calls -and @($obj.tool_calls).Count -gt 0)
      $isRowFinal = ($null -ne $obj) -and ($rowType -eq 'PLANNER_RESPONSE') -and ($rowStatus -eq 'DONE') -and (-not $hasToolCalls)
      if ($isRowFinal) {
        $entry.completedSteps.Add([pscustomobject]@{ stepKey = $rowStepKey; endTs = $ts })
      }

      $entry.stepKey = $rowStepKey
      $entry.isFinalReply = $isRowFinal
    }
    $entry.isSubagent = $entry.userTurns.Count -eq 0
    $entry.length = $len
    $entry.lastWriteTicks = $LogInfo.LastWriteTimeUtc.Ticks
    $null = Test-AgyTranscriptPrefix $stream $entry $entry.byteOffset -Record
    return $entry
  } finally { $stream.Dispose() }
}

function Get-AgyModelStats($Stats, $Row) {
  if (!$Stats.ContainsKey($Row.model)) {
    $Stats[$Row.model] = @{ name = $Row.model; turns5h = 0; turns7d = 0; steps5h = 0; lastUsed = $Row.ts }
  }
  $stat = $Stats[$Row.model]
  if ($Row.ts -gt $stat.lastUsed) { $stat.lastUsed = $Row.ts }
  return $stat
}

function Get-AntigravityDynamicStatus {
  param(
    [string]$BrainDir = $null,
    [switch]$Force
  )
  $nowUtc = [DateTime]::UtcNow
  $nowMs = [DateTimeOffset]::new($nowUtc).ToUnixTimeMilliseconds()
  if (-not $Force -and $script:agyStatus -and ($nowMs - $script:agyLastScan -lt 2500)) {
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

        if ($cached -and $cached.path -eq $logFile -and $cached.lastWriteTicks -eq $ticks -and $cached.length -eq $len) {
          $entry = $cached
        } else {
          $entry = Read-AgyTranscript $logInfo $cached
          $script:agyTranscriptCache[$dir.Name] = $entry
        }

        if ($entry.isSubagent) { continue }
        foreach ($turn in $entry.userTurns) {
          if ($turn.ts -lt $sevenDaysAgo) { continue }
          $stat = Get-AgyModelStats $modelStats $turn
          $stat.turns7d++
          $total7dTurns++
          if ($turn.ts -ge $fiveHoursAgo) {
            $stat.turns5h++
            $total5hTurns++
          }
        }
        foreach ($step in $entry.plannerSteps) {
          if ($step.ts -lt $fiveHoursAgo) { continue }
          $stat = Get-AgyModelStats $modelStats $step
          $stat.steps5h++
          $total5hSteps++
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
          $currentModel = $entry.convoModel
        }
      } catch { $script:agyTranscriptCache.Remove($dir.Name) }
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
    Trigger-CompletionNotification $newCompletions 'antigravity'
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

function Stop-AntigravityQuotaProcess {
  $proc = $script:agyQuotaProc
  $script:agyQuotaProc = $null
  $script:agyQuotaForcePending = $false
  if (!$proc) { return }
  try {
    if (!$proc.HasExited) { $proc.Kill(); $null = $proc.WaitForExit(500) }
  } catch [InvalidOperationException] {
    # The worker exited between HasExited and Kill.
  } finally { $proc.Dispose() }
}

function Request-AntigravityQuotaRefresh {
  param(
    [switch]$Force,
    [switch]$Sync
  )
  if ($script:checkOnlyMode) { return $false }
  if ($script:agyQuotaProc) {
    try {
      if (-not $script:agyQuotaProc.HasExited) {
        if ($Force) { $script:agyQuotaForcePending = $true }
        if ($Sync) { $null = $script:agyQuotaProc.WaitForExit(3500) }
        return $true
      }
    } catch {}
    try { $script:agyQuotaProc.Dispose() } catch {}
    $script:agyQuotaProc = $null
  }

  $outPath = Get-AgyStatusPath
  $ttlSec = if ($script:agyQuotaLastFetchOk -eq $false) { 15 } else { 60 }
  if (-not $Force -and -not $script:agyQuotaForcePending) {
    if ($script:agyQuotaLastFetchAt -ne [DateTime]::MinValue -and
        ([DateTime]::UtcNow - $script:agyQuotaLastFetchAt).TotalSeconds -lt $ttlSec) {
      return $false
    }
    if ([IO.File]::Exists($outPath)) {
      try {
        $lastWrite = [IO.File]::GetLastWriteTimeUtc($outPath)
        $age = ([DateTime]::UtcNow - $lastWrite).TotalSeconds
        if ($age -ge 0 -and $age -lt $ttlSec) {
          $script:agyQuotaLastFetchAt = $lastWrite
          return $false
        }
      } catch {}
    }
  }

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

  $psi = New-Object Diagnostics.ProcessStartInfo
  $psi.FileName = $nodeExe
  $psi.Arguments = "`"$scriptPath`" --out `"$outPath`""
  $psi.WorkingDirectory = $script:appDir
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
  try {
    $proc = [Diagnostics.Process]::Start($psi)
    if (!$proc) { return $false }
    $script:agyQuotaLastFetchAt = [DateTime]::UtcNow
    $script:agyQuotaForcePending = $false
    $script:agyQuotaProc = $proc
    if ($Sync) {
      $null = $proc.WaitForExit(3500)
      if ($proc.HasExited) {
        $proc.Dispose()
        $script:agyQuotaProc = $null
        return $true
      }
    }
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
  $raw = $null
  $exists = Test-Path -LiteralPath $path
  if ($exists) {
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

  $groups = @(Get-OrderedAgyGroups $raw.groups)
  $script:agyQuotaLastFetchOk = $groups.Count -gt 0 -and [bool]$raw.ok -and [bool]$raw.queryOk
  if (-not $StatusFilePath -and -not $script:checkOnlyMode) {
    if (!$exists -and !$script:agyQuotaInitialRequested) {
      $script:agyQuotaInitialRequested = Request-AntigravityQuotaRefresh -Force
    } else {
      $null = Request-AntigravityQuotaRefresh
    }
  }
  $fallbackNames = Get-DefaultAgyQuotaGroupNames
  if ($null -eq $raw) {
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

  if ($groups.Count -eq 0 -or $raw.ok -ne $true) {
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
    queryOk = [bool]$raw.queryOk
    error = $raw.error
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
  # Match complete arguments so quoted command text cannot impersonate -File.
  $argv = [string[]]@([regex]::Matches($CommandLine, '(?:"[^"]*"|[^\s"]+)+') | ForEach-Object { $_.Value.Trim('"').ToLowerInvariant() })
  foreach ($arg in $argv) {
    if ($arg.StartsWith('-') -and ('-command'.StartsWith($arg) -or '-encodedcommand'.StartsWith($arg) -or $arg -eq '-ec')) { return $false }
  }
  $fileIndex = [Array]::IndexOf($argv, '-file')
  if ($fileIndex -lt 0 -or $fileIndex + 1 -ge $argv.Count) { return $false }
  try {
    $file = [IO.Path]::GetFullPath($argv[$fileIndex + 1])
    $root = if ($AppDir) { [IO.Path]::GetFullPath($AppDir) } else { [IO.Path]::GetDirectoryName($file) }
    if ($file -eq (Join-Path $root 'widget.ps1')) { return $true }
    if (!$AppDir) { $root = [IO.Path]::GetDirectoryName($root) }
    if ($file -ne (Join-Path $root 'runtime\start-widget.ps1')) { return $false }
    $widgetIndex = [Array]::IndexOf($argv, '-widgetpath', $fileIndex + 2)
    if ($widgetIndex -lt 0 -or $widgetIndex + 1 -ge $argv.Count) { return $false }
    return [IO.Path]::GetFullPath($argv[$widgetIndex + 1]) -eq (Join-Path $root 'widget.ps1')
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

  try {
    $expectedStart = [DateTime]::Parse([string]$rt.processStartedAt, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
    $osProc = Get-Process -Id $targetPid -ErrorAction SilentlyContinue
    if (-not $osProc) { return $false }
    try {
      if ($osProc.ProcessName -notmatch '^(powershell|pwsh)$' -or
          [Math]::Abs(($osProc.StartTime.ToUniversalTime() - $expectedStart).TotalSeconds) -gt 2.5) {
        return $false
      }
    } finally { $osProc.Dispose() }

    $cimProc = Get-CimInstance Win32_Process -Filter "ProcessId=$targetPid" -ErrorAction SilentlyContinue
    if (-not $cimProc -or $cimProc.Name -notmatch '^(powershell|pwsh)(\.exe)?$' -or
        -not (Test-WidgetCommandLineMatch -CommandLine ([string]$cimProc.CommandLine) -AppDir $script:appDir)) {
      return $false
    }
  } catch { return $false }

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
  $count = 1
  if ($script:status.ok -and $script:status.provider -eq 'antigravity' -and $script:status.allGroups) {
    $count = @($script:status.allGroups).Count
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

function Test-DualCompanionRunning {
  if ($script:companionMode) { return $true }
  if ($script:companionProcess) {
    try {
      if (-not $script:companionProcess.HasExited) { return $true }
    } catch {}
    try { $script:companionProcess.Dispose() } catch {}
    $script:companionProcess = $null
  }
  $baseDir = if ($script:config -and $script:config.dataDir) { [string]$script:config.dataDir } else { $null }
  if (-not $baseDir) { return $false }
  $rtFile = Join-Path (Join-Path $baseDir 'companion-state') 'runtime.json'
  if (-not (Test-Path -LiteralPath $rtFile)) { return $false }
  try {
    $rt = Get-Content -LiteralPath $rtFile -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $rt -or -not $rt.pid -or -not $rt.processStartedAt) { return $false }
    $targetPid = [int]$rt.pid
    if ($targetPid -le 0 -or $targetPid -eq $PID) { return $false }
    $expectedStart = [DateTime]::Parse([string]$rt.processStartedAt, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
    $osProc = Get-Process -Id $targetPid -ErrorAction Stop
    try {
      if ($osProc.ProcessName -notmatch '^(powershell|pwsh)$') { return $false }
      return ([Math]::Abs(($osProc.StartTime.ToUniversalTime() - $expectedStart).TotalSeconds) -le 2.5)
    } finally { $osProc.Dispose() }
  } catch {
    return $false
  }
}

function Get-DualCompanionPlacement([int]$BaseLeft, [int]$BaseTop, [int]$Width, [int]$Height, $WorkArea, [string]$Side = 'right', [double]$Dpi = 1.0) {
  $safeDpi = if ($Dpi -gt 0) { $Dpi } else { 1.0 }
  $step = [int][Math]::Max([Math]::Round($Width * 0.62), [Math]::Round(220 * $safeDpi))
  $maxLeft = [Math]::Max($WorkArea.Left, $WorkArea.Right - $Width)
  $maxTop = [Math]::Max($WorkArea.Top, $WorkArea.Bottom - $Height)
  if ($Side -eq 'left') {
    $leftPos = $BaseLeft + $step
    if ($leftPos -gt ($WorkArea.Right - $Width)) { $leftPos = $BaseLeft - $step }
  } else {
    $leftPos = $BaseLeft - $step
    if ($leftPos -lt $WorkArea.Left) { $leftPos = $BaseLeft + $step }
  }
  $leftPos = [Math]::Max($WorkArea.Left, [Math]::Min($leftPos, $maxLeft))
  $topPos = [Math]::Max($WorkArea.Top, [Math]::Min($BaseTop, $maxTop))
  return @{ left = [int]$leftPos; top = [int]$topPos }
}

function Write-DualCompanionStartupFiles([string]$CompanionDir, [hashtable]$CompSettings, [long]$NowMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) {
  $utf8NoBom = [Text.UTF8Encoding]::new($false)
  $displayRequest = @{ mode = 'quota'; nonce = [Guid]::NewGuid().ToString('N'); at = $NowMs }
  [IO.File]::WriteAllText((Join-Path $CompanionDir 'settings.json'), ($CompSettings | ConvertTo-Json -Depth 5), $utf8NoBom)
  [IO.File]::WriteAllText((Join-Path $CompanionDir 'display-request.json'), ($displayRequest | ConvertTo-Json -Compress), $utf8NoBom)
}

function Stop-DualCompanionProcess([string]$CompanionDir, [int]$WaitMs = 600) {
  if ($script:companionProcess) {
    try {
      if (!$script:companionProcess.HasExited) {
        try {
          $stopFlag = Join-Path $CompanionDir 'stop.flag'
          [IO.File]::WriteAllText($stopFlag, [DateTime]::UtcNow.ToString('o'), [Text.UTF8Encoding]::new($false))
        } catch {}
        if ($WaitMs -gt 0) {
          try { $null = $script:companionProcess.WaitForExit($WaitMs) } catch {}
        }
        if (!$script:companionProcess.HasExited) {
          try { $null = Stop-VerifiedWidgetProcess -StateDir $CompanionDir -WaitMs 400 } catch {}
          if (!$script:companionProcess.HasExited) { $script:companionProcess.Kill() }
        }
      }
    } catch {} finally {
      try { $script:companionProcess.Dispose() } catch {}
      $script:companionProcess = $null
    }
    return $true
  }

  if (Test-DualCompanionRunning) {
    $null = Stop-VerifiedWidgetProcess -StateDir $CompanionDir -WaitMs ([Math]::Max($WaitMs, 400))
    return $true
  }
  return $false
}

function Toggle-DualCompanionWindow {
  if ($script:companionMode) {
    if ($script:window) { $script:window.Close() }
    return
  }

  $companionDir = Join-Path $script:config.dataDir 'companion-state'
  if (Test-DualCompanionRunning) {
    $null = Stop-DualCompanionProcess -CompanionDir $companionDir -WaitMs 600
    if ($script:settingsMenuUi -and (Get-Command Update-WidgetSettingsMenu -ErrorAction SilentlyContinue)) { Update-WidgetSettingsMenu }
    return
  }
  $otherId = if ($script:characterId -eq 'gemini-cat') { 'gpt-dragon' } else { 'gemini-cat' }
  $null = New-Item -ItemType Directory -Path $companionDir -Force
  $null = Stop-VerifiedWidgetProcess -StateDir $companionDir -WaitMs 1000
  Remove-Item -LiteralPath (Join-Path $companionDir 'stop.flag') -Force -ErrorAction SilentlyContinue
  $rect = New-Object GptWidgetNative+Rect
  $hasRect = [GptWidgetNative]::GetWindowRect($script:widgetHandle, [ref]$rect)
  $baseLeft = if ($hasRect) { $rect.Left } elseif ($null -ne $script:desktopLeft) { [int]$script:desktopLeft } else { 900 }
  $baseTop = if ($hasRect) { $rect.Top } elseif ($null -ne $script:desktopTop) { [int]$script:desktopTop } else { 500 }
  $screen = [Windows.Forms.Screen]::FromPoint([Drawing.Point]::new($baseLeft, $baseTop)).WorkingArea
  $dpi = Get-WidgetPlacementDpi
  $width = [int]($script:designWidth * $script:displayScale * $dpi)
  $height = [int]($script:designHeight * $script:displayScale * $dpi)
  $effectiveSide = if ($script:side -in @('left', 'right')) { $script:side } else { 'right' }
  $placement = Get-DualCompanionPlacement $baseLeft $baseTop $width $height $screen $effectiveSide $dpi
  $compSettings = @{
    layoutVersion = 2
    followHost = $false
    desktopTopmost = $script:desktopTopmost
    desktopLeft = $placement.left
    desktopTop = $placement.top
    side = $effectiveSide
    collapsed = $true
    scale = $script:scale
    bubbleScale = $script:bubbleScale
    characterId = $otherId
    autoSwitchByHost = $false
    soundOn = $script:soundOn
    soundVolume = $script:soundVolume
  }
  Write-DualCompanionStartupFiles -CompanionDir $companionDir -CompSettings $compSettings
  $psi = New-Object Diagnostics.ProcessStartInfo
  $psi.FileName = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
  $psi.Arguments = "-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$($script:appDir)\widget.ps1`" -AppDir `"$($script:appDir)`" -CompanionMode"
  $psi.WorkingDirectory = $script:appDir
  $psi.UseShellExecute = $false
  $psi.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
  $psi.CreateNoWindow = $true
  $script:companionProcess = [Diagnostics.Process]::Start($psi)
  if ($script:settingsMenuUi -and (Get-Command Update-WidgetSettingsMenu -ErrorAction SilentlyContinue)) { Update-WidgetSettingsMenu }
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
  if (![GptWidgetNative]::GetWindowRect($script:widgetHandle, [ref]$rect)) { return }
  $script:savedBeforeAlert = @{ left = $rect.Left; top = $rect.Top; topmost = $script:window.Topmost }
  $screen = if ($null -ne $script:alertLeft -and $null -ne $script:alertTop) {
    [Windows.Forms.Screen]::FromPoint([Drawing.Point]::new($script:alertLeft, $script:alertTop)).WorkingArea
  } else { [Windows.Forms.Screen]::FromHandle($script:widgetHandle).WorkingArea }
  $dpi = Get-WidgetPlacementDpi
  $w = [int]($script:designWidth * $script:displayScale * $dpi)
  $h = [int]($script:designHeight * $script:displayScale * $dpi)
  $targetX = if ($null -ne $script:alertLeft) { [int]$script:alertLeft } else { [int]($screen.Right - $w - 36) }
  $targetY = if ($null -ne $script:alertTop) { [int]$script:alertTop } else { [int]($screen.Bottom - $h - 36) }
  $targetX = [Math]::Max($screen.Left, [Math]::Min($targetX, $screen.Right - $w))
  $targetY = [Math]::Max($screen.Top, [Math]::Min($targetY, $screen.Bottom - $h))
  $script:window.Topmost = $true
  [GptWidgetNative]::SetWindowPos($script:widgetHandle, [IntPtr](-1), $targetX, $targetY, 0, 0, 0x0011) | Out-Null
}

function Exit-PinnedAlertPosition {
  if (!$script:savedBeforeAlert) { return }
  $prev = $script:savedBeforeAlert
  $script:savedBeforeAlert = $null
  $script:window.Topmost = [bool]$prev.topmost
  $band = if ($prev.topmost) { [IntPtr](-1) } else { [IntPtr](-2) }
  [GptWidgetNative]::SetWindowPos($script:widgetHandle, $band, [int]$prev.left, [int]$prev.top, 0, 0, 0x0011) | Out-Null
  $script:lastPosition = $null
}
