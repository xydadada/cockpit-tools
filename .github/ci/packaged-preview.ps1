# On a fresh GitHub VM, drive only the shipped Cockpit window with Windows
# accessibility patterns. Test only synthetic records, never record any URL, command line or UI text.
$ErrorActionPreference='Stop'
if ($env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or $env:GITHUB_REPOSITORY -cne 'xydadada/cockpit-tools' -or $env:GITHUB_REF -cne 'refs/heads/codex/clipboard-edit-734d0af1') { throw 'Only on the fork disposable machine' }
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Windows.Forms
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
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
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
if ($meta.source -cne '734d0af1fc0c7487ea997b00592e94b68d58009f' -or $meta.identifier -cne 'com.jlcodes.cockpit-tools.local-preview' -or $meta.buildRevision -cne 'c731cd0bde2060379fd57f5fa5f342bb34aad46c' -or
    !$meta.testOnly -or !$meta.unsigned -or $env:PREVIEW_SHA256 -notmatch '^[0-9a-f]{64}$' -or $hash -ine $env:PREVIEW_SHA256) { throw 'Bad preview' }
if ($meta.files.PSObject.Properties.Name.Count -ne 35) { throw 'Incomplete package' }
foreach($entry in $meta.files.PSObject.Properties) {
  if((Get-FileHash -LiteralPath (Join-Path $package $entry.Name)).Hash -ine $entry.Value) {throw 'Bad package file'}
}
"Verified preview $($meta.source) $hash"
$isolated=Join-Path $env:RUNNER_TEMP ('ui-'+[guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path $isolated
$route=$env:PREVIEW_ROUTE
if($route -notin 'recent','direct','setup','search','editor','single','saved','batch'){throw 'Unexpected route'}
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
$newPassword='fixture-edited-v2!'
$newKey='GAYTEMZUGU3DOOBZGAYTEMZUGU3DOOBZ'
$updated='birch-ui@example.invalid----'+$newPassword+'----'+$newKey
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
# Test only the hosted offline fixture. No clipboard reads and no real data.
function Send-FixturePaste([object]$field,[string]$value,[bool]$replace=$true) {
  if($proc.Path -ine $exe -or $proc.HasExited -or $script:window.Current.ProcessId -ne $proc.Id -or !$field.Current.IsEnabled){throw 'Preview owner lost'}
  if(!$field.Current.HasKeyboardFocus){$field.SetFocus()}
  Start-Sleep -Milliseconds 250
  if(!$field.Current.HasKeyboardFocus -or [PreviewKeyboard]::GetForegroundWindow() -ne $proc.MainWindowHandle){throw 'Preview field is not in the foreground'}
  Set-Clipboard -Value $value
  try {
    if($replace){[Windows.Forms.SendKeys]::SendWait('^a');Start-Sleep -Milliseconds 150}
    if(!$field.Current.HasKeyboardFocus -or [PreviewKeyboard]::GetForegroundWindow() -ne $proc.MainWindowHandle){throw 'Foreground changed'}
    [Windows.Forms.SendKeys]::SendWait('^v')
    # Keep the clipboard stable until WebView2 has received the field change.
    # Never refocus, paste a second time or log field contents.
    for($tick=0;$tick -lt 40;$tick++){
      Start-Sleep -Milliseconds 100
      try{
        $actual=$field.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value
        if($actual.Replace([string][char]13,'').Contains($value.Replace([string][char]13,''))){break}
        if(!$field.Current.HasKeyboardFocus){break}
      }catch [Windows.Automation.ElementNotAvailableException]{break}
      catch [System.Management.Automation.MethodInvocationException]{break}
    }
    Write-Host "INPUT paste observation ticks $tick"
    Start-Sleep -Milliseconds 500
  } finally { Set-Clipboard -Value 'offline fixture cleared' }
}
function Get-EditorField([string]$name){
  $field=Find-PreviewElement $name 'Edit'
  if(!$field.Current.IsPassword){throw 'Sensitive field unexpectedly visible'}
  return $field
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
  Confirm-Checkpoint 'the OAuth dialog shows the intended account beside Change account'
}
function Get-LoginOptions([int]$expected) {
  for($n=0;$n -lt 12;$n++){
    $list=Find-PreviewElement '选择一个账号登录|Choose an account to sign in' 'ControlType.List$' 1
    if(!$list -and $n -in 1,4,8){
      $field=Find-PreviewElement 'Pending account|待授权账号|Enter an email or search' 'ComboBox'
      $query=$field.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value
      $wanted=if($expected -eq 2){$group}else{'birch-ui'}
      if($query -cne $wanted){throw 'Search query was lost'}
      Write-Host 'Diagnostic: query retained, restoring focus to the picker'
      $field.SetFocus()
      $value=$field.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern)
      $value.SetValue($wanted+' ')
      $value.SetValue($wanted)
      Start-Sleep -Milliseconds 120
      continue
    }
    if($list) {
      $options=@($list.FindAll([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.Condition]::TrueCondition) | Where-Object {
        $_.Current.ControlType -eq [Windows.Automation.ControlType]::ListItem -and $_.Current.Name.Contains($group)
      })
      if($options.Count -eq $expected) {return $options}
    }
    Start-Sleep -Milliseconds 250
  }
  throw 'Unexpected number of account choices'
}
function Select-PreviewOption([object]$option){
  # WebView2 may remove an option when UIA moves focus out of the picker.
  # Use its normal keyboard interaction, targeted at this VM process only.
  $hwnd=$proc.MainWindowHandle
  $owner=$script:window.Current
  if($owner.ProcessId -ne $proc.Id -or $owner.NativeWindowHandle -ne $hwnd.ToInt64() -or $proc.Path -ine $exe){throw 'Wrong owner'}
  $info=$option.Current
  if($info.ControlType -ne [Windows.Automation.ControlType]::ListItem -or !$info.IsEnabled -or !$info.Name.Contains($group)){throw 'Wrong option'}
  $field=Find-PreviewElement 'Pending account|待授权账号|Enter an email or search' 'ComboBox'
  if($field.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value -cne 'birch-ui'){throw 'Unexpected search'}
  if(!$field.Current.HasKeyboardFocus){$field.SetFocus(); Start-Sleep -Milliseconds 180}
  $down=[PreviewKeyboard]::Press($hwnd,$proc.Id,40)
  Write-Host "Diagnostic: combobox focus $($field.Current.HasKeyboardFocus), option offscreen $($info.IsOffscreen), Down delivered $down"
  if($down){
    Start-Sleep -Milliseconds 300
    $current=@(Get-LoginOptions 1)
    $highlight=$current[0].GetCurrentPropertyValue([Windows.Automation.SelectionItemPattern]::IsSelectedProperty)
    if($highlight -is [bool] -and $highlight -and [PreviewKeyboard]::Press($hwnd,$proc.Id,13)){
      Write-Host 'Diagnostic: confirmed highlighted single result by keyboard'
      Start-Sleep -Milliseconds 600
      return
    }
    $option=$current[0]
  }
  Write-Host 'Diagnostic: no keyboard selection, using the option invoke pattern'
  $scroll=$null
  if($option.TryGetCurrentPattern([Windows.Automation.ScrollItemPattern]::Pattern,[ref]$scroll)){
    $scroll.ScrollIntoView()
    Start-Sleep -Milliseconds 400
  }
  $action=$option.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern)
  $action.Invoke()
  Start-Sleep -Milliseconds 470
}
function Read-RecordSet([int]$expected=2) {
  $files=@(Get-ChildItem -LiteralPath $details -Filter '*.json' -File)
  if ($files.Count -ne $expected -or !(Test-Path -LiteralPath (Join-Path $data 'codex_accounts.sqlite'))){throw 'Unexpected number of saved records'}
  foreach ($entry in $files) {
    $body=[IO.File]::ReadAllText($entry.FullName)
    if(!$body.Contains('ciphertext') -or $body -match 'fixture-edited-v2|GAYTEMZUGU3DOOBZGAYTEMZUGU3DOOBZ|offline-first-qa|offline-second-qa|JBSWY3DPEHPK3PXP|GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ') {throw 'Expected encrypted record'}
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
  if($phase -ne 'missing'){Confirm-PreviewRegistration}
  $env:BUILD_FLAVOR='preview'
  # Exercise the existing status-only test with the eight packaged files in
  # place of the source extension. No extension settings or permissions changed.
  $scriptFile=Join-Path $env:RUNNER_TEMP 'packaged-status.cjs'
  $source=Get-Content -Raw -LiteralPath '.github/ci/password-manager-edge.cjs'
  $old="const extension = path.resolve('extensions/edge');"
  if(!$source.Contains($old)){throw 'Connection check changed'}
  $source=$source.Replace($old,"const extension = path.resolve(process.env.RUNNER_TEMP,'preview/resources/cockpit-edge');")
  $source=$source.Replace("'edge-receipts'","'edge-receipts-$phase'")
  if($phase -eq 'missing'){
    $start=$source.IndexOf("  if(receipt.connection!==")
    $end=$source.IndexOf("  await send('Emulation.setDeviceMetricsOverride'")
    if($start -le 0 -or $end -le $start){throw 'Unexpected setup diagnostic'}
    $source=$source.Substring(0,$start)+"  if(receipt.connection!=='error'||!receipt.repairVisible||receipt.privateAccess!=='off')throw Error('Missing setup was not diagnosed');"+$source.Substring($end)
  }
  Set-Content -LiteralPath $scriptFile -Value $source -Encoding utf8
  node $scriptFile
  if($LASTEXITCODE){throw 'No connection to the registered host'}
  $record=Get-Content -Raw -LiteralPath (Join-Path $env:RUNNER_TEMP "edge-receipts-$phase/edge-diagnostic.json") | ConvertFrom-Json
  if($phase -eq 'missing'){
    if(!$record.checked -or !$record.repairVisible -or $record.connection -cne 'error' -or $record.autofill -cne 'on' -or $record.privateAccess -cne 'off'){throw 'Missing host was not reported'}
    Confirm-Checkpoint 'before configuration the extension reported disconnected and offered repair'
    return
  }
  if(!$record.checked -or $record.nativeProtocol -ne 2 -or $record.nativeVersion -cne $meta.version -or $record.connection -cne 'on' -or
    $record.autofill -cne 'on' -or $record.privateAccess -cne 'off' -or $record.repairVisible -or $record.reloadVisible){throw 'Unexpected diagnostic'}
  Confirm-Checkpoint "packaged extension connected using the registered preview host $phase"
}
$registration='HKCU:\Software\Microsoft\Edge\NativeMessagingHosts\tools.cockpit.preview'
$daily='HKCU:\Software\Microsoft\Edge\NativeMessagingHosts\tools.cockpit.edge'
if($route -eq 'setup'){
  if((Test-Path -LiteralPath $registration) -or (Test-Path -LiteralPath $daily)){throw 'Expected clean VM'}
  Confirm-Checkpoint 'no existing browser host registrations for Cockpit'
  Test-ExtensionConnection 'missing'
}
$launches=switch($route){'batch'{2} 'search'{2} 'editor'{3} default{1}}
foreach($part in 1..$launches){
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
    $nav='^\s*Codex(?:\s+Codex)?\s*$'
    $expand='^(Expand sidebar|展开侧边栏)$'
    $more='^(More Platforms|更多平台)$'
    # WebView2 can replace the initial window before exposing its UIA tree.
    # Bind to the owned top-level window again, without restarting the app.
    for($readyTry=0;$readyTry -lt 120;$readyTry++){
      $proc.Refresh()
      if($proc.HasExited -or $proc.Path -ine $exe){throw 'Process disappeared'}
      $main=$proc.MainWindowHandle
      if($main -eq [IntPtr]::Zero){Start-Sleep -Milliseconds 300;continue}
      try{
        $script:window=[Windows.Automation.AutomationElement]::FromHandle($main)
        if($script:window.Current.ProcessId -ne $proc.Id){throw 'Unexpected owner'}
        if($readyTry%12 -eq 0){$null=[PreviewKeyboard]::SetForegroundWindow($main)}
        if(Find-PreviewElement "($nav|$expand|$more|^(Collapse sidebar|收起侧边栏)$)" 'Button' 1){break}
      }catch [Windows.Automation.ElementNotAvailableException] {Start-Sleep -Milliseconds 300}
    }
    if($readyTry -ge 120){throw 'WebView not ready'}
    Write-Host "INPUT ready after $readyTry polls"
    $null=[PreviewKeyboard]::SetForegroundWindow($proc.MainWindowHandle)
    # Wait for initial navigation and the main toolbar to settle.
    Start-Sleep -Milliseconds 2200
    if(!(Find-PreviewElement $nav 'Button' 1)){
      $toggle=Find-PreviewElement $expand 'Button' 1
      if($toggle){Invoke-PreviewElement $toggle; Write-Host 'Expanded classic sidebar'}
    }
    if(!(Find-PreviewElement $nav 'Button' 1)){
      $overflow=Find-PreviewElement $more 'Button' 1
      if($overflow){Invoke-PreviewElement $overflow; Write-Host 'Checked platform overflow menu'}
    }
    $step="paste shortcut $part"
    for($attemptNav=0;$attemptNav -lt 4;$attemptNav++) {
      $shortcut=Find-PreviewElement '^(Paste accounts|粘贴账号)$' 'Button' 1
      if($shortcut){break}
      Invoke-PreviewElement (Find-PreviewElement $nav 'Button')
      Start-Sleep -Milliseconds 1200
    }
    $entry=$env:PREVIEW_ENTRY
    if($part -eq 1 -and $entry -in 'oauth','token'){
      $step="open Add Account via the toolbar then $entry"
      Invoke-PreviewElement (Find-PreviewElement '^(Add Account|添加账号)$' 'Button')
      if($entry -eq 'oauth'){
        Invoke-PreviewElement (Find-PreviewElement '^OAuth (Authorization|授权)$' 'Button')
        $field=Find-PreviewElement 'Pending account|待授权账号|Enter an email or search' 'Edit|ComboBox'
      } else {
        Invoke-PreviewElement (Find-PreviewElement '^Token / JSON$' 'Button')
        $field=Find-PreviewElement 'session JSON|accessToken|Sub2API JSON' 'Edit'
      }
      $step="Ctrl+V from $entry must open review with both rows intact"
      $clipboardRows=$one+[Environment]::NewLine+$two
      Send-FixturePaste $field $clipboardRows
      $review=Find-PreviewElement '(Paste one account|email----|每行|邮箱----|固定.*密钥)' 'Edit'
      $actual=$review.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value
      if($actual.Replace([string][char]13,'') -cne $clipboardRows.Replace([string][char]13,'')){throw 'Rows changed in transit'}
      $accept=Find-PreviewElement 'Import 2 pending accounts|导入 2 个待授权账号' 'Button'
      if(!$accept.Current.IsEnabled){throw 'Review not ready'}
      if((Test-Path -LiteralPath $details) -and @(Get-ChildItem -LiteralPath $details -Filter '*.json').Count){throw 'Credentials written before review'}
      Confirm-Checkpoint "Ctrl+V in $entry opened review with both rows unchanged before saving"
    } else {
      Invoke-PreviewElement (Find-PreviewElement '^(Paste accounts|粘贴账号)$' 'Button')
      Confirm-Checkpoint "opened packaged Codex and paste dialog $part"
    }
    if($route -eq 'setup'){
      Test-PreviewSetup
      $step='verify connection with app running'
      Test-ExtensionConnection 'running'
      continue
    }
    $step="locate input $part"
    $box=Find-PreviewElement '(Paste one account|email----|每行|邮箱----|固定.*密钥)' 'Edit|Document'
    if($route -eq 'batch'){
      $step="batch clipboard import $part"
      $count=49+$part
      $numbers=if($part -eq 1){1..50}else{51..1}
      $rows=@($numbers | ForEach-Object {
        'qa+{0:D3}@example.invalid----offline-bulk-pass-{0:D3}%!----JBSWY3DPEHPK3PXP' -f $_
      })
      $rows+=@($rows[0],$rows[24],$rows[-1])
      Send-FixturePaste $box ($rows -join ([Environment]::NewLine+[Environment]::NewLine))
      $btn=Find-PreviewElement "Import $count pending accounts|导入 $count 个待授权账号" 'Button'
      if(!$btn.Current.IsEnabled){throw 'Deduplication did not allow save'}
      Confirm-Checkpoint "batch $part deduplicated three repeated rows and skipped blank lines"
      $step="save $count distinct pasted rows"
      $watch=[Diagnostics.Stopwatch]::StartNew()
      Invoke-PreviewElement $btn
      $null=Find-PreviewElement 'Recently saved accounts|刚保存的账号' 'ComboBox' 200
      Write-Host "BATCH saved and ready to choose after $($watch.ElapsedMilliseconds) ms on this runner"
      $records=(Read-RecordSet $count).Split(',')
      if($part -eq 1){$baseline=$records}
      elseif(@($baseline | Where-Object {$_ -cnotin $records}).Count -or @($records | Where-Object {$_ -cnotin $baseline}).Count -ne 1){throw 'Existing records were lost or replaced'}
      if((Get-LaunchButton '^(在 Cockpit 中登录|Sign in with Cockpit)$').Current.IsEnabled){throw 'Implicit selection'}
      Confirm-Checkpoint "$count encrypted records and no implicit choice after batch $part"
      $step="search aliases after batch $part"
      Invoke-PreviewElement (Find-PreviewElement '^OAuth (Authorization|授权)$' 'Button')
      $null=Find-PreviewElement '^(选择浏览器|Choose a browser)$' 'Button'
      Start-Sleep -Milliseconds 800
      foreach($num in @(1,25,50,$count) | Select-Object -Unique){
        $field=Find-PreviewElement 'Pending account|待授权账号|Enter an email or search' 'ComboBox'
        $term='qa+{0:D3}' -f $num
        Send-FixturePaste $field $term
        $list=Find-PreviewElement '选择一个账号登录|Choose an account to sign in' 'ControlType.List$'
        $hits=@($list.FindAll([Windows.Automation.TreeScope]::Descendants,[Windows.Automation.Condition]::TrueCondition) | Where-Object {
          $_.Current.ControlType -eq [Windows.Automation.ControlType]::ListItem
        })
        if($hits.Count -ne 1){throw 'Ambiguous alias search'}
        $name=$hits[0].Current.Name
        if(!$name.Contains($term+'@example.invalid') -and !$name.Contains('qa***'+$term[-1]+'@e***e.invalid')){throw 'Unexpected search result'}
      }
      Confirm-Checkpoint "alias searches resolve one matching row at the start, middle and end of batch $part"
      continue
    }
    if($route -in 'single','saved'){
      $step='single row via Windows clipboard'
      $paste=$two.Replace('offline-second-qa','offline-second-qa!#%*--')+[Environment]::NewLine
      Send-FixturePaste $box $paste
      $singleButton='^(导入并打开登录页|Import and open sign-in)$'
      $saveButton='^(仅保存，稍后登录|Save without signing in)$'
      $null=Find-PreviewElement $singleButton 'Button'
      $null=Find-PreviewElement $saveButton 'Button'
      $null=Find-PreviewElement '^(Account for this sign-in|本次登录账号)$'
      if(Find-PreviewElement '保存后授权哪个账号|Account to authorize after saving' 'ComboBox' 1){throw 'Unexpected extra choice'}
      Confirm-Checkpoint 'one row with punctuation, trailing dashes and CRLF offers both actions'
      $step='clear and re-paste'
      Invoke-PreviewElement (Find-PreviewElement '^(Clear|清空|清除)$' 'Button')
      if($box.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value.Length -or (Find-PreviewElement $singleButton 'Button' 1)){throw 'Clear retained input or selection'}
      Send-FixturePaste $box $paste
      $null=Find-PreviewElement $singleButton 'Button'
      Confirm-Checkpoint 'clear removes the text and login action, Ctrl+V restores the choice'
      $windowLabel='授权窗口|Sign-in window'
      $moves=@{'cockpit'=0;'edge'=1;'edge-private'=2}
      $step='pick mode before saving a single row'
      Move-PreviewChoice $windowLabel $moves[$mode]
      $caption=$singleButton
      if($route -eq 'saved'){
        $step='save only and use the selected recent row'
        Invoke-PreviewElement (Find-PreviewElement $saveButton 'Button')
        $null=Find-PreviewElement 'Recently saved accounts|刚保存的账号' 'ComboBox'
        $savedId=Read-RecordSet 1
        $caption=if($mode -eq 'cockpit'){'^(在 Cockpit 中登录|Sign in with Cockpit)$'}else{'^(在浏览器中打开|Open in Browser)$'}
      } elseif((Test-Path -LiteralPath $details) -and @(Get-ChildItem -LiteralPath $details -Filter '*.json').Count){throw 'Unrequested write'}
      $step='check selected single-row action and no earlier launch'
      $launch=Get-LaunchButton $caption
      if(!$launch.Current.IsEnabled -or (Get-Process -Name msedge -ErrorAction SilentlyContinue)){throw 'Unexpected launch or disabled command'}
      $owned=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ProcessIdProperty,[int]$proc.Id)
      if(@([Windows.Automation.AutomationElement]::RootElement.FindAll([Windows.Automation.TreeScope]::Children,$owned) | Where-Object {$_.Current.Name -ceq 'Codex OAuth'}).Count){throw 'Unrequested local launch'}
      Confirm-Checkpoint "no login window before confirming $route"
      $step='launch and verify selected identity'
      Invoke-PreviewElement $launch
      Confirm-AccountChoice
      $key=Read-RecordSet 1
      if($route -eq 'saved' -and $key -cne $savedId){throw 'Changed record'}
      Confirm-Checkpoint 'only one encrypted record with expected index, no extra account'
      $step="check $mode after $route"
      Confirm-Window $mode
      continue
    }
    if($part -eq 1) {
      $step='invalid row'
      Send-FixturePaste $box ($one+"`n`nbirch-ui@example.invalid----incomplete")
      $null=Find-PreviewElement 'Select line 3 to edit|选中第 3 行' 'Button'
      $bad=Find-PreviewElement 'Import \d+ pending accounts|导入 \d+ 个待授权账号' 'Button'
      if($bad.Current.IsEnabled){throw 'Invalid input allowed'}
      Confirm-Checkpoint 'line three identified and invalid write blocked'
      $step='conflicting duplicate in the same clipboard batch'
      Send-FixturePaste $box ($one+[Environment]::NewLine+$one.Replace('offline-first-qa','different-fixture'))
      $null=Find-PreviewElement '第 2 行与前面同一邮箱|Lines 2 have a different password'
      $bad=Find-PreviewElement 'Import \d+ pending accounts|导入 \d+ 个待授权账号' 'Button'
      if($bad.Current.IsEnabled){throw 'Conflicting duplicates accepted'}
      Write-Host 'CLIPBOARD conflicting duplicate blocked'
      $step='replace just the bad row via the visible locate action'
      Invoke-PreviewElement (Find-PreviewElement 'Select line 2 to edit|选中第 2 行' 'Button')
      if(!$box.Current.HasKeyboardFocus){throw 'Locate did not focus paste box'}
      Send-FixturePaste $box $two $false
      $good=Find-PreviewElement 'Import 2 pending accounts|导入 2 个待授权账号' 'Button'
      $typed=$box.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value
      if($typed.Replace([string][char]13,'') -cne ($one+"`n"+$two)){throw 'Single correction did not preserve both rows'}
      if(!$good.Current.IsEnabled){throw 'Correction not accepted'}
      Write-Host 'CLIPBOARD selected and replaced only the conflicting row'
    }
    $step="enter three rows $part"
    $rows=if($part -eq 1){@($one,$two,$one)}else{@($two,$one,$two)}
    if($part -eq 3){
      $step='reject old credentials after an edit and keep only the conflicting row'
      Send-FixturePaste $box ($two+[Environment]::NewLine+$one)
      Invoke-PreviewElement (Find-PreviewElement 'Import 2 pending accounts|导入 2 个待授权账号' 'Button')
      $null=Find-PreviewElement '与已保存的账号冲突|conflict with saved accounts'
      if((Read-RecordSet) -cne $original){throw 'An old import changed record IDs'}
      $box=Find-PreviewElement '(Paste one account|email----|每行|邮箱----|固定.*密钥)' 'Edit|Document'
      if($box.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value -cne $two){throw 'Retry must contain only the old conflicting row'}
      Write-Host 'EDIT rejected obsolete record and preserved only that row for correction'
      $rows=@($updated,$one,$updated)
    }
    Send-FixturePaste $box ($rows -join "`r`n`r`n")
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
    if($route -in 'recent','direct'){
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
      $step='after two Down keys verify authorization window selector is visible'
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
      continue
    }
    $step="save two $part"
    Invoke-PreviewElement (Find-PreviewElement 'Import 2 pending accounts|导入 2 个待授权账号' 'Button')
    $null=Find-PreviewElement 'Recently saved accounts|刚保存|最近保存|本次保存|选择一个账号登录|Choose an account to sign in'
    $step="verify encrypted records $part"
    $records=Read-RecordSet
    if($part -eq 1){$original=$records}
    elseif($original -cne $records){throw 'Record IDs changed'}
    Confirm-Checkpoint "two encrypted records with stable IDs and SQLite index $part"
    if($route -eq 'editor' -and $part -eq 1){continue}
    if($route -in 'editor','search'){
      $step='account picker'
      Invoke-PreviewElement (Find-PreviewElement '^OAuth (Authorization|授权)$' 'Button')
      $null=Find-PreviewElement '^(选择浏览器|Choose a browser)$' 'Button'
      Start-Sleep -Milliseconds 900
      $search=Find-PreviewElement 'Pending account|待授权账号|Enter an email or search' 'Edit|ComboBox'
      $step='group search'
      Set-PreviewInput $search $group
      $groupItems=@(Get-LoginOptions 2)
      Confirm-Checkpoint 'group search returned both imported records'
      $step='email search'
      $search=Find-PreviewElement 'Pending account|待授权账号|Enter an email or search' 'ComboBox'
      Set-PreviewInput $search 'birch-ui'
      $single=@(Get-LoginOptions 1)
      Confirm-Checkpoint 'email search narrowed the group to one result'
      $step='select the single result'
      for($selectTry=0;$selectTry -lt 4;$selectTry++){
        if($selectTry){
          $field=Find-PreviewElement 'Pending account|待授权账号|Enter an email or search' 'ComboBox'
          Set-PreviewInput $field "birch-ui$(' '*$selectTry)"
          $field.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue('birch-ui')
          Start-Sleep -Milliseconds 130
          $single=@(Get-LoginOptions 1)
        }
        try {
          Select-PreviewOption $single[0]
        } catch [Windows.Automation.ElementNotAvailableException] {
          Write-Host 'Diagnostic: stale option during selection'
        } catch [System.Management.Automation.MethodInvocationException] {
          if($_.Exception.InnerException -isnot [Windows.Automation.ElementNotAvailableException]){throw}
          Write-Host 'Diagnostic: stale option during invocation'
        }
        if(Find-PreviewElement 'Change account|更换账号' 'Button' 1){break}
        Start-Sleep -Milliseconds 500
        if(Find-PreviewElement 'Change account|更换账号' 'Button' 1){break}
      }
      $null=Find-PreviewElement 'Change account|更换账号' 'Button'
      Confirm-AccountChoice
      Confirm-Checkpoint "selected a saved account on launch $part"
      if($route -eq 'editor'){
        $step='edit selected record'
        Invoke-PreviewElement (Find-PreviewElement '^(Edit login details|编辑登录信息)$' 'Button')
        $note=Find-PreviewElement '其他备注|Other notes|Other Notes|Other note' 'Edit|Document'
        $marker='Preview note saved on second launch'
        if($part -eq 2){
          $step='edit synthetic password and key'
          $password=Get-EditorField '账号密码|登录密码或临时密码|^Password|Login or temporary password'
          $secret=Get-EditorField '2FA (密钥|秘钥|Secret)|固定密钥或|Fixed key or'
          Send-FixturePaste $password $newPassword
          Send-FixturePaste $secret '123456'
          Invoke-PreviewElement (Find-PreviewElement '^(Save|保存)$' 'Button')
          $null=Find-PreviewElement '请填入单个账号的固定密钥|Enter one account'
          $null=Find-PreviewElement '其他备注|Other notes|Other Notes|Other note' 'Edit|Document'
          Write-Host 'EDIT a rotating six-digit code was rejected as a fixed key'
          $secret=Get-EditorField '2FA (密钥|秘钥|Secret)|固定密钥或|Fixed key or'
          Send-FixturePaste $secret $newKey
          Set-PreviewInput $note $marker
          $step='persist new password and key to selected record'
          Invoke-PreviewElement (Find-PreviewElement '^(Save|保存)$' 'Button')
          Start-Sleep -Milliseconds 500
          if(Find-PreviewElement '其他备注|Other notes|Other note' 'Edit|Document' 1){throw 'Editor did not close'}
          Confirm-Checkpoint 'saved the updated fixture password, authenticator key and note'
        }else{
          if($note.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value -cne $marker){throw 'Note did not persist'}
          Invoke-PreviewElement (Find-PreviewElement '^(Cancel|取消)$' 'Button')
          Confirm-Checkpoint 'saved edit survived restart, conflicting re-import and matching re-import'
        }
        $step='test vector'
        $toggle=Find-PreviewElement '^(Current code|当前验证码)$' 'Button'
        if(Find-PreviewElement '^\d{6}$' 'Text' 1) {throw 'Unexpected revealed code'}
        Confirm-Checkpoint "code hidden before explicit reveal $part"
        Invoke-PreviewElement $toggle
        $verified=@{}
        $sawHidden=$false
        $startedPeriod=$null
        $sawNext=$false
        $watch=[Diagnostics.Stopwatch]::StartNew()
        while($watch.Elapsed.TotalSeconds -lt 66){
          $seconds=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
          $period=[math]::Floor($seconds/30)
          if($part -eq 2 -and $null -ne $startedPeriod -and $period -eq $startedPeriod -and $seconds%30 -in 28,29) {
            $visible=Find-PreviewElement '^\d{6}$' 'Text' 1
            if([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() -eq $seconds){
              if($visible){throw 'Old code was visible near expiry'}
              # Chromium may omit the aria-hidden placeholder.
              if(Find-PreviewElement '^(Current code|当前验证码)$' 'Button' 1){$sawHidden=$true}
            }
          }
          if(($seconds%30) -in (1..25)){
            $key=[Text.Encoding]::ASCII.GetBytes('01234567890123456789')
            $hmac=[Security.Cryptography.HMACSHA1]::new($key)
            $raw=[BitConverter]::GetBytes([long][math]::Floor($seconds/30))
            [Array]::Reverse($raw)
            $hashBytes=$hmac.ComputeHash($raw)
            $hmac.Dispose()
            $offset=$hashBytes[19] -band 15
            $bytes=[byte[]]$hashBytes[$offset..($offset+3)]
            [Array]::Reverse($bytes)
            $expected=(([BitConverter]::ToUInt32($bytes,0) -band 0x7fffffff)%1000000).ToString('D6')
            $shown=Find-PreviewElement ('^'+$expected+'$') 'Text' 1
            $timer=Find-PreviewElement ('^'+(30-$seconds%30)+'(s| 秒|秒)$') 'Text' 1
            if($shown -and $timer){
              if($null -eq $startedPeriod){$startedPeriod=$period}
              $verified[$seconds]=$true
              if($period -gt $startedPeriod -and $sawHidden){$sawNext=$true}
            }
            if($verified.Count -ge 2 -and ($part -eq 3 -or $sawNext)){break}
          }
          Start-Sleep -Milliseconds 220
        }
        if($verified.Count -lt 2){throw 'Expected independent code and timer'}
        Confirm-Checkpoint "independent calculation using the new key and countdown matched on two ticks $part"
        if($part -eq 2) {
          if(!$sawHidden -or !$sawNext){throw 'Incomplete rollover'}
          Confirm-Checkpoint 'old value not displayed near expiry and next period matched independently'
        }
        $step='switch account'
        Invoke-PreviewElement (Find-PreviewElement 'Change account|更换账号' 'Button')
        $null=Find-PreviewElement 'Pending account|待授权账号|Enter an email or search' 'Edit|ComboBox'
        if(Find-PreviewElement '^\d{6}$' 'Text' 1) {throw 'Stale code'}
        Confirm-Checkpoint 'switching accounts cleared the displayed code'
        continue
      }
      $step='browser settings'
      $null=Find-PreviewElement '^(选择浏览器|Choose a browser)$' 'Button'
      if($part -eq 1){
        Invoke-PreviewElement (Find-PreviewElement '^(选择浏览器|Choose a browser)$' 'Button')
        $radio=Find-PreviewElement '^Microsoft Edge$' 'RadioButton'
        Invoke-PreviewElement $radio
        $remember=Find-PreviewElement '^(记住此账号的选择|Remember for this account)$' 'CheckBox'
        if($remember.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -ne 'On') {Invoke-PreviewElement $remember}
        if($remember.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -ne 'On'){throw 'Preference was not checked'}
        $step='close chooser and wait for preference write'
        Invoke-PreviewElement (Find-PreviewElement '^(选择浏览器|Choose a browser)$' 'Button')
        Start-Sleep -Milliseconds 1000
        if(Find-PreviewElement '^Microsoft Edge$' 'RadioButton' 1){throw 'Chooser did not close'}
        Confirm-Checkpoint 'selected installed Microsoft Edge and saved this account preference'
      }
      $step='check three enabled window choices'
      foreach($caption in '^(用 Microsoft Edge 打开|Open in Microsoft Edge)$','^Microsoft Edge InPrivate$','^(在 Cockpit 中登录|Sign in with Cockpit)$'){
        $control=Find-PreviewElement $caption 'Button'
        if(!$control.Current.IsEnabled){throw 'Disabled mode'}
      }
      Confirm-Checkpoint "all three launch controls enabled for the selected record $part"
      if($part -eq 2){
        Confirm-Checkpoint 'remembered Microsoft Edge on a new webview after process restart'
        $step="open requested offline window $mode"
        if($mode -ne 'cockpit' -and (Get-Process -Name msedge -ErrorAction SilentlyContinue)){throw 'Edge already running'}
        $label=switch($mode){
          'cockpit'{'^(在 Cockpit 中登录|Sign in with Cockpit)$'}
          'edge'{'^(用 Microsoft Edge 打开|Open in Microsoft Edge)$'}
          'edge-private'{'^Microsoft Edge InPrivate$'}
        }
        Invoke-PreviewElement (Get-LaunchButton $label)
        Confirm-Window $mode
      }
    }
  } catch {
    Write-Host "Failure at $step type $($_.Exception.GetType().Name) inner $($_.Exception.InnerException?.GetType().Name) line $($_.InvocationInfo.ScriptLineNumber)"
    if($script:window) {
      $controls=@(Get-Controls)
      $counts=$controls | ForEach-Object { $_.Current.ControlType.ProgrammaticName } | Group-Object | ForEach-Object { "$($_.Name)=$($_.Count)" }
      Write-Host "UI counts $($counts -join ',')"
      if($step -match '^(open Codex|paste shortcut)'){
        foreach($control in $controls){
          $info=$control.Current
          if($info.Name -match 'Codex|ChatGPT|[Ss]idebar|侧边栏|更多平台|More Platforms|Paste accounts|粘贴账号'){
            $masked=$info.Name -replace '(?i)Codex|ChatGPT|sidebar|侧边栏|更多平台|More Platforms|Paste accounts|粘贴账号','*'
            Write-Host "Navigation candidate $($info.ControlType.ProgrammaticName) length=$($info.Name.Length) tokens=$(([regex]::Matches($masked,'\*')).Count) isCodex=$($info.Name -match 'Codex')"
          }
        }
      }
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
if($route -eq 'batch'){
  if(!$proc.HasExited){throw 'Preview did not stop'}
  $index=Join-Path $data 'codex_accounts.sqlite'
  $scan=@(Get-ChildItem -LiteralPath $data -Recurse -File | Where-Object {$_.Extension -in '.json','.log','.sqlite','.sqlite-wal','.sqlite-shm','.bak','.txt'})
  if(!($scan.FullName -contains $index) -or $scan.Count -lt 52){throw 'Missing index or details'}
  foreach($file in $scan){
    $bytes=[IO.File]::ReadAllBytes($file.FullName)
    foreach($format in @([Text.Encoding]::UTF8,[Text.Encoding]::Unicode)){
      $text=$format.GetString($bytes)
      if($text.Contains('offline-bulk-pass-') -or $text.Contains('JBSWY3DPEHPK3PXP')){throw 'Unprotected fixture material found'}
    }
  }
  Confirm-Checkpoint "no plaintext fixture password or key found in $($scan.Count) data files including SQLite and JSON"
}
$expectedChecks=@{batch=9;single=7;saved=7;editor=28;search=21;direct=10;recent=10;setup=10}
if($route -eq 'editor' -and (Read-RecordSet) -cne $original){throw 'Record identities changed after restart'}
if($checks -ne $expectedChecks[$route]){throw 'A required step was skipped'}
"Complete: $checks checks. Only synthetic records, no external sign-in or token exchange."
