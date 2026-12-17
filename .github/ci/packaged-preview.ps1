# On a fresh GitHub VM, drive only the shipped Cockpit window with Windows
# accessibility patterns. Test only synthetic records, never record any URL, command line or UI text.
$ErrorActionPreference='Stop'
if ($env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or $env:GITHUB_REPOSITORY -cne 'xydadada/cockpit-tools' -or $env:GITHUB_REF -cne 'refs/heads/codex/preview-ui-19f0') { throw 'Only on the fork disposable machine' }
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class PreviewKeyboard {
  [StructLayout(LayoutKind.Sequential)]
  struct GuiInfo {
    public int size, flags;
    public IntPtr active, focus, capture, menu, move, caret;
    public int left, top, right, bottom;
  }
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr handle);
  [DllImport("user32.dll")] static extern bool GetGUIThreadInfo(uint thread, ref GuiInfo info);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr handle, out uint pid);
  [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr handle, uint flag);
  [DllImport("user32.dll")] static extern bool PostMessageW(IntPtr hwnd, uint msg, IntPtr key, IntPtr data);
  public static bool Press(IntPtr owner, uint pid, int key) {
    uint actual;
    uint thread = GetWindowThreadProcessId(owner, out actual);
    if (thread == 0 || actual != pid || (key != 40 && key != 13)) return false;
    var info = new GuiInfo { size = Marshal.SizeOf<GuiInfo>() };
    if (!GetGUIThreadInfo(thread, ref info) || info.focus == IntPtr.Zero ||
        GetAncestor(info.focus, 2) != owner) return false;
    // Only Down and Enter, only to the focused child of our copy of Cockpit.
    int data = (key == 40 ? 0x01500001 : 0x001c0001);
    return PostMessageW(info.focus, 0x100, (IntPtr)key, (IntPtr)data) &&
           PostMessageW(info.focus, 0x101, (IntPtr)key, (IntPtr)(data | unchecked((int)0xc0000000)));
  }
}
'@
$package=Join-Path $env:RUNNER_TEMP 'preview'
$exe=Join-Path $package 'cockpit-tools.exe'
$meta=Get-Content -Raw -LiteralPath (Join-Path $package 'preview.json') | ConvertFrom-Json
$hash=(Get-FileHash -LiteralPath $exe).Hash
if ($meta.source -cne '19f0b21d968689adf5c3bfdc7d10bb2e56a682c7' -or $meta.identifier -cne 'com.jlcodes.cockpit-tools.local-preview' -or $hash -ine '126c320b89d8996609fb5529e49cb200f174a7c18e5c683dfc3d7e7af3f984e8') { throw 'Bad preview' }
if ($meta.files.PSObject.Properties.Name.Count -ne 36) { throw 'Incomplete package' }
foreach($entry in $meta.files.PSObject.Properties) {
  if((Get-FileHash -LiteralPath (Join-Path $package $entry.Name)).Hash -ine $entry.Value) {throw 'Bad package file'}
}
"Verified preview $($meta.source) $hash"
$isolated=Join-Path $env:RUNNER_TEMP ('ui-'+[guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path $isolated
$route=$env:PREVIEW_ROUTE
if($route -notin 'recent','direct','setup'){throw 'Unexpected route'}
$mode=$env:PREVIEW_WINDOW
if($mode -notin 'cockpit','edge','edge-private'){throw 'Unexpected test'}
$edge=Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe'
$runtime=@(Get-ChildItem -Path (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\EdgeWebView\Application\*\msedgewebview2.exe') -File)
if(!$runtime.Count -or !(Test-Path -LiteralPath $edge)) {throw 'Required Microsoft runtimes not installed'}
if(@(Get-NetFirewallProfile | Where-Object { !$_.Enabled }).Count){throw 'Expected active firewall profiles'}
foreach($program in @($exe,$edge)+$runtime.FullName){
  $id='PreviewOffline-'+[guid]::NewGuid().ToString('N')
  $null=New-NetFirewallRule -Name $id -DisplayName $id -Direction Outbound -Action Block -Program $program -Profile Any -Enabled True
  $rule=Get-NetFirewallRule -PolicyStore ActiveStore -Name $id
  if($rule.Action -ne 'Block' -or $rule.Enabled -ne 'True' -or $rule.Direction -ne 'Outbound'){throw 'Outbound rule not active'}
}
Write-Host "Offline rules active for desktop, Edge and WebView2. Mode $mode. Route $route."
$env:LOCALAPPDATA=$isolated
$data=Join-Path $isolated 'Cockpit Tools Preview\Data'
$details=Join-Path $data 'codex_accounts'
$env:WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS='--disable-background-networking --no-proxy-server --host-resolver-rules="MAP * ~NOTFOUND,EXCLUDE tauri.localhost,EXCLUDE localhost,EXCLUDE 127.0.0.1"'
$one='amber-ui@example.invalid----offline-first-qa----JBSWY3DPEHPK3PXP'
$two='birch-ui@example.invalid----offline-second-qa----GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ'
$group='Preview test group'
$step='launch'
$checks=0
function Confirm-Checkpoint([string]$label){
  $script:checks++
  Write-Host "PASS $script:checks $label"
}
function Get-Controls {
  $script:window.FindAll([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.Condition]::TrueCondition)
}
function Find-PreviewElement([string]$pattern,[string]$kind='', [int]$tries=28) {
  for($attempt=0;$attempt -lt $tries;$attempt++){
    foreach($item in (Get-Controls)){
      try {
        $info=$item.Current
        if((!$kind -or $info.ControlType.ProgrammaticName -match $kind) -and $info.Name -match $pattern){return $item}
      } catch [Windows.Automation.ElementNotAvailableException] {}
    }
    Start-Sleep -Milliseconds 260
  }
  if($tries -gt 1){throw 'No matching control'}
}
function Invoke-PreviewElement([object]$item){
  if(!$item.Current.IsEnabled) {throw 'Control disabled'}
  $action=$null
  if ($item.TryGetCurrentPattern([Windows.Automation.InvokePattern]::Pattern,[ref]$action)) {$action.Invoke()}
  elseif ($item.TryGetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern,[ref]$action)) {
    if($action.Current.ExpandCollapseState -eq 'Expanded'){$action.Collapse()}else{$action.Expand()}
  }
  elseif ($item.TryGetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern,[ref]$action)) {$action.Select()}
  elseif ($item.TryGetCurrentPattern([Windows.Automation.TogglePattern]::Pattern,[ref]$action)) {$action.Toggle()}
  else {throw 'Unsupported control'}
  Start-Sleep -Milliseconds 450
}
function Set-PreviewInput([object]$item,[string]$text) {
  if(!$item.Current.HasKeyboardFocus){$item.SetFocus()}
  $pattern=$item.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern)
  $pattern.SetValue($text)
  Start-Sleep -Milliseconds 560
}
function Move-PreviewChoice([string]$label, [int]$steps) {
  $field=Find-PreviewElement $label 'ComboBox'
  if(!$field.Current.IsEnabled){throw 'List is disabled'}
  $field.SetFocus()
  Start-Sleep -Milliseconds 250
  for($k=0;$k -lt $steps;$k++){
    if(!$field.Current.HasKeyboardFocus -or ![PreviewKeyboard]::Press($proc.MainWindowHandle,$proc.Id,40)){throw 'Down not delivered'}
    Start-Sleep -Milliseconds 300
  }
}
function Get-LaunchButton([string]$caption) {
  $buttons=@(Get-Controls | Where-Object { $_.Current.ControlType -eq [Windows.Automation.ControlType]::Button -and $_.Current.Name -match $caption })
  if(!$buttons.Count){throw 'No matching launch button'}
  return $buttons[-1]
}
function Confirm-AccountChoice {
  $null=Find-PreviewElement '^(Change account|更换账号)$' 'Button' 50
  $all=@(Get-Controls)
  $labels=@($all | ForEach-Object { $_.Current.Name } | Where-Object { $_ })
  $at=[Array]::FindIndex([string[]]$labels,[Predicate[string]]{param($s) $s -match '^(Account for this sign-in|本次登录账号)$'})
  if($at -lt 0 -or $labels[$at+1] -notmatch '^(birch-ui@example\.invalid|bi\*{3}i@e\*{3}e\.invalid)( · #\d+)?$' -or
     $labels[$at+2] -notmatch '^(Change account|更换账号)$'){throw 'Unexpected account in OAuth dialog'}
  Confirm-Checkpoint 'the OAuth dialog identifies the second distinct account beside Change account'
}
function Read-RecordSet {
  $files=@(Get-ChildItem -LiteralPath $details -Filter '*.json' -File)
  if ($files.Count -ne 2 -or !(Test-Path -LiteralPath (Join-Path $data 'codex_accounts.sqlite'))){throw 'Expected two records'}
  foreach ($entry in $files) {
    $body=[IO.File]::ReadAllText($entry.FullName)
    if(!$body.Contains('ciphertext') -or $body -match 'offline-first-qa|offline-second-qa|JBSWY3DPEHPK3PXP|GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ') {throw 'Expected encrypted record'}
  }
  ($files.Name | Sort-Object) -join ','
}
function Confirm-Window([string]$kind) {
  if ($kind -eq 'cockpit'){
    $pidCondition=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ProcessIdProperty,[int]$proc.Id)
    for($i=0;$i -lt 25;$i++){
      $windows=[Windows.Automation.AutomationElement]::RootElement.FindAll([Windows.Automation.TreeScope]::Children,$pidCondition)
      foreach($view in $windows) {
        if($view.Current.Name -ceq 'Codex OAuth' -and $view.Current.NativeWindowHandle -ne $script:window.Current.NativeWindowHandle) {
          Confirm-Checkpoint 'a separate Codex OAuth window belongs to the same preview process'
          return
        }
      }
      Start-Sleep -Milliseconds 250
    }
    throw 'No separate local window'
  }
  for($i=0;$i -lt 40;$i++){
    $owned=@(Get-CimInstance Win32_Process -Filter "Name='msedge.exe' AND ParentProcessId=$($proc.Id)" | Where-Object { $_.ExecutablePath -ieq $edge })
    if($owned.Count -eq 1) {
      $private=$owned[0].CommandLine -match '(?i)(?:^|\s)--inprivate(?:\s|$)'
      $new=$owned[0].CommandLine -match '(?:^|\s)--new-window(?:\s|$)'
      if(($kind -eq 'edge-private') -ne $private -or ($private -and !$new)){throw 'Incorrect window mode'}
      $edgeProcess=Get-Process -Id $owned[0].ProcessId -ErrorAction Stop
      if ($edgeProcess.Path -ine $edge) {throw 'Unexpected browser executable'}
      for($j=0;$j -lt 48;$j++){
        $edgeProcess.Refresh()
        if($edgeProcess.HasExited){throw 'Edge closed early'}
        if($edgeProcess.MainWindowHandle -ne [IntPtr]::Zero){
          Confirm-Checkpoint "Microsoft Edge window opened by the preview with the requested mode $kind"
          return
        }
        Start-Sleep -Milliseconds 250
      }
      throw 'No Edge window'
    }
    Start-Sleep -Milliseconds 200
  }
  throw 'No matching child browser'
}
function Confirm-PreviewRegistration {
  $target=(Get-Item -LiteralPath $registration -ErrorAction Stop).GetValue('')
  if($target -notlike '*\Cockpit Tools Preview\EdgeHost\tools.cockpit.preview.json'){throw 'Unexpected manifest location'}
  $native=Get-Content -LiteralPath $target -Raw | ConvertFrom-Json
  if($native.name -cne 'tools.cockpit.preview' -or $native.path -ine $exe -or $native.type -cne 'stdio' -or
     $native.allowed_origins.Count -ne 1 -or $native.allowed_origins[0] -cne 'chrome-extension://dmmiammlogakijjligamlkondmoipiab/'){throw 'Unexpected registration'}
  if(Test-Path -LiteralPath $daily){throw 'Wrong registration'}
  if((Get-FileHash -LiteralPath $native.path).Hash -cne $hash){throw 'Binary changed'}
}
function Test-PreviewSetup {
  $script:step='open setup disclosure'
  Invoke-PreviewElement (Find-PreviewElement '^(配置 Edge 扩展|Set up Edge)$' 'Button|Group')
  $button=Find-PreviewElement '^(一键配置并打开 Edge|Configure and open Edge)$' 'Button'
  if(!$button.Current.IsEnabled -or (Get-Process -Name msedge -ErrorAction SilentlyContinue)){throw 'Unexpected initial setup state'}
  Confirm-Checkpoint 'Edge setup offered before importing any accounts'
  $script:step='configure from the packaged UI'
  Invoke-PreviewElement $button
  for($i=0;$i -lt 40 -and !(Test-Path -LiteralPath $registration);$i++){Start-Sleep -Milliseconds 150}
  Confirm-PreviewRegistration
  Confirm-Checkpoint 'one click registered only the preview executable for the packaged extension'
  $script:step='check extension management page'
  for($i=0;$i -lt 60;$i++){
    $children=@(Get-CimInstance Win32_Process -Filter "Name='msedge.exe' AND ParentProcessId=$($proc.Id)" | Where-Object { $_.ExecutablePath -ieq $edge })
    if($children.Count -eq 1){
      if($children[0].CommandLine -notmatch '(?:\s|")edge://extensions/?(?:"|\s|$)' -or $children[0].CommandLine -match 'https?://'){throw 'Unexpected setup target'}
      $browser=Get-Process -Id $children[0].ProcessId -ErrorAction Stop
      if($browser.MainWindowHandle -ne [IntPtr]::Zero -and $browser.Path -ieq $edge){break}
    }
    Start-Sleep -Milliseconds 250
  }
  if($i -ge 60){throw 'No setup window'}
  Confirm-Checkpoint 'preview launched Edge with the fixed extensions page'
  $script:step='check setup instructions'
  $null=Find-PreviewElement '在 Edge 扩展页启用开发人员模式|On the Edge extensions page, enable Developer mode' '' 50
  Confirm-Checkpoint 'packaged UI acknowledged opening the extension folder and displayed the installation steps'
}
function Test-ExtensionConnection([string]$phase){
  Confirm-PreviewRegistration
  $env:BUILD_FLAVOR='preview'
  # Exercise the existing status-only test with the nine packaged files in
  # place of the source extension. No extension settings or permissions changed.
  $scriptFile=Join-Path $env:RUNNER_TEMP 'packaged-status.cjs'
  $source=Get-Content -Raw -LiteralPath '.github/ci/password-manager-edge.cjs'
  $old="const extension = path.resolve('extensions/edge');"
  if(!$source.Contains($old)){throw 'Connection check changed'}
  $source=$source.Replace($old,"const extension = path.resolve(process.env.RUNNER_TEMP,'preview/resources/cockpit-edge');")
  $source=$source.Replace("'edge-receipts'","'edge-receipts-$phase'")
  Set-Content -LiteralPath $scriptFile -Value $source -Encoding utf8
  node $scriptFile
  if($LASTEXITCODE){throw 'No connection to the registered host'}
  $record=Get-Content -Raw -LiteralPath (Join-Path $env:RUNNER_TEMP "edge-receipts-$phase/edge-diagnostic.json") | ConvertFrom-Json
  if(!$record.checked -or $record.nativeProtocol -ne 2 -or $record.nativeVersion -cne $meta.version -or $record.connection -cne 'on' -or
    $record.autofill -cne 'on' -or $record.privateAccess -cne 'off' -or $record.repairVisible -or $record.reloadVisible){throw 'Unexpected diagnostic'}
  Confirm-Checkpoint "packaged extension connected using the registered preview host $phase"
}
$registration='HKCU:\Software\Microsoft\Edge\NativeMessagingHosts\tools.cockpit.preview'
$daily='HKCU:\Software\Microsoft\Edge\NativeMessagingHosts\tools.cockpit.edge'
if($route -eq 'setup'){
  if((Test-Path -LiteralPath $registration) -or (Test-Path -LiteralPath $daily)){throw 'Expected clean VM'}
  Confirm-Checkpoint 'no existing browser host registrations for Cockpit'
}
foreach($part in 1){
  $step="launch $part"
  $script:window=$null
  $env:WEBVIEW2_USER_DATA_FOLDER=Join-Path $isolated ('webview-'+$part)
  $proc=Start-Process -FilePath $exe -WorkingDirectory $package -PassThru -WindowStyle Hidden
  try {
    for($i=0;$i -lt 90;$i++) {
      $proc.Refresh()
      if($proc.HasExited){throw 'Preview closed'}
      if ($proc.MainWindowHandle -ne [IntPtr]::Zero) {break}
      Start-Sleep -Milliseconds 250
    }
    if($proc.MainWindowHandle -eq [IntPtr]::Zero -or $proc.Path -ine $exe){throw 'No owned window'}
    $script:window=[Windows.Automation.AutomationElement]::FromHandle($proc.MainWindowHandle)
    if($script:window.Current.ProcessId -ne $proc.Id){throw 'Unexpected process'}
    $step="open Codex $part"
    $null=Find-PreviewElement '^Codex$' 'Button' 130
    $null=[PreviewKeyboard]::SetForegroundWindow($proc.MainWindowHandle)
    # Wait for initial navigation and the main toolbar to settle.
    Start-Sleep -Milliseconds 2200
    $step="paste shortcut $part"
    for($attemptNav=0;$attemptNav -lt 4;$attemptNav++) {
      $shortcut=Find-PreviewElement '^(Paste accounts|粘贴账号)$' 'Button' 1
      if($shortcut){break}
      Invoke-PreviewElement (Find-PreviewElement '^Codex$' 'Button')
      Start-Sleep -Milliseconds 1200
    }
    Invoke-PreviewElement (Find-PreviewElement '^(Paste accounts|粘贴账号)$' 'Button')
    Confirm-Checkpoint "opened packaged Codex and paste dialog $part"
    if($route -eq 'setup'){
      Test-PreviewSetup
      $step='verify connection with app running'
      Test-ExtensionConnection 'running'
      continue
    }
    $step="locate input $part"
    $box=Find-PreviewElement '(Paste one account|email----|每行|邮箱----|固定.*密钥)' 'Edit|Document'
    if($part -eq 1) {
      $step='invalid row'
      Set-PreviewInput $box ($one+"`n`nbirch-ui@example.invalid----incomplete")
      $null=Find-PreviewElement 'Select line 3 to edit|选中第 3 行' 'Button'
      $bad=Find-PreviewElement 'Import \d+ pending accounts|导入 \d+ 个待授权账号' 'Button'
      if($bad.Current.IsEnabled){throw 'Invalid input allowed'}
      Confirm-Checkpoint 'line three identified and invalid write blocked'
    }
    $step="enter three rows $part"
    $rows=if($part -eq 1){@($one,$two,$one)}else{@($two,$one,$two)}
    Set-PreviewInput $box ($rows -join "`r`n`r`n")
    $submit=Find-PreviewElement 'Import 2 pending accounts|导入 2 个待授权账号' 'Button'
    if(!$submit.Current.IsEnabled){throw 'Valid import disabled'}
    Confirm-Checkpoint "two unique records from three non-empty rows $part"
    if($part -eq 1){
      $step='choose group'
      Invoke-PreviewElement (Find-PreviewElement 'Account Groups.*(Ungrouped|Unassigned)|账号分组.*未分组' 'Button|Group')
      $step='create group'
      Set-PreviewInput (Find-PreviewElement 'Enter group name|输入分组名称' 'Edit') $group
      Invoke-PreviewElement (Find-PreviewElement '^(Create|创建)$' 'Button')
      $null=Find-PreviewElement 'Preview test group'
      Confirm-Checkpoint 'created import group'
    }
    if(Get-Process -Name msedge -ErrorAction SilentlyContinue){throw 'Expected a clean runner'}
    $localCaption='^(在 Cockpit 中登录|Sign in with Cockpit)$'
    $openCaption='^(在浏览器中打开|Open in Browser)$'
    $windowLabel='授权窗口|Sign-in window'
    if($route -eq 'recent'){
      $step='save without launching'
      Invoke-PreviewElement (Find-PreviewElement 'Import 2 pending accounts|导入 2 个待授权账号' 'Button')
      $accountLabel='Recently saved accounts|刚保存的账号'
      $null=Find-PreviewElement $accountLabel 'ComboBox'
      if((Get-LaunchButton $localCaption).Current.IsEnabled){throw 'No implicit choice permitted'}
      Confirm-Checkpoint 'two recently saved accounts require a deliberate choice before launching'
    } else {
      $accountLabel='保存后授权哪个账号|Account to authorize after saving'
      if(Find-PreviewElement $windowLabel 'ComboBox' 1){throw 'Unexpected default account'}
      Confirm-Checkpoint 'multi-account import defaults to save without opening a window'
    }
    $step='pick the second distinct account'
    Move-PreviewChoice $accountLabel 2
    $null=Find-PreviewElement $windowLabel 'ComboBox'
    $directCaption='^(保存 2 个账号并授权第 3 行|Save 2 accounts and authorize line 3)$'
    if($route -eq 'direct'){$null=Find-PreviewElement $directCaption 'Button'}
    elseif(!(Get-LaunchButton $localCaption).Current.IsEnabled){throw 'No chosen account'}
    Confirm-Checkpoint 'chose the second distinct account after a blank line'
    $step="select the window for $route $mode"
    $moves=@{'cockpit'=0;'edge'=1;'edge-private'=2}
    Move-PreviewChoice $windowLabel $moves[$mode]
    $caption=if($route -eq 'direct'){$directCaption}elseif($mode -eq 'cockpit'){$localCaption}else{$openCaption}
    $launch=Get-LaunchButton $caption
    if(!$launch.Current.IsEnabled){throw 'Launch disabled'}
    if(Get-Process -Name msedge -ErrorAction SilentlyContinue){throw 'Unrequested Edge launch'}
    $owned=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ProcessIdProperty,[int]$proc.Id)
    if(@([Windows.Automation.AutomationElement]::RootElement.FindAll([Windows.Automation.TreeScope]::Children,$owned) | Where-Object {$_.Current.Name -ceq 'Codex OAuth'}).Count){throw 'Unrequested local launch'}
    Confirm-Checkpoint 'no sign-in window before explicit confirmation'
    $step="confirm $route $mode"
    Invoke-PreviewElement $launch
    $step='check dialog identity'
    Confirm-AccountChoice
    $step='check saved records'
    $null=Read-RecordSet
    Confirm-Checkpoint 'two encrypted records with SQLite index'
    $step="check $route window $mode"
    Confirm-Window $mode
  } catch {
    Write-Host "Failure at $step type $($_.Exception.GetType().Name) inner $($_.Exception.InnerException?.GetType().Name) line $($_.InvocationInfo.ScriptLineNumber)"
    if($script:window) {
      $controls=@(Get-Controls)
      $counts=$controls | ForEach-Object { $_.Current.ControlType.ProgrammaticName } | Group-Object | ForEach-Object { "$($_.Name)=$($_.Count)" }
      Write-Host "UI counts $($counts -join ',')"
      foreach($known in '选择浏览器','Microsoft Edge','Microsoft Edge InPrivate','用 Microsoft Edge 打开','在 Cockpit 中登录','记住此账号的选择','配置 Edge','授权窗口','刚保存的账号','保存后授权哪个账号','本次登录账号','在浏览器中打开','保存 2 个账号并授权第 1 行','保存 2 个账号并授权第 3 行','刷新授权链接','更换账号','打开浏览器'){
        $matchesFound=@($controls|Where-Object { $_.Current.Name -ceq $known })
        if($matchesFound.Count){Write-Host "Known UI $known $($matchesFound.Count)"}
      }
    }
    throw 'Packaged UI test incomplete'
  } finally {
    $proc.Refresh()
    if(!$proc.HasExited -and $proc.Path -ieq $exe){$proc.Kill();$null=$proc.WaitForExit(7000)}
    Start-Sleep -Seconds 2
  }
}
if($route -eq 'setup'){
  if(!$proc.HasExited){throw 'Preview did not stop'}
  Test-ExtensionConnection 'closed'
  if(Test-Path -LiteralPath $details){if(@(Get-ChildItem -LiteralPath $details -Filter '*.json').Count){throw 'Not an empty preview'}}
  Confirm-Checkpoint 'no accounts imported during setup and no InPrivate permission granted'
}
"Complete: $checks checks. Only synthetic records, no external sign-in or token exchange."
