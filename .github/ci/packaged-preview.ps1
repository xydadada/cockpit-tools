# On a fresh GitHub VM, drive only the shipped Cockpit window with Windows
# accessibility patterns. No desktop-wide queries, screenshots or clipboard.
$ErrorActionPreference='Stop'
if ($env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or $env:GITHUB_REPOSITORY -cne 'xydadada/cockpit-tools' -or $env:GITHUB_REF -cne 'refs/heads/codex/preview-ui-19f0') { throw 'Only on the fork disposable machine' }
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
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
  elseif ($item.TryGetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern,[ref]$action)) {$action.Expand()}
  elseif ($item.TryGetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern,[ref]$action)) {$action.Select()}
  elseif ($item.TryGetCurrentPattern([Windows.Automation.TogglePattern]::Pattern,[ref]$action)) {$action.Toggle()}
  else {throw 'Unsupported control'}
  Start-Sleep -Milliseconds 450
}
function Set-PreviewInput([object]$item,[string]$text) {
  $item.SetFocus()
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
      Set-PreviewInput $field ($wanted+' ')
      Set-PreviewInput $field $wanted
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
function Read-RecordSet {
  $files=@(Get-ChildItem -LiteralPath $details -Filter '*.json' -File)
  if ($files.Count -ne 2 -or !(Test-Path -LiteralPath (Join-Path $data 'codex_accounts.sqlite'))){throw 'Expected two records'}
  foreach ($entry in $files) {
    $body=[IO.File]::ReadAllText($entry.FullName)
    if(!$body.Contains('ciphertext') -or $body -match 'offline-first-qa|offline-second-qa|JBSWY3DPEHPK3PXP|GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ') {throw 'Expected encrypted record'}
  }
  ($files.Name | Sort-Object) -join ','
}
foreach($part in 1,2,3){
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
    $null=Find-PreviewElement '^Codex$' 'Button'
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
    if($part -ge 2){
      $step='account picker'
      Invoke-PreviewElement (Find-PreviewElement '^OAuth (Authorization|授权)$' 'Button')
      Start-Sleep -Milliseconds 650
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
      for($selectTry=0;$selectTry -lt 3;$selectTry++){
        if($selectTry){
          $field=Find-PreviewElement 'Pending account|待授权账号|Enter an email or search' 'ComboBox'
          Set-PreviewInput $field 'birch-ui'
          $single=@(Get-LoginOptions 1)
        }
        try {Invoke-PreviewElement $single[0]} catch [System.Management.Automation.MethodInvocationException] {
          Write-Host "Diagnostic: stale option type $($_.Exception.InnerException?.GetType().Name)"
        }
        if(Find-PreviewElement 'Change account|更换账号' 'Button' 1){break}
        Start-Sleep -Milliseconds 500
        if(Find-PreviewElement 'Change account|更换账号' 'Button' 1){break}
      }
      $null=Find-PreviewElement 'Change account|更换账号' 'Button'
      Confirm-Checkpoint "selected a saved account after restart $part"
      $step='edit selected record'
      Invoke-PreviewElement (Find-PreviewElement '^(Edit login details|编辑登录信息)$' 'Button')
      $note=Find-PreviewElement '其他备注|Other notes|Other Notes|Other note' 'Edit|Document'
      $marker='Preview note saved on second launch'
      if($part -eq 2){
        Set-PreviewInput $note $marker
        Invoke-PreviewElement (Find-PreviewElement '^(Save|保存)$' 'Button')
        Start-Sleep -Milliseconds 500
        if(Find-PreviewElement '其他备注|Other notes|Other note' 'Edit|Document' 1){throw 'Editor did not close'}
        Confirm-Checkpoint 'saved a note without editing credentials'
      }else{
        if($note.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).Current.Value -cne $marker){throw 'Note did not persist'}
        Invoke-PreviewElement (Find-PreviewElement '^(Cancel|取消)$' 'Button')
        Confirm-Checkpoint 'saved note survived another process restart and duplicate import'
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
      while($watch.Elapsed.TotalSeconds -lt 47){
        $seconds=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        $period=[math]::Floor($seconds/30)
        if($part -eq 2 -and $null -ne $startedPeriod -and $period -eq $startedPeriod -and $seconds%30 -in 28,29) {
          $hidden=Find-PreviewElement '^••••••$' 'Text' 1
          $visible=Find-PreviewElement '^\d{6}$' 'Text' 1
          if([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() -eq $seconds){
            if($visible){throw 'Old code was visible near expiry'}
            # Chromium may omit the aria-hidden placeholder.
            if(Find-PreviewElement '^(Current code|当前验证码)$' 'Button' 1){$sawHidden=$true}
          }
        }
        if(($seconds%30) -in (1..25)){
          $key=[Text.Encoding]::ASCII.GetBytes('12345678901234567890')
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
      Confirm-Checkpoint "independent public vector and countdown matched on two ticks $part"
      if($part -eq 2) {
        if(!$sawHidden -or !$sawNext){throw 'Incomplete rollover'}
        Confirm-Checkpoint 'old value not displayed near expiry and next period matched independently'
      }
      $step='switch account'
      Invoke-PreviewElement (Find-PreviewElement 'Change account|更换账号' 'Button')
      $null=Find-PreviewElement 'Pending account|待授权账号|Enter an email or search' 'Edit|ComboBox'
      if(Find-PreviewElement '^\d{6}$' 'Text' 1) {throw 'Stale code'}
      Confirm-Checkpoint 'switching accounts cleared the displayed code'
    }
  } catch {
    Write-Host "Failure at $step type $($_.Exception.GetType().Name) inner $($_.Exception.InnerException?.GetType().Name) line $($_.InvocationInfo.ScriptLineNumber)"
    if($script:window) {
      $controls=@(Get-Controls)
      $reported=@{}
      $counts=$controls | ForEach-Object { $_.Current.ControlType.ProgrammaticName } | Group-Object | ForEach-Object { "$($_.Name)=$($_.Count)" }
      Write-Host "UI counts $($counts -join ',')"
      foreach($c in $controls) {
        $state=$c.Current
        if($state.Name -match 'Codex|授权|OAuth|粘贴|邮箱|授权账号|输入分组|Paste|Pending|group|account|保存|导入|账号|分组|创建|登录|Create|auth|sign in|Preview test|关闭|^Close$|^Show$|^Hide$' -and $state.Name -notmatch '@|offline-|----|https?://|\.invalid|secret=|\d{6}|[A-Z2-7]{16,}' -and $state.Name.Length -lt 100) {
          $marker="UI marker $($state.ControlType.ProgrammaticName) $($state.Name)"
          if(!$reported[$marker]){Write-Host $marker; $reported[$marker]=$true}
        }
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
