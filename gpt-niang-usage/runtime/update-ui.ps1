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
  $script:updateCleanupProcess=$null
  $script:updateCleanupChecked=$false
  $script:updateCleanupAt=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()+30000
}
function Open-WidgetReleasePage {
  Start-Process 'https://github.com/Europeansheep/gemini-catgirl-ani-codex-quota-widget/releases'
}
function Test-WidgetUpdateEditor {
  return [bool]($script:audioDialogOpen -or ($script:quoteEditor -and $script:quoteEditor.IsVisible) -or ($script:colorTriggerEditor -and $script:colorTriggerEditor.IsVisible) -or ($script:characterGallery -and $script:characterGallery.IsVisible))
}
function Update-WidgetUpdateMenu {
  if(!$script:settingsMenuUi.UpdateVersion){return}
  $script:settingsMenuUi.UpdateVersion.Header='當前版本：'+$script:config.version+$(if($script:config.localBuild){' · 本機修訂 '+$script:config.localBuild})
  $state=Read-WidgetUpdateJson (Join-Path $script:dataDir 'update-status.json')
  $script:settingsMenuUi.UpdateStatus.Header.Text=if($state.phase-eq 'cleanup-failed'){'舊版更新檔案清理未完成'}else{'請從 GitHub Releases 手動下載新版。'}
  $script:settingsMenuUi.UpdateStatus.ToolTip=if($state.phase-eq 'cleanup-failed'){$state.message}else{$null}
}
function Tick-WidgetUpdater([long]$Now) {
  if($script:companionMode){return}
  if($script:updateCleanupProcess -and $script:updateCleanupProcess.HasExited){
    if($script:updateCleanupProcess.ExitCode-ne 0){
      Write-WidgetSupervisorJson (Join-Path $script:dataDir 'update-status.json') @{phase='cleanup-failed';message='舊版更新檔案清理程序異常結束。'}
    }
    $script:updateCleanupProcess.Dispose()
    $script:updateCleanupProcess=$null
    if($script:context.IsOpen){Update-WidgetUpdateMenu}
  }
  if($script:updateCleanupChecked -or $Now-lt $script:updateCleanupAt){return}
  $script:updateCleanupChecked=$true
  if(!$script:config.nodePath -or !(Test-WidgetUpdaterBound)){return}
  $info=New-Object Diagnostics.ProcessStartInfo
  $info.FileName=$script:config.nodePath
  $info.Arguments='"'+(Join-Path $script:appDir 'runtime\update.mjs')+'" "'+$script:configPath+'" cleanup'
  $info.UseShellExecute=$false;$info.CreateNoWindow=$true
  $process=New-Object Diagnostics.Process;$process.StartInfo=$info
  try{if(!$process.Start()){throw 'Update cleanup process did not start.'};$script:updateCleanupProcess=$process}
  catch{$process.Dispose();Write-WidgetSupervisorJson (Join-Path $script:dataDir 'update-status.json') @{phase='cleanup-failed';message=$_.Exception.Message}}
}
