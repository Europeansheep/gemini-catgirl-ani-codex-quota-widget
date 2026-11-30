function Test-WidgetUpdaterBound {
  if($script:companionMode){return $false}
  if(!(Get-Command Get-WidgetUpdateAgentDir -ErrorAction SilentlyContinue)){return $true}
  try{
    $agentDir=Get-WidgetUpdateAgentDir
    if(!$agentDir){return $false}
    $bindingFile=Join-Path $agentDir 'binding.json'
    if(!(Test-Path -LiteralPath $bindingFile)){return $false}
    $binding=Read-WidgetUpdateJson $bindingFile
    if(!$binding -or !$binding.appDir -or !$binding.dataDir -or !$script:appDir -or !$script:dataDir){return $false}
    return ([IO.Path]::GetFullPath([string]$binding.appDir).TrimEnd('\') -ieq [IO.Path]::GetFullPath([string]$script:appDir).TrimEnd('\')) -and
           ([IO.Path]::GetFullPath([string]$binding.dataDir).TrimEnd('\') -ieq [IO.Path]::GetFullPath([string]$script:dataDir).TrimEnd('\'))
  }catch{return $false}
}
function Initialize-WidgetUpdater {
  $script:updateProcess=$null;$script:updateLastTick=0;$script:updateStartedAt=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds();$script:updateCleanupChecked=$false
  if($script:companionMode){$script:autoUpdate=$false;return}
  $preferences=Read-WidgetUpdateJson (Join-Path $script:dataDir 'update-preferences.json')
  $script:autoUpdate=!($preferences -and $preferences.automatic-eq $false)
  if(!(Test-WidgetUpdaterBound)){
    Write-WidgetSupervisorJson (Join-Path $script:dataDir 'update-status.json') @{phase='source';message='鏡像／源碼目錄不啟用原版自動覆寫更新';nextCheckAt=([DateTimeOffset]::UtcNow.AddDays(1).ToUnixTimeMilliseconds())}
  }
}
function Test-WidgetUpdateEditor {
  return [bool]($script:audioDialogOpen -or ($script:quoteEditor -and $script:quoteEditor.IsVisible) -or ($script:colorTriggerEditor -and $script:colorTriggerEditor.IsVisible) -or ($script:characterGallery -and $script:characterGallery.IsVisible))
}
function Start-WidgetUpdate([string]$Mode='manual') {
  if($script:companionMode){return}
  if($script:updateProcess){if(!$script:updateProcess.HasExited){return};$script:updateProcess.Dispose();$script:updateProcess=$null}
  if(!(Test-WidgetUpdaterBound)){
    if($Mode-ne 'cleanup'){
      Write-WidgetSupervisorJson (Join-Path $script:dataDir 'update-status.json') @{phase='source';message='鏡像／源碼目錄不啟用原版自動覆寫更新';nextCheckAt=([DateTimeOffset]::UtcNow.AddDays(1).ToUnixTimeMilliseconds())}
      Update-WidgetUpdateMenu
    }
    return
  }
  if($Mode-eq 'manual' -and (Test-WidgetUpdateEditor)){
    [Windows.MessageBox]::Show($script:window,'請先儲存並關閉編輯視窗，再檢查更新。','GPT 娘更新')|Out-Null;return
  }
  if(!$script:config.nodePath){return}
  $info=New-Object Diagnostics.ProcessStartInfo
  $info.FileName=$script:config.nodePath
  $info.Arguments='"'+(Join-Path $script:appDir 'runtime\update.mjs')+'" "'+$script:configPath+'" '+$Mode
  $info.UseShellExecute=$false;$info.CreateNoWindow=$true
  $process=New-Object Diagnostics.Process;$process.StartInfo=$info
  try{if(!$process.Start()){throw 'Updater process did not start.'};$script:updateProcess=$process}
  catch{$process.Dispose();Write-WidgetSupervisorJson (Join-Path $script:dataDir 'update-status.json') @{phase='failed';message=$_.Exception.Message;nextCheckAt=[DateTimeOffset]::UtcNow.AddDays(1).ToUnixTimeMilliseconds()}}
}
function Set-WidgetAutomaticUpdate([bool]$Enabled) {
  $script:autoUpdate=$Enabled
  Write-WidgetSupervisorJson (Join-Path $script:dataDir 'update-preferences.json') @{automatic=$Enabled}
  if($Enabled){Start-WidgetUpdate 'automatic-enabled'}
  Update-WidgetUpdateMenu
}
function Update-WidgetUpdateMenu {
  if(!$script:settingsMenuUi.UpdateVersion){return}
  $script:settingsMenuUi.UpdateVersion.Header='當前版本：'+$script:config.version+$(if($script:config.localBuild){' · 本機修訂 '+$script:config.localBuild})
  $script:settingsMenuUi.AutoUpdate.IsChecked=$script:autoUpdate
  if($script:companionMode){
    $script:settingsMenuUi.AutoUpdate.IsEnabled=$false
    $script:settingsMenuUi.UpdateStatus.Header.Text='雙開副視窗不執行更新檢查'
    $script:settingsMenuUi.UpdateStatus.ToolTip='請在主視窗查看版本狀態'
    return
  }
  $state=Read-WidgetUpdateJson (Join-Path $script:dataDir 'update-status.json')
  $label=switch($state.phase){
    'checking' {'正在檢查正式版…'}
    'downloading' {'正在下載：'+[Math]::Round([double]$state.bytes/1MB,1)+' MiB'}
    'waiting' {'已校驗，等待桌寵空閑'}
    'installing' {'正在安裝更新…'}
    'updated' {'已更新至 '+$state.version}
    'rolled-back' {'更新失敗，已恢復上一版'}
    'failed' {'更新失敗：'+$state.message}
    'source' {'鏡像／源碼目錄請手動同步更新'}
    'rate-limited' {'GitHub 限流，稍後再檢查'}
    'current' {'已是最新正式版'}
    'cancelled' {'自動更新已關閉'}
    default {'自動檢查正式版，每 24 小時一次'}
  }
  $script:settingsMenuUi.UpdateStatus.Header.Text=$label
  $script:settingsMenuUi.UpdateStatus.ToolTip=$state.message
}
function Tick-WidgetUpdater([long]$Now) {
  if($script:companionMode){return}
  if($Now-$script:updateLastTick-lt 1000){return};$script:updateLastTick=$Now
  Write-WidgetSupervisorJson (Join-Path $script:dataDir 'update-idle.json') @{at=$Now;pid=$PID;editor=(Test-WidgetUpdateEditor);menu=[bool]$script:context.IsOpen;drag=[bool]$script:drag}
  if($script:updateProcess -and $script:updateProcess.HasExited){
    if($script:updateProcess.ExitCode-ne 0){Write-WidgetSupervisorJson (Join-Path $script:dataDir 'update-status.json') @{phase='failed';message='更新處理程序異常退出，請檢查安裝配置後再重試。';nextCheckAt=$Now+86400000}}
    $script:updateProcess.Dispose();$script:updateProcess=$null
  }
  $state=Read-WidgetUpdateJson (Join-Path $script:dataDir 'update-status.json')
  # Cleanup is independent of the preference to check for new releases.
  if(!$script:updateCleanupChecked -and $Now-ge $script:updateStartedAt+30000 -and !$script:updateProcess){
    $script:updateCleanupChecked=$true;Start-WidgetUpdate 'cleanup'
  }
  if($script:autoUpdate -and $Now-ge $script:updateStartedAt+30000 -and $Now-ge [long]$state.nextCheckAt -and $state.phase-ne 'source'){Start-WidgetUpdate 'automatic'}
  if($script:context.IsOpen){Update-WidgetUpdateMenu}
}
