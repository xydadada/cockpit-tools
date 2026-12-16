$ErrorActionPreference='Stop'
if ($env:GITHUB_REPOSITORY -cne 'xydadada/cockpit-tools' -or $env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or
    $env:GITHUB_REF -cne 'refs/heads/codex/password-manager-windows-ci') { throw 'Only run in a disposable fork workflow' }
$source = (Resolve-Path (Join-Path $PSScriptRoot '../../../src-tauri/src/modules')).Path
$src = Join-Path $PSScriptRoot 'src'
foreach ($file in 'edge_pipe.rs','edge_stdio.rs','edge_session.rs','codex_saved_login.rs','codex_login_fields.rs') {
  Copy-Item -LiteralPath (Join-Path $source $file) -Destination $src
}
# Only omit the Tauri configuration command and its registry writer. The
# browser must reach the original entry point through a real native port.
$hostSource = [IO.File]::ReadAllText((Join-Path $source 'edge_host.rs')).Replace("`r`n","`n")
$boundary = $hostSource.IndexOf("#[cfg(windows)]`nfn register()")
if ($boundary -le 0 -or !$hostSource.Substring(0,$boundary).Contains('stdio::verify()')) {throw 'Unexpected native host layout'}
[IO.File]::WriteAllText((Join-Path $src 'edge_host.rs'),$hostSource.Substring(0,$boundary))
cargo build --locked --manifest-path (Join-Path $PSScriptRoot 'Cargo.toml')
if ($LASTEXITCODE) {throw 'Fixture failed to compile'}
$scope='test_'+[Guid]::NewGuid().ToString('N')
$leaf='tools.cockpit.'+$scope
$run=Join-Path $env:RUNNER_TEMP $scope
$null=New-Item -ItemType Directory -Path $run
$exe=(Resolve-Path -LiteralPath (Join-Path $PSScriptRoot 'target/debug/edge-native-check.exe')).Path
$env:COCKPIT_TEMPORARY_NATIVE_TEST=$leaf
$manifest=Join-Path $run 'status-only.json'
$origin='chrome-extension://dmmiammlogakijjligamlkondmoipiab/'
$payload=@{name=$leaf;description='Temporary isolated offline Cockpit development test';path=$exe;type='stdio';allowed_origins=@($origin)}
[IO.File]::WriteAllText($manifest,($payload|ConvertTo-Json -Compress))
$names='Software\Microsoft\Edge\NativeMessagingHosts'
$parent=[Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($names)
if (!$parent) { throw 'Existing host registry parent required' }
if ($parent.GetSubKeyNames() -contains $leaf){throw 'Expected a new temporary name'}
$key=$null
try {
  $key=$parent.CreateSubKey($leaf,[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree,[Microsoft.Win32.RegistryOptions]::Volatile)
  $key.SetValue('',$manifest,[Microsoft.Win32.RegistryValueKind]::String)
  $key.Flush()
  & node (Join-Path $PSScriptRoot 'run.cjs')
  $code=$LASTEXITCODE
} finally {
  if ($key) {
    $ours=$key.GetValue('') -ceq $manifest -and $key.ValueCount -eq 1 -and $key.SubKeyCount -eq 0
    $key.Dispose()
    if (!$ours) {throw 'Unexpected change to the temporary key'}
    $parent.DeleteSubKey($leaf,$true)
  }
  $removed=$parent.GetSubKeyNames() -notcontains $leaf
  $parent.Dispose()
  $env:COCKPIT_TEMPORARY_NATIVE_TEST=$null
  if (!$removed) {throw 'Temporary registration still present'}
  $data=[ordered]@{temporaryHost=$leaf;registrationRemoved=$removed;extensionChange='Replaced the native name with a random test name in a private copy';hostScope='Isolated offline desktop, official production source for native port, grants and IPC';binarySha256=(Get-FileHash -LiteralPath $exe).Hash}
  [IO.File]::WriteAllText((Join-Path $run 'registration.json'),($data|ConvertTo-Json))
  Write-Output "Temporary native host removed: $removed"
}
if($code -ne 0){exit $code}
