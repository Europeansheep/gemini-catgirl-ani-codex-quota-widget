$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

$appDir = Split-Path $PSScriptRoot -Parent
$script:appDir = $appDir

. (Join-Path $appDir 'runtime\ani-bridge.ps1')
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
  $script:completionNotificationsEnabled = $true
  $script:completionReceived = 0
  $script:completionPending = $false
  $script:lastCompletionSource = $null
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

  # ------------------------------------------------------------------
  # Case 6: Real Antigravity quota rendering, single-window collapse,
  # 0% bar=0, failure state, and Codex <-> Gemini tooltip isolation
  # ------------------------------------------------------------------
  $widgetSource = [IO.File]::ReadAllText((Join-Path $appDir 'widget.ps1'), [Text.UTF8Encoding]::new($false))
  $tokens = $null; $parseErrors = $null
  $ast = [Management.Automation.Language.Parser]::ParseInput($widgetSource, [ref]$tokens, [ref]$parseErrors)
  Assert-Equal $parseErrors.Count 0 'widget.ps1 has zero syntax errors'
  foreach ($fnName in @('Reset-Label', 'Format-ResetTime', 'Format-ResetDisplay', 'Get-QuotaWindowLabel', 'Get-QuotaRows', 'Set-ResetTimeMode', 'Update-BubbleTooltip', 'Update-Quota')) {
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
        id = 'gemini-4-argon'
        displayName = 'Gemini 4 Argon'
        description = 'Argon separate weekly quota'
        windows = @(
          @{ id = 'week'; label = '每週'; minutes = 10080; remaining = 0; used = 100; resetsAt = $nowSec + 172800 }
        )
      }
    )
  }
  [IO.File]::WriteAllText($mockAgyPath, ($mockAgy | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))

  # Prevent actual node spawn in unit test
  function Request-AntigravityQuotaRefresh { param([switch]$Force, [switch]$Sync) return $false }

  # 6a: Dual-window Gemini Models
  Reset-BridgeTestState
  $script:characterId = 'gemini-cat'
  $script:agyQuotaOrder = 'gemini-first'
  $script:agyQuotaGroupIndex = 0
  $script:agyQuotaSyncAttempted = $true
  Update-Quota
  Assert-Equal $script:ui.Header.Text 'ANI · Gemini Models' '6a Header reflects Gemini Models'
  Assert-Equal $script:ui.ShortRow.Visibility ([Windows.Visibility]::Visible) '6a ShortRow visible'
  Assert-Equal $script:ui.WeekRow.Visibility ([Windows.Visibility]::Visible) '6a WeekRow visible'
  Assert-Equal $script:ui.ShortLeft.Text '93.7%' '6a Real 5h percentage'
  Assert-Equal $script:ui.WeekLeft.Text '96.9%' '6a Real weekly percentage'
  Assert-True ([Math]::Abs($script:ui.ShortBar.Width - (184 * 93.7 / 100.0)) -lt 0.5) '6a Proportional ShortBar width'
  Assert-True ($script:bubbleTooltipText.Text.Contains('近期對話統計（非額度）')) '6a Tooltip marks activity stats as non-quota'
  Assert-True ($script:bubbleTooltipText.Text.Contains('Gemini 4 Argon：每週 0%')) '6a Tooltip includes other Antigravity groups'

  # 6b + 6c (0% bar width = 0, single window Argon collapses ShortRow without fabricating 5h)
  $script:agyQuotaGroupIndex = 1
  Update-Quota
  Assert-Equal $script:ui.Header.Text 'ANI · Gemini 4 Argon' '6b Header reflects Gemini 4 Argon'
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

  # 6f: Expired window in other Antigravity groups marks 待重置 + custom unknown window preserves label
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
        id = 'gemini-4-argon'
        displayName = 'Gemini 4 Argon'
        description = 'Argon separate weekly quota'
        windows = @(
          @{ id = 'week'; label = '每週'; minutes = 10080; remaining = 80; used = 20; resetsAt = $nowSec + 86400 }
        )
      },
      @{
        id = 'gemini-models'
        displayName = 'Gemini Models'
        description = 'Gemini Models'
        windows = @(
          @{ id = '5h'; label = '5 小時'; minutes = 300; remaining = 55; used = 45; resetsAt = $nowSec - 120 },
          @{ id = 'custom'; label = 'Custom Cycle'; minutes = $null; remaining = 60; used = 40; resetsAt = $nowSec + 3600 }
        )
      },
      @{
        id = 'claude-and-gpt-models'
        displayName = 'Claude and GPT models'
        description = 'Claude and GPT models'
        windows = @(
          @{ id = '5h'; label = '5 小時'; minutes = 300; remaining = 90; used = 10; resetsAt = $nowSec + 1800 }
        )
      }
    )
  }
  [IO.File]::WriteAllText($mockAgyPath, ($expAgy | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
  $script:agyQuotaCache = $null; $script:agyQuotaFileStamp = 0; $script:agyQuotaOrder = 'argon-first'; $script:agyQuotaGroupIndex = 0
  Update-Quota
  Assert-Equal $script:ui.Header.Text 'ANI · Gemini 4 Argon' '6f argon-first puts Argon at index 0'
  Assert-True ($script:bubbleTooltipText.Text.Contains('5h 上次 45%（待重置）')) '6f Expired window in other group flagged as awaiting reset'
  Assert-True ($script:bubbleTooltipText.Text.Contains('Custom Cycle 60%')) '6g Unknown window preserves custom label in tooltip'
  $script:agyQuotaGroupIndex = 1
  Update-Quota
  Assert-Equal $script:ui.Header.Text 'ANI · Gemini Models' '6g Second group under argon-first is Gemini Models'
  Assert-Equal $script:ui.WeekLabel.Text 'Custom Cycle' '6g Unknown window preserves custom label in UI row without weekly mislabel'
  Write-Output 'PASS: Case 6 (real quota, single-window collapse, 0% bar=0, failure state, provider isolation, expired tooltip & custom window)'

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
  # Case 8: Quota priority order (argon-first vs gemini-first) + Catgirl
  # click infinite loop & bubble click collapse/reset behavior
  # ------------------------------------------------------------------
  foreach ($fnName in @('Show-Quota', 'Show-Quote', 'Open-WidgetBubble', 'Switch-Scene', 'Hide-Quota', 'Next-Bubble', 'Click-Character')) {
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
  function Request-Refresh {}
  function Save-Settings { $script:settingsSaves++ }

  $script:agyQuotaCache = $null; $script:agyQuotaFileStamp = 0
  $script:characterId = 'gemini-cat'
  $script:bubbleTapAdvance = $true  # Even with bubbleTapAdvance=true, gemini-cat uses infinite cycle on body tap
  $script:collapsed = $true
  $script:ttlRestarts = 0
  $script:settingsSaves = 0

  # Test Argon-First order: Argon -> Gemini Models -> Claude & GPT -> Quote -> Argon (never collapses on body click)
  Set-AgyQuotaOrder 'argon-first'
  Assert-Equal $script:agyQuotaOrder 'argon-first' 'Case 8 order set to argon-first'

  # Open from collapsed -> auto-reset to Priority 1 (Gemini 4 Argon)
  $script:agyQuotaGroupIndex = 2
  Click-Character
  Assert-Equal $script:collapsed $false 'Case 8 opening from collapsed expands bubble'
  Assert-Equal $script:bubbleMode 'quota' 'Case 8 opens in quota mode'
  Assert-Equal $script:agyQuotaGroupIndex 0 'Case 8 opening from collapsed resets to group index 0'
  Assert-Equal $script:ui.Header.Text 'ANI · Gemini 4 Argon' 'Case 8 first group under argon-first is Gemini 4 Argon'

  # Click catgirl body -> Group 2 (Gemini Models)
  Click-Character
  Assert-Equal $script:collapsed $false 'Case 8 remains open on group 2'
  Assert-Equal $script:bubbleMode 'quota' 'Case 8 stays in quota mode for group 2'
  Assert-Equal $script:ui.Header.Text 'ANI · Gemini Models' 'Case 8 second click moves to Gemini Models'

  # Click catgirl body -> Group 3 (Claude & GPT)
  Click-Character
  Assert-Equal $script:collapsed $false 'Case 8 remains open on group 3'
  Assert-Equal $script:bubbleMode 'quota' 'Case 8 stays in quota mode for group 3'
  Assert-Equal $script:ui.Header.Text 'ANI · Claude & GPT' 'Case 8 third click moves to Claude & GPT'

  # Click catgirl body -> 1 random quote (does NOT collapse)
  Click-Character
  Assert-Equal $script:collapsed $false 'Case 8 fourth click switches to quote without collapsing'
  Assert-Equal $script:bubbleMode 'quote' 'Case 8 fourth click enters quote mode'

  # Click catgirl body -> loops infinitely back to Group 1 (does NOT collapse)
  Click-Character
  Assert-Equal $script:collapsed $false 'Case 8 fifth click stays open and loops back to Group 1'
  Assert-Equal $script:bubbleMode 'quota' 'Case 8 fifth click returns to quota mode'
  Assert-Equal $script:agyQuotaGroupIndex 0 'Case 8 fifth click resets index to 0'
  Assert-Equal $script:ui.Header.Text 'ANI · Gemini 4 Argon' 'Case 8 fifth click shows Gemini 4 Argon again'

  # Click bubble while on Group 2 -> quote -> click bubble -> collapsed!
  Click-Character # Move to Group 2
  Assert-Equal $script:ui.Header.Text 'ANI · Gemini Models' 'Case 8 moved to group 2 before bubble click'
  Next-Bubble
  Assert-Equal $script:collapsed $false 'Case 8 bubble click 1 moves to quote'
  Assert-Equal $script:bubbleMode 'quote' 'Case 8 bubble click 1 enters quote mode'
  Next-Bubble
  Assert-Equal $script:collapsed $true 'Case 8 bubble click 2 triggers collapse'

  # Re-open from collapsed via catgirl click -> resets back to index 0 (Gemini 4 Argon)
  Click-Character
  Assert-Equal $script:collapsed $false 'Case 8 reopen from collapsed succeeds'
  Assert-Equal $script:agyQuotaGroupIndex 0 'Case 8 reopen from collapsed resets index to 0'
  Assert-Equal $script:ui.Header.Text 'ANI · Gemini 4 Argon' 'Case 8 reopen shows Priority 1'

  # Switch to Gemini Standard Priority ('gemini-first'): Gemini Models -> Gemini 4 Argon -> Claude & GPT
  Set-AgyQuotaOrder 'gemini-first'
  Assert-Equal $script:ui.Header.Text 'ANI · Gemini Models' 'Case 8 gemini-first puts Gemini Models at Priority 1'
  Click-Character
  Assert-Equal $script:ui.Header.Text 'ANI · Gemini 4 Argon' 'Case 8 gemini-first puts Gemini 4 Argon at Priority 2'
  Click-Character
  Assert-Equal $script:ui.Header.Text 'ANI · Claude & GPT' 'Case 8 gemini-first puts Claude & GPT at Priority 3'
  Write-Output 'PASS: Case 8 (priority order selector, open-reset, body click infinite loop & bubble collapse)'

  Write-Output 'ALL ANI-BRIDGE REGRESSION TESTS PASSED'
} finally {
  if (Test-Path -LiteralPath $testRoot) {
    Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
  }
}
