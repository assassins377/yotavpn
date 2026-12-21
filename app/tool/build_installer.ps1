$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot/../..").Path
$compiler = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe"
if ($env:GITHUB_ACTIONS -eq 'true') {
  $package = Join-Path $env:RUNNER_TEMP 'inno-6.7.4.exe'
  $tools = Join-Path $env:RUNNER_TEMP 'inno-compiler'
  Invoke-WebRequest 'https://github.com/jrsoftware/issrc/releases/download/is-6_7_4/innosetup-6.7.4.exe' -OutFile $package
  if ((Get-FileHash $package -Algorithm SHA256).Hash -ne 'a549929319f9120716677c685535ca4671e4b937b5fdc87e2585f32d8eb30e8c') {
    throw 'Compiler checksum mismatch'
  }
  $install = Start-Process $package -Wait -PassThru -ArgumentList @('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/SP-',('/DIR="' + $tools + '"'))
  if ($install.ExitCode -ne 0) { throw 'Inno Setup installation failed' }
  $compiler = Join-Path $tools 'ISCC.exe'
}
if (!(Test-Path $compiler)) { throw "Inno Setup 6 not found" }
$manifest = Get-Content "$root/app/pubspec.yaml" -Raw
if ($manifest -notmatch '(?m)^version: (\d+\.\d+\.\d+)\+\d+\s*$') { throw 'Invalid version' }
$version = $Matches[1]
& $compiler "/DAppVersion=$version" "$root/packaging/windows/yotavpn.iss"
if ($LASTEXITCODE -ne 0) { throw 'ISCC failed' }
$exe = "$root/app/build/installer/yotavpn-$version-windows-x64-setup.exe"
# The smoke test is confined to a disposable Windows CI runner.
if ($env:GITHUB_ACTIONS -ne 'true') { return }
$dest = Join-Path $env:RUNNER_TEMP "YotaVPN install test"
$flags = @('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/SP-')
foreach ($pass in 1,2) {
  $setup = Start-Process -FilePath $exe -ArgumentList ($flags + ('/DIR="' + $dest + '"')) -PassThru -Wait
  if ($setup.ExitCode -ne 0) { throw "Installation failed on pass $pass" }
  foreach ($file in 'yotavpn.exe','yotavpnd.exe','yotacore.dll','yota-guard.exe','data/app.so','data/icudtl.dat') {
    if (!(Test-Path "$dest/$file")) { throw "Missing $file" }
  }
}
$remove = Start-Process -FilePath "$dest/unins000.exe" -ArgumentList $flags -Wait -PassThru
if ($remove.ExitCode -ne 0 -or (Test-Path "$dest/yotavpn.exe")) { throw 'Uninstall failed' }
