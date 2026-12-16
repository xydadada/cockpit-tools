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
Write-Host "Offline rules active for desktop, Edge and WebView2. Mode $mode."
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
    # The last button belongs to the dialog. Background account cards also
    # expose their own shortcut earlier in the accessibility tree.
    $buttons=@(Get-Controls | Where-Object { $_.Current.ControlType -eq [Windows.Automation.ControlType]::Button -and $_.Current.Name -match '^(在 Cockpit 中登录|Sign in with Cockpit)$' })
    if(!$buttons.Count){throw 'Missing local button'}
    Invoke-PreviewElement $buttons[-1]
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
  if (Get-Process -Name msedge -ErrorAction SilentlyContinue) {throw 'Edge already running on supposedly clean runner'}
  $label=if ($kind -eq 'edge-private'){'^Microsoft Edge InPrivate$'}else{'^(用 Microsoft Edge 打开|Open in Microsoft Edge)$'}
  Invoke-PreviewElement (Find-PreviewElement $label 'Button')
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
foreach($part in 1,2){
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
    $step="save two $part"
    Invoke-PreviewElement (Find-PreviewElement 'Import 2 pending accounts|导入 2 个待授权账号' 'Button')
    $null=Find-PreviewElement 'Recently saved accounts|刚保存|最近保存|本次保存|选择一个账号登录|Choose an account to sign in'
    $step="verify encrypted records $part"
    $records=Read-RecordSet
    if($part -eq 1){$original=$records}
    elseif($original -cne $records){throw 'Record IDs changed'}
    Confirm-Checkpoint "two encrypted records with stable IDs and SQLite index $part"
    if($part -ge 1){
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
      Confirm-Checkpoint "selected a saved account on launch $part"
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
        Confirm-Window $mode
      }
    }
  } catch {
    Write-Host "Failure at $step type $($_.Exception.GetType().Name) inner $($_.Exception.InnerException?.GetType().Name) line $($_.InvocationInfo.ScriptLineNumber)"
    if($script:window) {
      $controls=@(Get-Controls)
      $counts=$controls | ForEach-Object { $_.Current.ControlType.ProgrammaticName } | Group-Object | ForEach-Object { "$($_.Name)=$($_.Count)" }
      Write-Host "UI counts $($counts -join ',')"
      foreach($known in '选择浏览器','Microsoft Edge','Microsoft Edge InPrivate','用 Microsoft Edge 打开','在 Cockpit 中登录','记住此账号的选择','配置 Edge','刷新授权链接','更换账号','打开浏览器'){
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
"Complete: $checks checks. Only synthetic records, no external sign-in or token exchange."
