$ErrorActionPreference='Stop'
if($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_REPOSITORY -ne 'xydadada/cockpit-tools' -or $env:GITHUB_REF -ne 'refs/heads/codex/edge-flyout-734d0af1'){throw 'Hosted fork QA only'}
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class Flyout {
 [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
 [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr hwnd, uint flags);
 public static bool OwnsFocus(IntPtr main,uint pid) {
   IntPtr front=GetForegroundWindow(); uint actual;
   return GetWindowThreadProcessId(front,out actual)!=0 && actual==pid && (main==front || GetAncestor(front,3)==main);
 }
 [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
 [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr handle);
}
'@
$edge=Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe'
$profile=Join-Path $env:RUNNER_TEMP ('edge-flyout-'+[guid]::NewGuid().ToString('N'))
$marker=Join-Path $env:RUNNER_TEMP 'edge-flyout-state'
if((Test-Path $marker) -or (Get-Process -Name msedge -ErrorAction SilentlyContinue)){throw 'Expect fresh hosted desktop'}
$version=(Get-Item -LiteralPath $edge).VersionInfo.ProductVersion
Write-Host "Installed Edge $version, mode $env:QA_MODE, overlay $env:QA_OVERLAY"
if(@(Get-NetFirewallProfile|Where-Object {!$_.Enabled}).Count){throw 'Firewall not active'}
$null=New-NetFirewallRule -DisplayName 'Isolated Edge test' -Direction Outbound -Action Block -Program $edge -Profile Any -Enabled True
$provider=Start-Process -FilePath (Get-Command node).Source -ArgumentList '.github/ci/edge-flyout.cjs' -WindowStyle Hidden -PassThru
try{
  for($i=0;$i -lt 60 -and !(Test-Path $marker);$i++){Start-Sleep -Milliseconds 100}
  if([IO.File]::ReadAllText($marker) -ne 'ready'){throw 'Server unavailable'}
  $spec=[Diagnostics.ProcessStartInfo]::new($edge)
  $spec.UseShellExecute=$false
  foreach($arg in @("--user-data-dir=$profile",'--no-first-run','--force-renderer-accessibility','--disable-background-networking','--no-proxy-server','--new-window')){$spec.ArgumentList.Add($arg)}
  if($env:QA_MODE -eq 'private'){$spec.ArgumentList.Add('--inprivate')}
  $spec.ArgumentList.Add('http://127.0.0.1:18771/qa/')
  $proc=[Diagnostics.Process]::Start($spec)
  for($i=0;$i -lt 100;$i++){
    $proc.Refresh()
    if($proc.HasExited -or $proc.Path -ine $edge){throw 'Unexpected owner'}
    if($proc.MainWindowHandle -ne [IntPtr]::Zero -and $proc.MainWindowTitle -match 'Cockpit · (Opening sign-in|正在打开登录页)'){break}
    Start-Sleep -Milliseconds 150
  }
  if($i -eq 100){throw 'Missing fixed page title'}
  $handle=$proc.MainWindowHandle
  $window=[Windows.Automation.AutomationElement]::FromHandle($handle)
  if($window.Current.ProcessId -ne $proc.Id){throw 'Wrong window'}
  function Assert-LocalBrowser {
    $proc.Refresh()
    $own=[Flyout]::OwnsFocus($handle,$proc.Id)
    $title=$window.Current.Name -match 'Cockpit · (Opening sign-in|正在打开登录页)'
    Write-Host "QA target correct title=$title ownsForeground=$own sameHandle=$($proc.MainWindowHandle -eq $handle) foregroundMain=$([Flyout]::GetForegroundWindow() -eq $handle)"
    if($proc.HasExited -or $proc.Path -ine $edge -or !$own -or !$title){throw 'Unexpected foreground'}
  }
  $null=[Flyout]::SetForegroundWindow($handle)
  Start-Sleep -Milliseconds 2000
  Assert-LocalBrowser
  $keys=if($env:QA_OVERLAY -eq 'find'){'^f'}else{'^l'}
  [Windows.Forms.SendKeys]::SendWait($keys)
  Start-Sleep -Milliseconds 500
  if($env:QA_OVERLAY -eq 'find'){
    if([Flyout]::GetForegroundWindow() -eq $handle){
      Assert-LocalBrowser
      [Windows.Forms.SendKeys]::SendWait($keys)
      Start-Sleep -Milliseconds 450
    }
    $flyout=[Flyout]::GetForegroundWindow()
    if($flyout -eq $handle -or ![Flyout]::OwnsFocus($handle,$proc.Id)){throw 'Find did not get focus'}
    Write-Host 'QA confirmed an Edge-owned flyout held foreground'
  }
  $hold=[Diagnostics.Stopwatch]::StartNew()
  while($hold.Elapsed.TotalSeconds -lt 9) {
    if($env:QA_OVERLAY -eq 'find' -and [Flyout]::GetForegroundWindow() -ne $flyout){throw 'Edge released Find before the test dismissed it'}
    if([IO.File]::ReadAllText($marker) -ne 'waiting'){throw 'Redirect while held'}
    Start-Sleep -Milliseconds 175
  }
  if([IO.File]::ReadAllText($marker) -cne 'waiting'){throw 'Unexpected early navigation'}
  Assert-LocalBrowser
  $condition=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty,[Windows.Automation.ControlType]::Button)
  for($try=0;$try -lt 12;$try++){
    $resume=@($window.FindAll([Windows.Automation.TreeScope]::Descendants,$condition)|Where-Object { $_.Current.Name -match '^(Continue sign-in|继续登录)$' -and !$_.Current.IsOffscreen })
    if($resume.Count -eq 1){break}
    Start-Sleep -Milliseconds 300
  }
  if($resume.Count -ne 1){
    $all=@($window.FindAll([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.Condition]::TrueCondition))
    $counts=$all|ForEach-Object {$_.Current.ControlType.ProgrammaticName}|Group-Object|ForEach-Object {"$($_.Name)=$($_.Count)"}
    Write-Host "QA controls $($counts -join ',')"
    foreach($item in $all){
      if($item.Current.Name -match 'Continue sign-in|继续登录|Return to the page|请先处理|Request expires|本次请求|Keep this tab|请保持此标签页'){
        Write-Host "QA launch $($item.Current.ControlType.ProgrammaticName) offscreen=$($item.Current.IsOffscreen) button=$($item.Current.Name -match 'Continue sign-in|继续登录')"
      }
    }
    throw 'No visible recovery button'
  }
  Write-Host 'PASS visible launch waited without redirect and offered a recovery action'
  Assert-LocalBrowser
  if($env:QA_OVERLAY -eq 'find'){
    [Windows.Forms.SendKeys]::SendWait('{ESC}')
  }else{
    $resume[0].SetFocus()
  }
  for($i=0;$i -lt 60;$i++){
    if([IO.File]::ReadAllText($marker) -eq 'continued'){break}
    Start-Sleep -Milliseconds 100
  }
  Start-Sleep -Milliseconds 750
  $proc.Refresh()
  if([IO.File]::ReadAllText($marker) -cne 'continued' -or $proc.MainWindowTitle -notmatch 'Offline recovery finished'){throw 'No unique continuation on focus return'}
  Write-Host 'PASS return to foreground resumed once without clicking Continue, destination confirmed'
}finally{
 if($provider -and !$provider.HasExited){$provider.Kill()}
 if($proc -and !$proc.HasExited -and $proc.Path -ieq $edge){$proc.Kill()}
}
