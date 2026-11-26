$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

$appDir = Split-Path $PSScriptRoot -Parent
$script:appDir = $appDir

. (Join-Path $appDir 'runtime\ani-bridge.ps1')
. (Join-Path $appDir 'runtime\completion-notifications.ps1')
. ([ScriptBlock]::Create([IO.File]::ReadAllText((Join-Path $appDir 'runtime\characters.ps1'), [Text.UTF8Encoding]::new($false))))
. ([ScriptBlock]::Create([IO.File]::ReadAllText((Join-Path $appDir 'runtime\quote-layout.ps1'), [Text.UTF8Encoding]::new($false))))
Initialize-WidgetQuoteLayouts $appDir

function Assert-Equal($Actual, $Expected, [string]$Message) {
  if ($Actual -ne $Expected) {
    throw "$Message : expected '$Expected', got '$Actual'"
  }
}

function Assert-True([bool]$Condition, [string]$Message) {
  if (-not $Condition) {
    throw "Assertion failed: $Message"
  }
}

function Write-JsonLines([string]$Path, $Rows) {
  $dir = Split-Path $Path -Parent
  $null = New-Item -ItemType Directory -Path $dir -Force
  $lines = @($Rows | ForEach-Object { $_ | ConvertTo-Json -Depth 6 -Compress })
  [IO.File]::WriteAllLines($Path, $lines, [Text.UTF8Encoding]::new($false))
}

function Reset-BridgeTestState {
  Initialize-AniBridgeState $null
  Initialize-CompletionNotificationState @{ taskCompletionBubble = $true }
}

$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('ani-bridge-test-' + [Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $testRoot -Force

try {
  # ------------------------------------------------------------------
  # Cases 1 - 5: Completion detection, status/tool_calls/JSON guards,
  # new post-baseline convo, concurrent completions, 7d filter, cache
  # ------------------------------------------------------------------

  # Case 1: Existing conversation running -> done, plus no duplicate on re-scan
  Reset-BridgeTestState
  $brain1 = Join-Path $testRoot 'case1-brain'
  $log1 = Join-Path $brain1 'conv-existing\.system_generated\logs\transcript.jsonl'
  $now = [DateTime]::UtcNow
  $userRow = @{ step_index = 0; type = 'USER_INPUT'; status = 'DONE'; created_at = $now.AddSeconds(-5).ToString('o'); content = 'hi' }
  $runningToolRow = @{ step_index = 1; type = 'PLANNER_RESPONSE'; status = 'DONE'; created_at = $now.AddSeconds(-3).ToString('o'); tool_calls = @(@{ name = 'read_file' }) }
  $doneRow = @{ step_index = 2; type = 'PLANNER_RESPONSE'; status = 'DONE'; created_at = $now.ToString('o'); content = 'done!' }

  Write-JsonLines $log1 @($userRow, $runningToolRow)
  $baseRes = Get-AntigravityDynamicStatus -BrainDir $brain1 -Force
  Assert-Equal $baseRes.newCompletions 0 'Baseline should not notify'
  Assert-Equal $script:completionReceived 0 'Baseline completionReceived must be 0'

  Write-JsonLines $log1 @($userRow, $runningToolRow, $doneRow)
  $res1 = Get-AntigravityDynamicStatus -BrainDir $brain1 -Force
  Assert-Equal $res1.newCompletions 1 'Existing running->done triggers 1 completion'
  Assert-Equal $script:completionReceived 1 'completionReceived increments to 1'
  Assert-True ([bool]$script:completionPending) 'completionPending set true'
  Assert-Equal $script:lastCompletionSource 'antigravity' 'lastCompletionSource set to antigravity'

  $res1Again = Get-AntigravityDynamicStatus -BrainDir $brain1 -Force
  Assert-Equal $res1Again.newCompletions 0 'Re-scan of same step must not double notify'
  Assert-Equal $script:completionReceived 1 'completionReceived stays 1'
  Write-Output 'PASS: Case 1 (running -> done transition & dedupe)'

  # Case 2: Brand-new post-baseline conversation written directly as DONE
  Reset-BridgeTestState
  $brain2 = Join-Path $testRoot 'case2-brain'
  $null = New-Item -ItemType Directory -Path $brain2 -Force
  $null = Get-AntigravityDynamicStatus -BrainDir $brain2 -Force
  $now2 = [DateTime]::UtcNow
  $log2 = Join-Path $brain2 'conv-brand-new\.system_generated\logs\transcript.jsonl'
  Write-JsonLines $log2 @(
    @{ step_index = 0; type = 'USER_INPUT'; status = 'DONE'; created_at = $now2.ToString('o'); content = 'new ask' },
    @{ step_index = 1; type = 'PLANNER_RESPONSE'; status = 'DONE'; created_at = $now2.AddSeconds(1).ToString('o'); content = 'instant answer' }
  )
  $res2 = Get-AntigravityDynamicStatus -BrainDir $brain2 -Force
  Assert-Equal $res2.newCompletions 1 'Brand-new post-baseline convo first-scan DONE must notify'
  Assert-Equal $script:completionReceived 1 'Brand-new convo increments completionReceived'
  Write-Output 'PASS: Case 2 (brand-new post-baseline conversation)'

  # Case 3: status=RUNNING or tool_calls or truncated JSON must NOT notify
  Reset-BridgeTestState
  $brain3 = Join-Path $testRoot 'case3-brain'
  $log3 = Join-Path $brain3 'conv-running\.system_generated\logs\transcript.jsonl'
  $now3 = [DateTime]::UtcNow
  $u3 = @{ step_index = 0; type = 'USER_INPUT'; status = 'DONE'; created_at = $now3.AddSeconds(-4).ToString('o'); content = 'work' }
  Write-JsonLines $log3 @($u3)
  $null = Get-AntigravityDynamicStatus -BrainDir $brain3 -Force

  # status = RUNNING without tool_calls
  Write-JsonLines $log3 @($u3, @{ step_index = 1; type = 'PLANNER_RESPONSE'; status = 'RUNNING'; created_at = $now3.ToString('o'); content = 'streaming...' })
  $res3a = Get-AntigravityDynamicStatus -BrainDir $brain3 -Force
  Assert-Equal $res3a.newCompletions 0 'status=RUNNING must not notify'

  # status = DONE with tool_calls
  Write-JsonLines $log3 @($u3, @{ step_index = 1; type = 'PLANNER_RESPONSE'; status = 'DONE'; created_at = $now3.ToString('o'); tool_calls = @(@{ name = 'run_command' }) })
  $res3b = Get-AntigravityDynamicStatus -BrainDir $brain3 -Force
  Assert-Equal $res3b.newCompletions 0 'PLANNER_RESPONSE with tool_calls must not notify'

  # partial / truncated JSON line
  [IO.File]::AppendAllText($log3, '{"step_index":2,"type":"PLANNER_RESPONSE","status":"DONE"', [Text.UTF8Encoding]::new($false))
  $res3c = Get-AntigravityDynamicStatus -BrainDir $brain3 -Force
  Assert-Equal $res3c.newCompletions 0 'Incomplete JSON line must not notify'

  # malformed JSON starting with { and ending with } (regression 5.1)
  Write-JsonLines $log3 @($u3)
  [IO.File]::AppendAllText($log3, '{"step_index":2,"type":"PLANNER_RESPONSE","status":"DONE","content":}' + "`n", [Text.UTF8Encoding]::new($false))
  $res3d = Get-AntigravityDynamicStatus -BrainDir $brain3 -Force
  Assert-Equal $res3d.newCompletions 0 'Malformed JSON line with braces must not notify'

  # nested fields inside GENERIC / RUNNING top-level object (regression 5.1)
  Write-JsonLines $log3 @(
    $u3,
    @{ step_index = 2; type = 'GENERIC'; status = 'RUNNING'; created_at = $now3.AddSeconds(1).ToString('o'); metadata = @{ type = 'PLANNER_RESPONSE'; status = 'DONE'; text = '"type":"PLANNER_RESPONSE","status":"DONE"' } }
  )
  $res3e = Get-AntigravityDynamicStatus -BrainDir $brain3 -Force
  Assert-Equal $res3e.newCompletions 0 'Nested PLANNER_RESPONSE/DONE fields inside non-planner step must not notify'
  Assert-Equal $script:completionReceived 0 'No notifications across incomplete/malformed/nested states'
  Write-Output 'PASS: Case 3 (RUNNING / tool_calls / truncated / malformed / nested JSON rejected)'

  # Case 4: Historical pre-baseline import rejected + 2 concurrent completions counted accurately
  Reset-BridgeTestState
  $brain4 = Join-Path $testRoot 'case4-brain'
  $null = New-Item -ItemType Directory -Path $brain4 -Force
  $null = Get-AntigravityDynamicStatus -BrainDir $brain4 -Force
  $now4 = [DateTime]::UtcNow

  # Historical archive written into folder with created_at 2 days ago
  $logHist = Join-Path $brain4 'conv-old-import\.system_generated\logs\transcript.jsonl'
  Write-JsonLines $logHist @(
    @{ step_index = 0; type = 'USER_INPUT'; status = 'DONE'; created_at = $now4.AddDays(-2).ToString('o'); content = 'old archive' },
    @{ step_index = 1; type = 'PLANNER_RESPONSE'; status = 'DONE'; created_at = $now4.AddDays(-2).AddSeconds(2).ToString('o'); content = 'old reply' }
  )
  # Two concurrent new conversations completing
  $logConcA = Join-Path $brain4 'conv-conc-a\.system_generated\logs\transcript.jsonl'
  $logConcB = Join-Path $brain4 'conv-conc-b\.system_generated\logs\transcript.jsonl'
  Write-JsonLines $logConcA @(
    @{ step_index = 0; type = 'USER_INPUT'; status = 'DONE'; created_at = $now4.ToString('o'); content = 'task A' },
    @{ step_index = 1; type = 'PLANNER_RESPONSE'; status = 'DONE'; created_at = $now4.AddSeconds(1).ToString('o'); content = 'reply A' }
  )
  Write-JsonLines $logConcB @(
    @{ step_index = 0; type = 'USER_INPUT'; status = 'DONE'; created_at = $now4.ToString('o'); content = 'task B' },
    @{ step_index = 1; type = 'PLANNER_RESPONSE'; status = 'DONE'; created_at = $now4.AddSeconds(1).ToString('o'); content = 'reply B' }
  )
  $res4 = Get-AntigravityDynamicStatus -BrainDir $brain4 -Force
  Assert-Equal $res4.newCompletions 2 'Exactly 2 concurrent completions notified (old archive excluded)'
  Assert-Equal $script:completionReceived 2 'completionReceived counts both concurrent completions'

  # Case 4b: Multi-turn completions inside one conversation in a single poll (even when followed by RUNNING step)
  Write-JsonLines $logConcA @(
    @{ step_index = 0; type = 'USER_INPUT'; status = 'DONE'; created_at = $now4.ToString('o'); content = 'task A' },
    @{ step_index = 1; type = 'PLANNER_RESPONSE'; status = 'DONE'; created_at = $now4.AddSeconds(1).ToString('o'); content = 'reply A1' },
    @{ step_index = 2; type = 'USER_INPUT'; status = 'DONE'; created_at = $now4.AddSeconds(2).ToString('o'); content = 'follow up A2' },
    @{ step_index = 3; type = 'PLANNER_RESPONSE'; status = 'DONE'; created_at = $now4.AddSeconds(3).ToString('o'); content = 'reply A2' },
    @{ step_index = 4; type = 'USER_INPUT'; status = 'DONE'; created_at = $now4.AddSeconds(4).ToString('o'); content = 'follow up A3' },
    @{ step_index = 5; type = 'PLANNER_RESPONSE'; status = 'DONE'; created_at = $now4.AddSeconds(5).ToString('o'); content = 'reply A3' },
    @{ step_index = 6; type = 'PLANNER_RESPONSE'; status = 'RUNNING'; created_at = $now4.AddSeconds(6).ToString('o'); content = 'working...' }
  )
  $res4b = Get-AntigravityDynamicStatus -BrainDir $brain4 -Force
  Assert-Equal $res4b.newCompletions 2 'Single poll with two completed turns + trailing RUNNING step counts both completions'
  Assert-Equal $script:completionReceived 4 'Total completions accumulated accurately to 4'
  Write-Output 'PASS: Case 4 (historical archive rejected, concurrent & multi-turn per-poll completions counted)'

  # Case 5: 7-day USER_INPUT filter excludes 8-day-old records + parent dir mtime lagging + cache hit
  Reset-BridgeTestState
  $brain5 = Join-Path $testRoot 'case5-brain'
  $dir5 = Join-Path $brain5 'conv-7d'
  $log5 = Join-Path $dir5 '.system_generated\logs\transcript.jsonl'
  $now5 = [DateTime]::UtcNow
  Write-JsonLines $log5 @(
    @{ step_index = 0; type = 'USER_INPUT'; status = 'DONE'; created_at = $now5.AddDays(-8).ToString('o'); content = 'too old 8d' },
    @{ step_index = 1; type = 'USER_INPUT'; status = 'DONE'; created_at = $now5.AddDays(-3).ToString('o'); content = 'within 7d' },
    @{ step_index = 2; type = 'USER_INPUT'; status = 'DONE'; created_at = $now5.AddHours(-1).ToString('o'); content = 'within 5h' },
    @{ step_index = 3; type = 'PLANNER_RESPONSE'; status = 'RUNNING'; created_at = $now5.ToString('o'); content = 'working' }
  )
  # Simulate stale parent directory timestamp (> 10 days old) while transcript.jsonl is fresh
  [IO.Directory]::SetLastWriteTimeUtc($dir5, $now5.AddDays(-10))
  $res5 = Get-AntigravityDynamicStatus -BrainDir $brain5 -Force
  Assert-Equal $res5.total7dTurns 2 '7d turns must exclude 8-day-old record and include fresh transcript despite stale parent dir'
  Assert-Equal $res5.total5hTurns 1 '5h turns count accurate'
  Assert-True ($script:agyTranscriptCache.ContainsKey('conv-7d')) 'Transcript cache populated'
  # Re-scan without changing file -> cache hit
  $res5Cache = Get-AntigravityDynamicStatus -BrainDir $brain5 -Force
  Assert-Equal $res5Cache.total7dTurns 2 'Cached scan preserves 7d count'
  Write-Output 'PASS: Case 5 (7d filter, transcript mtime over parent dir mtime, incremental cache)'

  Reset-BridgeTestState
  $brain = Join-Path $testRoot 'models'
  $log = Join-Path $brain 'main\.system_generated\logs\transcript.jsonl'
  Write-JsonLines $log @(
    @{ type = 'USER_INPUT'; content = 'Changed `Model Selection` from Auto to Gemini 3.8 Flash. More info.' },
    @{ type = 'PLANNER_RESPONSE'; status = 'DONE' }
  )
  $res = Get-AntigravityDynamicStatus -BrainDir $brain -Force
  Assert-Equal $res.currentModel 'Gemini 3.8 Flash' 'Decimal model name retained'
  $oldTurns = $script:agyTranscriptCache.main.userTurns
  $offset = $script:agyTranscriptCache.main.byteOffset
  $writer = [IO.File]::Open($log, 'Append', 'Write', [IO.FileShare]::ReadWrite)
  try {
    $bytes = [Text.Encoding]::UTF8.GetBytes('{"type":"PLANNER_RESPONSE","status":"DONE","model":"Pro')
    $writer.Write($bytes, 0, $bytes.Length); $writer.Flush()
    $res = Get-AntigravityDynamicStatus -BrainDir $brain -Force
    Assert-Equal $script:agyTranscriptCache.main.byteOffset $offset 'Partial row checkpoint stays on its first byte'
    Assert-Equal $res.newCompletions 0 'Partial planner response is pending'
    $bytes = [Text.Encoding]::UTF8.GetBytes((' 模型"}', '{"type":"USER_INPUT"}', '') -join [Environment]::NewLine)
    $writer.Write($bytes, 0, $bytes.Length); $writer.Flush()
    $res = Get-AntigravityDynamicStatus -BrainDir $brain -Force
  } finally { $writer.Dispose() }
  Assert-True ([object]::ReferenceEquals($oldTurns, $script:agyTranscriptCache.main.userTurns)) 'Append extends the parsed turns in place'
  Assert-Equal $res.newCompletions 1 'Completed suffix is observed only once'
  Assert-Equal $res.currentModel 'Pro 模型' 'Top-level planner model applies to subsequent turns'
  foreach ($name in @('Gemini 3.8 Flash', 'Pro 模型')) {
    $stat = $res.models | Where-Object { $_.name -eq $name }
    Assert-Equal $stat.turns5h 1 "Historical input retains $name"
    Assert-Equal $stat.steps5h 1 "Historical planner row retains $name"
  }
  $child = Join-Path $brain 'child\.system_generated\logs\transcript.jsonl'
  Write-JsonLines $child @(@{ type = 'SYSTEM_MESSAGE' }, @{ type = 'PLANNER_RESPONSE'; status = 'DONE'; model = 'Child' })
  [IO.File]::SetLastWriteTimeUtc($child, [DateTime]::UtcNow.AddSeconds(1))
  $res = Get-AntigravityDynamicStatus -BrainDir $brain -Force
  Assert-True $script:agyTranscriptCache.child.isSubagent 'Transcript without user inputs is a subagent'
  Assert-Equal $res.newCompletions 0 'Subagent completion excluded'
  Assert-Equal $res.currentModel 'Pro 模型' 'Newest subagent does not replace the active model'
  Assert-Equal $res.total5hSteps 2 'Subagent planner steps excluded'
  Write-JsonLines $log @(@{ type = 'USER_INPUT'; content = ('replacement ' * 60) })
  $res = Get-AntigravityDynamicStatus -BrainDir $brain -Force
  Assert-Equal $res.total5hTurns 1 'Longer replacement discards old rows'
  Assert-Equal $res.currentModel 'Gemini (Default)' 'Replacement discards previous model'
  $longRow = @{ type = 'USER_INPUT'; content = ('padding' * 10000) }
  Write-JsonLines $log @($longRow, @{ type = 'USER_INPUT' }, $longRow)
  $res = Get-AntigravityDynamicStatus -BrainDir $brain -Force
  Assert-Equal $res.total5hTurns 3 'All three inputs are observed'
  Write-JsonLines $log @($longRow, @{ type = 'OTHER_TYPE' }, $longRow, @{ type = 'GENERIC' })
  $res = Get-AntigravityDynamicStatus -BrainDir $brain -Force
  Assert-Equal $res.total5hTurns 2 'Interior rewrite plus append invalidates parsed history'
  Receive-CompletionMonitorLine '{"type":"completion","sessionId":"fixture","turnId":"one","endedAt":1}'
  Assert-Equal $script:lastCompletionSource 'antigravity' 'Codex arrival preserves Antigravity reminder'
  Assert-Equal ($script:completionPendingSources.ToArray() -join ',') 'antigravity,codex' 'Both engines retain their position'

  $install = Join-Path $testRoot 'app with spaces'
  $direct = 'powershell -STA -File "' + $install + '\widget.ps1"'
  $wrapped = 'powershell -File "' + $install + '\runtime\start-widget.ps1" -WidgetPath "' + $install + '\widget.ps1"'
  foreach ($command in @($direct, $wrapped)) {
    Assert-True (Test-WidgetCommandLineMatch $command $install) 'Recognized widget process'
    Assert-True (!(Test-WidgetCommandLineMatch $command $testRoot)) 'Wrong installation rejected'
  }
  Assert-True (!(Test-WidgetCommandLineMatch ($wrapped.Replace('-WidgetPath "', '-WidgetPath "C:\other\')) $install)) 'Foreign WidgetPath rejected'
  foreach ($option in @('-Command','-EncodedCommand')) {
    Assert-True (!(Test-WidgetCommandLineMatch ("powershell $option " + $direct) $install)) 'Command mode rejected'
  }

  $exitedStateDir = Join-Path $testRoot 'exited-widget'
  $null = New-Item -ItemType Directory -Path $exitedStateDir
  @{ pid = [int]::MaxValue; processStartedAt = [DateTime]::UtcNow.ToString('o') } |
    ConvertTo-Json | Set-Content -LiteralPath (Join-Path $exitedStateDir 'runtime.json') -Encoding UTF8
  & {
    $cimCalls = [System.Collections.Generic.List[string]]::new()
    function Get-CimInstance {
      [CmdletBinding()]
      param([string]$ClassName, [string]$Filter)
      $cimCalls.Add($Filter)
    }
    Assert-Equal (Stop-VerifiedWidgetProcess -StateDir $exitedStateDir -WaitMs 0) $false 'Missing widget PID is rejected'
    Assert-Equal $cimCalls.Count 0 'Missing widget PID skips WMI verification'
    Assert-True (!(Test-Path -LiteralPath (Join-Path $exitedStateDir 'stop.flag'))) 'Missing widget PID leaves no stop request'
  }

  # ------------------------------------------------------------------
  # Case 6: Real Antigravity quota rendering, single-window collapse,
  # 0% bar=0, failure state, and Codex <-> Gemini tooltip isolation
  # ------------------------------------------------------------------
  $widgetSource = [IO.File]::ReadAllText((Join-Path $appDir 'widget.ps1'), [Text.UTF8Encoding]::new($false))
  $tokens = $null; $parseErrors = $null
  $ast = [Management.Automation.Language.Parser]::ParseInput($widgetSource, [ref]$tokens, [ref]$parseErrors)
  Assert-Equal $parseErrors.Count 0 'widget.ps1 has zero syntax errors'
  foreach ($fnName in @('Reset-Label', 'Format-ResetTime', 'Format-ResetDisplay', 'Get-QuotaWindowLabel', 'Get-QuotaRows', 'Set-ResetTimeMode', 'Update-BubbleTooltip', 'Update-Quota', 'Test-WidgetAutoSwitchAllowed')) {
    $def = $ast.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $fnName }, $true)
    . ([ScriptBlock]::Create($def.Extent.Text))
  }

  $script:window = [Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $appDir 'widget.xaml'), [Text.UTF8Encoding]::new($false)))
  $script:ui = @{}
  foreach ($name in @('Root', 'Girl', 'Bubble', 'SceneText', 'QuotaText', 'Refresh', 'ShortRow', 'WeekRow', 'ShortLabel', 'WeekLabel', 'ShortUsed', 'ShortLeft', 'ShortReset', 'ShortBar', 'WeekUsed', 'WeekLeft', 'WeekReset', 'WeekBar', 'Status', 'LiveDot', 'Header', 'QuoteText')) {
    $script:ui[$name] = $script:window.FindName($name)
  }
  $script:dataDir = Join-Path $testRoot 'ui-state'
  $null = New-Item -ItemType Directory -Path $script:dataDir -Force
  $script:config = @{ dataDir = $script:dataDir; nodePath = $null }
  $script:bubbleMode = 'quota'
  $script:resetTimeMode = 'fixed'
  $script:widgetColors = $null

  $nowSec = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  $nowMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
  $mockAgyPath = Join-Path $script:dataDir 'agy-status.json'
  $mockAgy = @{
    provider = 'antigravity'
    updatedAt = [DateTime]::UtcNow.ToString('o')
    observedAt = $nowMs
    ok = $true
    queryOk = $true
    error = $null
    plan = 'Pro'
    planLabel = 'Pro'
    groups = @(
      @{
        id = 'gemini-models'
        displayName = 'Gemini Models'
        description = 'Gemini 4 Hydrogen, Gemini 3.8 Flash'
        windows = @(
          @{ id = '5h'; label = '5 小時'; minutes = 300; remaining = 93.7; used = 6.3; resetsAt = $nowSec + 3600 },
          @{ id = 'week'; label = '每週'; minutes = 10080; remaining = 96.9; used = 3.1; resetsAt = $nowSec + 86400 }
        )
      },
      @{
        id = 'claude-and-gpt-models'
        displayName = 'Claude and GPT models'
        description = 'Claude Opus, Claude Sonnet, GPT-OSS'
        windows = @(
          @{ id = 'week'; label = '每週'; minutes = 10080; remaining = 0; used = 100; resetsAt = $nowSec + 172800 }
        )
      }
    )
  }
  [IO.File]::WriteAllText($mockAgyPath, ($mockAgy | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))

  # Prevent actual node spawn in unit test
  $refreshQuota = ${function:Request-AntigravityQuotaRefresh}
  & {
    $script:config = @{ dataDir = (Join-Path $testRoot 'not-populated') }
    function Request-AntigravityQuotaRefresh([switch]$Force, [switch]$Sync) {
      Assert-True ($Force -and !$Sync) 'Missing snapshot schedules a forced asynchronous request'
      return $true
    }
    $missing = Get-AntigravityQuotaStatus
    Assert-True ($script:agyQuotaInitialRequested -and !$missing.ok) 'First read returns before quota is available'
  }
  $script:config = @{ dataDir = $script:dataDir; nodePath = $null }
  $script:agyRefreshCalls = 0
  function Request-AntigravityQuotaRefresh { param([switch]$Force, [switch]$Sync) $script:agyRefreshCalls++; return $false }

  # 6a: Legacy settings with agyQuotaOrder ignored cleanly + Dual-window Gemini Models
  Initialize-AniBridgeState ([pscustomobject]@{ autoSwitchByHost = $true; agyQuotaOrder = 'argon-first' })
  Initialize-CompletionNotificationState @{ taskCompletionBubble = $true }
  Assert-Equal ((Get-DefaultAgyQuotaGroupNames) -join ',') 'Gemini Models,Claude and GPT models' 'Default groups omit removed Argon pool'
  Assert-True (!(Get-Command Set-AgyQuotaOrder -ErrorAction SilentlyContinue)) 'Obsolete Set-AgyQuotaOrder command removed'
  $script:characterId = 'gemini-cat'
  $script:agyQuotaGroupIndex = 0
  Update-Quota
  Assert-Equal $script:ui.Header.Text 'ANI · Gemini Models' '6a Header reflects Gemini Models'
  Assert-Equal $script:ui.ShortRow.Visibility ([Windows.Visibility]::Visible) '6a ShortRow visible'
  Assert-Equal $script:ui.WeekRow.Visibility ([Windows.Visibility]::Visible) '6a WeekRow visible'
  Assert-Equal $script:ui.ShortLeft.Text '93.7%' '6a Real 5h percentage'
  Assert-Equal $script:ui.WeekLeft.Text '96.9%' '6a Real weekly percentage'
  Assert-True ([Math]::Abs($script:ui.ShortBar.Width - (184 * 93.7 / 100.0)) -lt 0.5) '6a Proportional ShortBar width'
  Assert-True ($script:bubbleTooltipText.Text.Contains('近期對話統計（非額度）')) '6a Tooltip marks activity stats as non-quota'
  Assert-True ($script:bubbleTooltipText.Text.Contains('Claude and GPT models：每週 0%')) '6a Tooltip includes other Antigravity groups'

  $stale = $mockAgy.Clone()
  $stale.queryOk = $false; $stale.error = 'offline'
  [IO.File]::WriteAllText($mockAgyPath, ($stale | ConvertTo-Json -Depth 8))
  $script:agyQuotaCache = $null
  Update-Quota
  Assert-Equal $script:ui.ShortLeft.Text '93.7%' 'Stale snapshot keeps its quota bar'
  Assert-True ($script:status.ok -and !$script:status.queryOk -and !$script:agyQuotaLastFetchOk) 'Stale snapshot requests a shorter retry'
  Assert-Equal $script:status.error 'offline' 'Stale snapshot preserves refresh error'
  # A local executable with no network behavior stands in for the refresh worker.
  $script:config.nodePath = Join-Path $env:WINDIR 'System32\where.exe'
  $script:companionMode = $true
  $script:agyQuotaLastFetchAt = [DateTime]::MinValue
  [IO.File]::SetLastWriteTimeUtc($mockAgyPath, [DateTime]::UtcNow.AddSeconds(-3))
  Assert-Equal (& $refreshQuota) $false 'Fresh shared snapshot suppresses a companion worker launch'
  Assert-Equal $script:agyQuotaProc $null 'No quota worker was spawned'
  Assert-Equal $script:agyQuotaLastFetchAt ([IO.File]::GetLastWriteTimeUtc($mockAgyPath)) 'Shared write time is cached in memory'
  Assert-True (& $refreshQuota -Force -Sync) 'Explicit companion refresh bypasses the shared snapshot TTL'

  [IO.File]::SetLastWriteTimeUtc($mockAgyPath, [DateTime]::UtcNow.AddSeconds(-20))
  $script:agyQuotaLastFetchAt = [DateTime]::UtcNow.AddSeconds(-12)
  Assert-True (!(& $refreshQuota)) 'Stale retry waits for 15 seconds'
  $script:agyQuotaLastFetchAt = [DateTime]::UtcNow.AddSeconds(-16)
  Assert-True (& $refreshQuota -Sync) 'Companion retry starts once both timestamps expire'
  $script:companionMode = $false

  [IO.File]::SetLastWriteTimeUtc($mockAgyPath, [DateTime]::UtcNow)
  # Simulate a forced request during an active fetch, followed by its exit.
  $worker = [pscustomobject]@{ HasExited = $false }
  $worker | Add-Member ScriptMethod Dispose {}
  $script:agyQuotaProc = $worker
  Assert-True (& $refreshQuota -Force) 'A force request while busy is accepted'
  Assert-True $script:agyQuotaForcePending 'Busy worker retains the force request'
  $worker.HasExited = $true
  Assert-True (& $refreshQuota -Sync) 'Queued force bypasses both timestamps'
  Assert-True (!$script:agyQuotaForcePending) 'Successful launch consumes the queued request'
  $script:config.nodePath = $null
  [IO.File]::WriteAllText($mockAgyPath, ($mockAgy | ConvertTo-Json -Depth 8))
  $script:agyQuotaCache = $null

  # 6b + 6c (0% bar width = 0, single window group collapses ShortRow without fabricating 5h)
  $script:agyQuotaGroupIndex = 1
  Update-Quota
  Assert-Equal $script:ui.Header.Text 'ANI · Claude & GPT' '6b Header reflects Claude & GPT'
  Assert-Equal $script:ui.ShortRow.Visibility ([Windows.Visibility]::Collapsed) '6b Single-window collapses ShortRow'
  Assert-Equal $script:ui.WeekRow.Visibility ([Windows.Visibility]::Visible) '6b WeekRow visible'
  Assert-Equal $script:ui.WeekLeft.Text '0%' '6c Zero percent displayed cleanly'
  Assert-Equal $script:ui.WeekBar.Width 0 '6c Zero percent gives bar width 0 (no minimum width distortion)'

  # 6d Failure state when Antigravity server unavailable
  [IO.File]::WriteAllText($mockAgyPath, (@{ provider = 'antigravity'; observedAt = $nowMs; ok = $false; queryOk = $false; error = '無法連線至 Antigravity 語言伺服器'; groups = @() } | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
  $script:agyQuotaCache = $null
  $script:agyQuotaFileStamp = 0
  Update-Quota
  Assert-Equal $script:ui.Header.Text 'ANI · 暫無法讀取' '6d Failure header'
  Assert-Equal $script:ui.ShortLeft.Text '—' '6d Failure ShortLeft dash'
  Assert-Equal $script:ui.ShortReset.Text '額度讀取異常' '6d Failure ShortReset message'
  Assert-Equal $script:ui.ShortBar.Width 0 '6d Failure bar width 0'
  Assert-True ($script:bubbleTooltipText.Text.Contains('Antigravity 額度暫無法讀取')) '6d Failure tooltip'

  # 6e Codex <-> Gemini provider isolation
  $script:characterId = 'gpt-dragon'
  [IO.File]::WriteAllText((Join-Path $script:dataDir 'status.json'), (@{ ok = $true; queryOk = $true; observedAt = $nowMs; planLabel = 'Plus'; windows = @(@{ minutes = 300; used = 20; remaining = 80; resetsAt = $nowSec + 1800 }) } | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
  $script:statusStamp = 0
  Update-Quota
  Assert-Equal $script:ui.Header.Text '剩餘額度' '6e Codex header restored'
  Assert-Equal $script:ui.ShortLeft.Text '80%' '6e Codex percentage rendered'
  Assert-True (-not $script:bubbleTooltipText.Text.Contains('貓娘 (Antigravity)')) '6e Codex tooltip must not bleed Antigravity text'
  Assert-True ($script:bubbleTooltipText.Text.Contains('當前方案：Plus')) '6e Codex tooltip shows Codex plan'

  # Even if Codex status.json disappears right after gemini-cat, Codex must NOT retain Antigravity data
  $script:characterId = 'gemini-cat'
  [IO.File]::WriteAllText($mockAgyPath, ($mockAgy | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
  $script:agyQuotaCache = $null; $script:agyQuotaFileStamp = 0; $script:agyQuotaGroupIndex = 0
  Update-Quota
  Remove-Item -LiteralPath (Join-Path $script:dataDir 'status.json') -Force
  $script:characterId = 'gpt-dragon'
  Update-Quota
  Assert-Equal $script:ui.ShortLeft.Text '—' '6e Codex missing status resets to dash rather than keeping Antigravity %'
  Assert-True (-not $script:bubbleTooltipText.Text.Contains('Antigravity')) '6e Tooltip cleanly cleared on provider switch'

  # 6f/6g: Fixed order (Gemini Models -> Claude and GPT models -> extra), 3+ windows in same group shown in tooltip,
  # expired window in other groups marked 待重置, custom unknown window preserves label
  $script:characterId = 'gemini-cat'
  $expAgy = @{
    provider = 'antigravity'
    updatedAt = [DateTime]::UtcNow.ToString('o')
    observedAt = $nowMs
    ok = $true
    queryOk = $true
    error = $null
    plan = 'Pro'
    planLabel = 'Pro'
    groups = @(
      @{
        id = 'claude-and-gpt-models'
        displayName = 'Claude and GPT models'
        description = 'Claude and GPT models'
        windows = @(
          @{ id = '5h'; label = '5 小時'; minutes = 300; remaining = 55; used = 45; resetsAt = $nowSec - 120 },
          @{ id = 'custom'; label = 'Custom Cycle'; minutes = $null; remaining = 60; used = 40; resetsAt = $nowSec + 3600 }
        )
      },
      @{
        id = 'gemini-models'
        displayName = 'Gemini Models'
        description = 'Gemini Models'
        windows = @(
          @{ id = '5h'; label = '5 小時'; minutes = 300; remaining = 90; used = 10; resetsAt = $nowSec + 1800 },
          @{ id = 'daily'; label = '每日'; minutes = 1440; remaining = 72.5; used = 27.5; resetsAt = $nowSec + 28800 },
          @{ id = 'week'; label = '每週'; minutes = 10080; remaining = 80; used = 20; resetsAt = $nowSec + 86400 },
          @{ id = 'extra-exp'; label = '額外視窗'; minutes = $null; remaining = 35; used = 65; resetsAt = $nowSec - 60 }
        )
      }
    )
  }
  [IO.File]::WriteAllText($mockAgyPath, ($expAgy | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
  $script:agyQuotaCache = $null; $script:agyQuotaFileStamp = 0; $script:agyQuotaGroupIndex = 0
  Update-Quota
  Assert-Equal $script:ui.Header.Text 'ANI · Gemini Models' '6f Fixed order puts Gemini Models at index 0 regardless of raw order'
  Assert-True ($script:bubbleTooltipText.Text.Contains('每日：已用 27.5%（剩餘 72.5%）')) '6f 3rd window in same Antigravity group included in tooltip'
  Assert-True ($script:bubbleTooltipText.Text.Contains('額外視窗：上次 65%（剩餘 —）')) '6f Expired 4th window in same Antigravity group flagged in tooltip'
  Assert-True ($script:bubbleTooltipText.Text.Contains('5h 上次 45%（待重置）')) '6f Expired window in other group flagged as awaiting reset'
  Assert-True ($script:bubbleTooltipText.Text.Contains('Custom Cycle 60%')) '6g Unknown window preserves custom label in tooltip'
  $script:agyQuotaGroupIndex = 1
  Update-Quota
  Assert-Equal $script:ui.Header.Text 'ANI · Claude & GPT' '6g Second group under fixed order is Claude & GPT'
  Assert-Equal $script:ui.WeekLabel.Text 'Custom Cycle' '6g Unknown window preserves custom label in UI row without weekly mislabel'
  Write-Output 'PASS: Case 6 (real quota, 3rd+ window tooltip, single-window collapse, 0% bar=0, failure state, provider isolation, expired tooltip & custom window)'

  # ------------------------------------------------------------------
  # Case 7: Built-in dragon name override from assets\characters.json
  # ------------------------------------------------------------------
  $chars = @(Get-WidgetCharacters $appDir $script:dataDir)
  $dragon = $chars | Where-Object { $_.id -eq 'gpt-dragon' } | Select-Object -First 1
  $cat = $chars | Where-Object { $_.id -eq 'gemini-cat' } | Select-Object -First 1
  Assert-Equal $dragon.name '龍娘 (Codex)' 'Built-in dragon name overridden by characters.json'
  Assert-Equal $cat.name '貓娘 (Gemini)' 'Gemini cat character present with expected name'
  Write-Output 'PASS: Case 7 (character catalog display names)'

  # ------------------------------------------------------------------
  # Case 8: Fixed 2-group order (Gemini Models -> Claude & GPT),
  # Show-Quota refresh routing (UI-2), Catgirl click infinite loop &
  # bubble click collapse/reset behavior
  # ------------------------------------------------------------------
  foreach ($fnName in @('Show-Quota', 'Show-Quote', 'Open-WidgetBubble', 'Switch-Scene', 'Hide-Quota', 'Next-Bubble', 'Click-Character', 'Set-WidgetPixelSize')) {
    $def = $ast.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $fnName }, $true)
    . ([ScriptBlock]::Create($def.Extent.Text))
  }
  $script:ui.Tail = $script:window.FindName('Tail')
  $script:ui.TailNear = $script:window.FindName('TailNear')
  function Reset-WidgetAutoQuoteSchedule {}
  function Dismiss-CompletionNotification {}
  function Get-WidgetBubbleQuote([string]$dir) { return 'Test Catgirl Quote' }
  function Fit-QuoteText {}
  function Apply-Scene {}
  function Set-AnimatedValue($el, $prop, $val) {}
  function Animate-Value($el, $prop, $val, $ms = 0, $delay = 0) {}
  function Set-BubbleState {}
  function Restart-SceneTtl([int]$ExtraMs = 0) { $script:ttlRestarts++ }
  $script:codexRefreshCalls = 0
  function Request-Refresh { $script:codexRefreshCalls++ }
  function Save-Settings { $script:settingsSaves++ }

  $script:agyQuotaCache = $null; $script:agyQuotaFileStamp = 0
  $script:characterId = 'gemini-cat'
  $script:bubbleTapAdvance = $true  # Even with bubbleTapAdvance=true, gemini-cat uses infinite cycle on body tap
  $script:collapsed = $true
  $script:ttlRestarts = 0
  $script:settingsSaves = 0
  $script:codexRefreshCalls = 0
  $script:agyRefreshCalls = 0

  # Open from collapsed -> auto-reset to Priority 1 (Gemini Models) and trigger Antigravity refresh (not Codex refresh.flag)
  $script:agyQuotaGroupIndex = 1
  Click-Character
  Assert-Equal $script:collapsed $false 'Case 8 opening from collapsed expands bubble'
  Assert-Equal $script:bubbleMode 'quota' 'Case 8 opens in quota mode'
  Assert-Equal $script:agyQuotaGroupIndex 0 'Case 8 opening from collapsed resets to group index 0'
  Assert-Equal $script:ui.Header.Text 'ANI · Gemini Models' 'Case 8 first group is Gemini Models'
  Assert-Equal $script:codexRefreshCalls 0 'Case 8 catgirl Show-Quota must not trigger Codex Request-Refresh'
  Assert-True ($script:agyRefreshCalls -ge 1) 'Case 8 catgirl Show-Quota triggers Request-AntigravityQuotaRefresh'

  # Click catgirl body -> Group 2 (Claude & GPT)
  Click-Character
  Assert-Equal $script:collapsed $false 'Case 8 remains open on group 2'
  Assert-Equal $script:bubbleMode 'quota' 'Case 8 stays in quota mode for group 2'
  Assert-Equal $script:ui.Header.Text 'ANI · Claude & GPT' 'Case 8 second click moves to Claude & GPT'

  # Click catgirl body -> 1 random quote (does NOT collapse)
  Click-Character
  Assert-Equal $script:collapsed $false 'Case 8 third click switches to quote without collapsing'
  Assert-Equal $script:bubbleMode 'quote' 'Case 8 third click enters quote mode'

  # Click catgirl body -> loops infinitely back to Group 1 (does NOT collapse)
  Click-Character
  Assert-Equal $script:collapsed $false 'Case 8 fourth click stays open and loops back to Group 1'
  Assert-Equal $script:bubbleMode 'quota' 'Case 8 fourth click returns to quota mode'
  Assert-Equal $script:agyQuotaGroupIndex 0 'Case 8 fourth click resets index to 0'
  Assert-Equal $script:ui.Header.Text 'ANI · Gemini Models' 'Case 8 fourth click shows Gemini Models again'

  # Click bubble while on Group 2 -> quote -> click bubble -> collapsed!
  Click-Character # Move to Group 2
  Assert-Equal $script:ui.Header.Text 'ANI · Claude & GPT' 'Case 8 moved to group 2 before bubble click'
  Next-Bubble
  Assert-Equal $script:collapsed $false 'Case 8 bubble click 1 moves to quote'
  Assert-Equal $script:bubbleMode 'quote' 'Case 8 bubble click 1 enters quote mode'
  Next-Bubble
  Assert-Equal $script:collapsed $true 'Case 8 bubble click 2 triggers collapse'

  # Re-open from collapsed via catgirl click -> resets back to index 0 (Gemini Models)
  Click-Character
  Assert-Equal $script:collapsed $false 'Case 8 reopen from collapsed succeeds'
  Assert-Equal $script:agyQuotaGroupIndex 0 'Case 8 reopen from collapsed resets index to 0'
  Assert-Equal $script:ui.Header.Text 'ANI · Gemini Models' 'Case 8 reopen shows Priority 1'

  # Codex character opening from collapsed still uses Request-Refresh (not Antigravity refresh)
  $script:collapsed = $true
  $script:characterId = 'gpt-dragon'
  $script:codexRefreshCalls = 0
  $script:agyRefreshCalls = 0
  Show-Quota
  Assert-Equal $script:codexRefreshCalls 1 'Case 8 Codex Show-Quota calls Request-Refresh'
  Assert-Equal $script:agyRefreshCalls 0 'Case 8 Codex Show-Quota does not call Antigravity refresh'
  Write-Output 'PASS: Case 8 (fixed 2-group order, refresh routing, open-reset, body click infinite loop & bubble collapse)'

  # Ordering stability: Gemini Models -> Claude & GPT -> any additional groups
  $extraGroup = @{ id = 'extra-pool'; displayName = 'Future Pool'; windows = @() }
  $ordered = @(Get-OrderedAgyGroups @($extraGroup, $expAgy.groups[0], $expAgy.groups[1]))
  Assert-Equal ($ordered.displayName -join ',') 'Gemini Models,Claude and GPT models,Future Pool' 'Fixed ordering places Gemini Models then Claude & GPT then extras'
  foreach ($status in @($null, @{ ok = $false; allGroups = $expAgy.groups }, @{ ok = $true; allGroups = @() })) {
    $script:status = $status
    $script:bubbleMode = 'quota'; $script:agyQuotaGroupIndex = 0
    Invoke-CatgirlCharacterTap
    Assert-Equal $script:bubbleMode 'quote' 'Empty or unavailable quota immediately advances to quote'
  }

  # Foreground auto-switching follows the companion process lifecycle.
  $script:autoSwitchByHost = $false
  $script:companionMode = $false
  $script:companionProcess = $null
  Assert-Equal (Test-DualCompanionRunning) $false 'Dual companion false when no process or runtime.json'
  Assert-Equal (Test-WidgetAutoSwitchAllowed) $false 'Disabled setting blocks foreground auto-switching'
  $script:autoSwitchByHost = $true
  $script:companionMode = $true
  Assert-Equal (Test-WidgetAutoSwitchAllowed) $false 'Companion widget never auto-switches by foreground'
  $script:companionMode = $false
  $fakeCompanion = [pscustomobject]@{ HasExited = $false }
  $fakeCompanion | Add-Member ScriptMethod Dispose {}
  $script:companionProcess = $fakeCompanion
  Assert-Equal (Test-DualCompanionRunning) $true 'Dual companion true when companionProcess active'
  Assert-Equal (Test-WidgetAutoSwitchAllowed) $false 'Active companion blocks primary widget auto-switching'
  $fakeCompanion.HasExited = $true
  Assert-Equal (Test-WidgetAutoSwitchAllowed) $true 'Primary widget can auto-switch after companion exits'
  Assert-Equal (Test-DualCompanionRunning) $false 'Dual companion false after companionProcess exits'
  $script:companionProcess = $null

  $workArea1080 = @{ Left = 0; Top = 0; Right = 1920; Bottom = 1040 }
  $placement = Get-DualCompanionPlacement 1480 500 378 378 $workArea1080 'right' 1.0
  Assert-Equal $placement.left 1246 '1080p companion is placed 234 pixels to the left of the primary'
  Assert-Equal $placement.top 500 'Companion preserves an in-bounds vertical position'

  $workArea4K = @{ Left = 0; Top = 0; Right = 3840; Bottom = 2080 }
  $placement = Get-DualCompanionPlacement 3000 1000 756 756 $workArea4K 'right' 2.0
  Assert-True ((3000 - $placement.left) -ge 440) '4K companion is placed at least 440 pixels to the left of the primary'

  $placement = Get-DualCompanionPlacement 10 500 378 378 $workArea1080 'right' 1.0
  Assert-Equal $placement.left 244 'Near the left edge, the companion flips to the right'

  $placement = Get-DualCompanionPlacement 1532 500 378 378 $workArea1080 'left' 1.0
  Assert-Equal $placement.left 1298 'Near the right edge, the companion flips to the left'

  $placement = Get-DualCompanionPlacement 1480 -50 378 378 $workArea1080
  Assert-Equal $placement.top 0 'Companion top is clamped to the top of the work area'
  $placement = Get-DualCompanionPlacement 1480 1200 378 378 $workArea1080
  Assert-Equal $placement.top 662 'Companion bottom is clamped to the bottom of the work area'

  $companionDir = Join-Path $testRoot 'companion-startup'
  $null = New-Item -ItemType Directory -Path $companionDir
  $startupAt = 1700000000000
  Write-DualCompanionStartupFiles -CompanionDir $companionDir -CompSettings @{ collapsed = $true; side = 'left' } -NowMs $startupAt
  $settingsPath = Join-Path $companionDir 'settings.json'
  $requestPath = Join-Path $companionDir 'display-request.json'
  $settings = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
  $request = Get-Content -LiteralPath $requestPath -Raw -Encoding UTF8 | ConvertFrom-Json
  Assert-Equal $settings.collapsed $true 'Companion starts collapsed'
  Assert-Equal $settings.side 'left' 'Companion settings preserve the inherited side'
  Assert-Equal $request.mode 'quota' 'Companion requests the quota bubble after startup'
  Assert-True (-not [string]::IsNullOrWhiteSpace($request.nonce)) 'Startup display request has a nonce'
  Assert-Equal $request.at $startupAt 'Startup display request has the supplied timestamp'
  Assert-Equal ([IO.File]::ReadAllBytes($settingsPath)[0]) 0x7B 'Companion settings JSON starts with an opening brace without a BOM'
  Assert-Equal ([IO.File]::ReadAllBytes($requestPath)[0]) 0x7B 'Companion display request JSON starts with an opening brace without a BOM'
  Write-Output 'PASS: Dual companion placement and startup files'

  & {
    $companionDir = Join-Path $script:config.dataDir 'companion-state'
    $null = New-Item -ItemType Directory -Path $companionDir -Force
    $stopFlag = Join-Path $companionDir 'stop.flag'

    function Stop-VerifiedWidgetProcess([string]$StateDir, [int]$WaitMs) {
      $script:companionProcess.Calls.Add("verify:$WaitMs")
      $script:companionProcess.VerifiedStateDir = $StateDir
      $script:companionProcess.HasExited = $script:companionProcess.ExitAt -eq 'verify'
      return $script:companionProcess.HasExited
    }

    foreach ($case in @(
      @{ ExitAt = 'wait'; Calls = 'wait:600,dispose' }
      @{ ExitAt = 'verify'; Calls = 'wait:600,verify:400,dispose' }
      @{ ExitAt = 'kill'; Calls = 'wait:600,verify:400,kill,dispose' }
    )) {
      Remove-Item -LiteralPath $stopFlag -ErrorAction SilentlyContinue
      $process = [pscustomobject]@{
        HasExited = $false
        ExitAt = $case.ExitAt
        Calls = [Collections.Generic.List[string]]::new()
        StopFlag = $stopFlag
        FlagAtWait = $null
        VerifiedStateDir = $null
      }
      $process | Add-Member ScriptMethod WaitForExit {
        param([int]$WaitMs)
        $this.Calls.Add("wait:$WaitMs")
        $this.FlagAtWait = [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes($this.StopFlag))
        $this.HasExited = $this.ExitAt -eq 'wait'
        return $this.HasExited
      }
      $process | Add-Member ScriptMethod Kill { $this.Calls.Add('kill'); $this.HasExited = $true }
      $process | Add-Member ScriptMethod Dispose { $this.Calls.Add('dispose') }
      $script:companionProcess = $process

      $beforeStop = [DateTime]::UtcNow
      Assert-Equal (Stop-DualCompanionProcess -CompanionDir $companionDir) $true 'Tracked companion was handled'
      Assert-Equal ($process.Calls -join ',') $case.Calls "Shutdown sequence when companion exits at $($case.ExitAt)"
      Assert-True ($null -eq $script:companionProcess) 'Shutdown clears the process handle'
      $timestamp = [DateTime]::MinValue
      Assert-True ([DateTime]::TryParseExact($process.FlagAtWait, 'o', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$timestamp)) 'Wait sees an ISO timestamp in stop.flag with no UTF-8 BOM'
      Assert-True ($timestamp.Kind -eq [DateTimeKind]::Utc -and $timestamp -ge $beforeStop -and $timestamp -le [DateTime]::UtcNow) 'stop.flag contains the current UTC time'
      if ($case.ExitAt -ne 'wait') {
        Assert-Equal $process.VerifiedStateDir $companionDir 'Verified stop uses the companion state directory'
      }
    }
    Write-Output 'PASS: Dual companion graceful shutdown and fallback'
  }

  & {
    function New-Item { throw 'Toggle unexpectedly reached companion startup' }

    $originalWindow = $script:window
    $companionWindow = [pscustomobject]@{ CloseCount = 0 }
    $companionWindow | Add-Member ScriptMethod Close { $this.CloseCount++ }
    try {
      $script:window = $companionWindow
      $script:companionMode = $true
      Toggle-DualCompanionWindow
      Assert-Equal $companionWindow.CloseCount 1 'Companion toggle closes its own window'
      Assert-True ($null -eq $script:companionProcess) 'Companion toggle leaves no new process'
    } finally {
      $script:window = $originalWindow
      $script:companionMode = $false
    }
    Write-Output 'PASS: Dual companion self-close'

    function Test-DualCompanionRunning { return $true }
    $stopRequests = [Collections.Generic.List[object]]::new()
    function Stop-DualCompanionProcess([string]$CompanionDir, [int]$WaitMs) {
      $stopRequests.Add(@{ Directory = $CompanionDir; WaitMs = $WaitMs })
      return $true
    }

    Toggle-DualCompanionWindow
    Assert-Equal $stopRequests.Count 1 'Primary toggle handles an orphan without a process handle'
    Assert-Equal $stopRequests[0].Directory (Join-Path $script:config.dataDir 'companion-state') 'Orphan stop uses the companion state directory'
    Assert-Equal $stopRequests[0].WaitMs 600 'Orphan toggle requests a 600 ms wait'
    Assert-True ($null -eq $script:companionProcess) 'Orphan toggle leaves no new process'
    Write-Output 'PASS: Dual companion orphan toggle-off'
  }

  Add-Type -AssemblyName System.Windows.Forms
  $native = $ast.Find({ param($node)
    $node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Add-Type' -and
      $node.Extent.Text.Contains('class GptWidgetNative')
  }, $true)
  . ([ScriptBlock]::Create($native.Extent.Text))
  $script:widgetHandle = [Windows.Interop.WindowInteropHelper]::new($script:window).EnsureHandle()
  # Verify UI-3: Set-WidgetPixelSize resolves HwndSource TransformToDevice before Show()
  $script:designWidth = 378; $script:designHeight = 378; $script:displayScale = 1.0
  $ensureDpi = [GptWidgetNative]::GetDpiForWindow($script:widgetHandle) / 96.0
  if ($ensureDpi -le 0) { $ensureDpi = 1.0 }
  $null = Set-WidgetPixelSize $ensureDpi
  Assert-True ([Math]::Abs($script:window.Width - 378.0) -lt 0.5) 'Set-WidgetPixelSize uses HwndSource DPI matrix before Show()'
  $before = New-Object GptWidgetNative+Rect
  Assert-True ([GptWidgetNative]::GetWindowRect($script:widgetHandle, [ref]$before)) 'Fixture has a window rectangle'
  function Get-WidgetPlacementDpi { 1 }
  $script:designWidth = $before.Right - $before.Left
  $script:designHeight = $before.Bottom - $before.Top
  $script:displayScale = 1
  $script:alertPinEnabled = $true
  $script:followHost = $true; $script:desktopLeft = 47; $script:desktopTop = 83
  $script:desktopTopmost = $true; $script:window.Topmost = $false
  $script:alertLeft = 100000; $script:alertTop = 100000
  $area = [Windows.Forms.Screen]::FromPoint([Drawing.Point]::new(100000, 100000)).WorkingArea
  Enter-PinnedAlertPosition
  $rect = New-Object GptWidgetNative+Rect
  $null = [GptWidgetNative]::GetWindowRect($script:widgetHandle, [ref]$rect)
  Assert-Equal $rect.Left ([Math]::Max($area.Left, $area.Right - $script:designWidth)) 'Pinned X clamped to selected monitor'
  Assert-Equal $rect.Top ([Math]::Max($area.Top, $area.Bottom - $script:designHeight)) 'Pinned Y clamped to selected monitor'
  Assert-True ($script:followHost -and $script:desktopLeft -eq 47 -and $script:desktopTop -eq 83) 'Pin leaves placement settings intact'
  $script:desktopLeft = 99
  Exit-PinnedAlertPosition
  $null = [GptWidgetNative]::GetWindowRect($script:widgetHandle, [ref]$rect)
  Assert-Equal $rect.Left $before.Left 'Previous X restored'
  Assert-Equal $rect.Top $before.Top 'Previous Y restored'
  Assert-True (!$script:window.Topmost -and $script:desktopTopmost) 'Actual prior Topmost restored'
  Assert-Equal $script:desktopLeft 99 'Unpin preserves settings changed during the alert'
  $script:window.Close()

  $trackingDef = $ast.Find({
    param($node)
    $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Test-WidgetForegroundHostTrackingNeeded'
  }, $true)
  . ([ScriptBlock]::Create($trackingDef.Extent.Text))
  $trackingCases = @(
    @($false, $false, $false, $false),
    @($false, $false, $true,  $false),
    @($false, $true,  $false, $true),
    @($false, $true,  $true,  $false),
    @($true,  $false, $false, $true),
    @($true,  $false, $true,  $true),
    @($true,  $true,  $false, $true),
    @($true,  $true,  $true,  $true)
  )
  foreach ($case in $trackingCases) {
    $script:followHost, $script:autoSwitchByHost, $script:companionMode, $expectedTracking = $case
    Assert-Equal (Test-WidgetForegroundHostTrackingNeeded) $expectedTracking "Foreground tracking with followHost=$script:followHost, autoSwitchByHost=$script:autoSwitchByHost, companionMode=$script:companionMode"
  }

  Write-Output 'ALL ANI-BRIDGE REGRESSION TESTS PASSED'
} finally {
  if (Test-Path -LiteralPath $testRoot) {
    Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
  }
}
