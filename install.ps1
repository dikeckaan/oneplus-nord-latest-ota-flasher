<#
.SYNOPSIS
  OnePlus Nord (avicii): stock OxygenOS 10 (fresh MSM restore) -> OxygenOS 12 firmware -> custom ROM.

.DESCRIPTION
  After an MSM Download Tool restore the Nord is on OxygenOS 10 firmware. Current custom ROMs
  and their recoveries need OxygenOS 12 (F.xx) firmware; their recovery crashes/bounces to
  fastboot on OOS 10 firmware. The bootloader refuses critical partitions
  ("Flashing is not allowed for Critical Partitions"), but stock recovery's fastbootd accepts them.

  Steps:
    1. adb -> bootloader, unlock bootloader (fastboot flashing unlock_critical, confirm on phone)
    2. fastboot reboot fastboot (stock fastbootd, still present after MSM)
    3. flash all 17 firmware partitions to both slots
    4. flash the ROM's recovery to recovery_a/recovery_b
    5. reboot to recovery, wait for "Apply from ADB", adb sideload the ROM
    6. you: Factory reset -> Format data, Reboot system now

.PARAMETER Firmware
  Optional. Default: the official OxygenOS 12.1 F.24 full OTA URL below; only the 17 firmware
  images (~260 MB) are fetched from it with HTTP Range requests, not the whole 4.16 GB.
  Also accepts: a local or http(s) full OTA zip (payload.bin), a recovery-flashable firmware zip
  (firmware-update/*.img), or a folder with abl.img ... xbl_config.img.
  Full OTA / URL needs Python 3 (no extra modules).

.PARAMETER Recovery
  Your ROM's recovery.img (from the ROM's thread). Asked for if missing in -Mode Rom.

.PARAMETER Rom
  Your ROM zip to sideload. Asked for if missing in -Mode Rom.

.PARAMETER Example
  Instead of your own ROM, download AxionOS for avicii as an example ROM
  (latest build + its recovery from https://cdn.axionos.org/#avicii).

.PARAMETER Variant
  VANILLA (no Google apps) or GMS, for -Example. Asked for if missing.

.PARAMETER Mode
  Firmware : only the latest OxygenOS 12 firmware (both slots). The ROM's recovery is flashed too
             if you pass -Recovery. Then flash your own ROM.
  Rom      : firmware + your ROM's recovery + your ROM (-Recovery/-Rom, or -Example).
  Omitted  : you are asked (Rom if -Rom is given).

.PARAMETER Cache
  Where auto-downloaded files go. Default: .\downloads next to the script.

.PARAMETER PlatformTools
  Folder with adb.exe and fastboot.exe. Defaults to PATH. Use platform-tools 35+.

.PARAMETER DryRun
  Check files and device, print every command, flash nothing.

.EXAMPLE
  .\install.ps1
  Asks: firmware only, or full ROM (then for your ROM files, or to download the AxionOS example).

.EXAMPLE
  .\install.ps1 -Mode Firmware
  Only puts the latest OxygenOS 12 firmware on the phone.

.EXAMPLE
  .\install.ps1 -Firmware .\OnePlus_Nord_11-F-23-AC01AA_global_firmware.zip -Recovery .\recovery.img -Rom .\axion-...-avicii.zip
#>
[CmdletBinding()]
param(
  [string] $Firmware,
  [string] $Recovery,
  [string] $Rom,
  [switch] $Example,
  [ValidateSet('VANILLA','GMS')] [string] $Variant = 'VANILLA',
  [ValidateSet('Firmware','Rom')] [string] $Mode,
  [string] $Cache,
  [string] $PlatformTools,
  [switch] $DryRun
)
$ErrorActionPreference = 'Stop'
# Official OnePlus full OTA: OxygenOS 12.1 AC2003_11_F.24 (EU), 4159903321 bytes. Same firmware as
# F.23 global except abl. Links on OnePlus' CDN can expire; pass -Firmware to use another source.
$F24Url = 'https://gauss-componentotamanual.allawnofs.com/remove-3db9f9055320d8563a36ae751e406139/component-ota/25/10/15/cfc0469eed9f42e78df8c9f4138672c4.zip'
$AxionApi = 'https://cdn.axionos.org/api/list/avicii'
$Parts = 'abl','aop','bluetooth','devcfg','dsp','featenabler','hyp','imagefv','keymaster','logo',
         'modem','qupfw','storsec','tz','uefisecapp','xbl','xbl_config'

function Say($m, $c = 'Cyan') { Write-Host "==> $m" -ForegroundColor $c }
function Fail($m) {
  Write-Host "XX  $m" -ForegroundColor Red
  if ($script:work -and (Test-Path $script:work)) { Remove-Item -Recurse -Force $script:work }
  exit 1
}
function Ask($m) { Write-Host ">>  $m" -ForegroundColor Yellow }

# --- tools -----------------------------------------------------------------
if ($PlatformTools) { $adb = Join-Path $PlatformTools 'adb.exe'; $fb = Join-Path $PlatformTools 'fastboot.exe' }
else { $adb = (Get-Command adb.exe -ErrorAction SilentlyContinue).Source; $fb = (Get-Command fastboot.exe -ErrorAction SilentlyContinue).Source }
if (-not $adb -or -not (Test-Path $adb) -or -not $fb -or -not (Test-Path $fb)) { Fail 'adb.exe / fastboot.exe not found. Pass -PlatformTools <folder>.' }

# run a native tool, merge stderr, never throw on stderr text
function Run($exe, [string[]] $a) {
  $q = ($a | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } }) -join ' '
  if ($DryRun -and ($a[0] -in 'flash','flashing','reboot','sideload')) { Write-Host "    [dry-run] $(Split-Path $exe -Leaf) $q"; return '' }
  $out = cmd /c "`"$exe`" $q 2>&1"
  return ($out | Out-String)
}
function FbState { (Run $fb @('devices')).Trim() }
function AdbState { $l = (Run $adb @('devices')) -split "`r?`n" | Select-Object -Skip 1 | Where-Object { $_ -match '\S' } | Select-Object -First 1; if ($l) { $l.Trim() } else { '' } }
function Wait-Until([scriptblock] $cond, [int] $sec, [string] $what) {
  $t = [DateTime]::Now.AddSeconds($sec)
  while ([DateTime]::Now -lt $t) { if (& $cond) { return $true }; Start-Sleep 2 }
  Fail "Timed out waiting for: $what"
}

$ver = (Run $adb @('version')) -split "`n" | Select-Object -First 2
Say "Using $adb ($(($ver[1]).Trim()))"

# --- what to install -------------------------------------------------------
function Choose($question, $options) {
  if ([Console]::IsInputRedirected) { Fail "$question - not interactive. Pass -Mode Firmware|Rom, and for Rom either -Rom + -Recovery or -Example [-Variant VANILLA|GMS]." }
  Write-Host ''; Write-Host $question -ForegroundColor White
  for ($i = 0; $i -lt $options.Count; $i++) { Write-Host ("  [{0}] {1}" -f ($i + 1), $options[$i]) }
  while ($true) {
    $a = Read-Host "Choose 1-$($options.Count)"
    if ($a -match '^\d+$' -and [int]$a -ge 1 -and [int]$a -le $options.Count) { return [int]$a }
  }
}
if (-not $Mode) {
  if ($Rom) { $Mode = 'Rom' }
  else {
    $c = Choose 'What do you want to install?' @(
      'Firmware only  - latest OxygenOS 12.1 firmware (F.24) on both slots; flash your own ROM afterwards',
      'Full ROM       - firmware + your ROM''s recovery + your ROM')
    $Mode = @('Firmware', 'Rom')[$c - 1]
  }
}
function Ask-Path($what, $filter) {
  while ($true) {
    $p = (Read-Host "Path to $what").Trim().Trim('"')
    if ($p -and (Test-Path $p -PathType Leaf) -and $p -like $filter) { return $p }
    Write-Host "    not found or not a $filter file" -ForegroundColor Yellow
  }
}
if ($Mode -eq 'Rom' -and (-not $Rom -or -not $Recovery) -and -not $Example) {
  $c = Choose 'Which ROM?' @(
    'My own ROM     - enter the paths to the ROM zip and its recovery.img',
    'Example: AxionOS - download the latest AxionOS for avicii and its recovery')
  if ($c -eq 2) { $Example = $true }
  else {
    if (-not $Rom) { $Rom = Ask-Path 'the ROM zip' '*.zip' }
    if (-not $Recovery) { $Recovery = Ask-Path "the ROM's recovery.img" '*.img' }
  }
}
if ($Example -and -not $PSBoundParameters.ContainsKey('Variant')) {
  $c = Choose 'Which AxionOS build?' @(
    'VANILLA - no Google apps (add GApps yourself if needed)',
    'GMS     - with Google Play services')
  $Variant = @('VANILLA', 'GMS')[$c - 1]
}
Say "Mode: $Mode$(if ($Example) { " (example ROM: AxionOS $Variant)" })" Green

# --- inputs ----------------------------------------------------------------
if (-not $Cache) { $Cache = Join-Path $PSScriptRoot 'downloads' }
function Get-File($url, $dest, [int64] $size) {
  if ((Test-Path $dest) -and (Get-Item $dest).Length -eq $size) { Say "Cached: $dest" Green; return }
  New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
  Say "Downloading $(Split-Path $dest -Leaf) ($([math]::Round($size/1MB)) MB)"
  for ($i = 1; $i -le 5; $i++) {
    & curl.exe -L -C - --retry 3 --progress-bar -o $dest $url
    if ((Test-Path $dest) -and (Get-Item $dest).Length -eq $size) { return }
  }
  Fail "Download failed: $url"
}
if ($Mode -eq 'Rom' -and $Example -and (-not $Recovery -or -not $Rom)) {
  Say "Looking up the latest AxionOS ($Variant) for avicii"
  $list = (Invoke-RestMethod $AxionApi -UseBasicParsing).files
  if (-not $Recovery) {
    $r = $list | Where-Object name -eq 'recovery.img' | Select-Object -First 1
    if (-not $r) { Fail 'recovery.img not found on the AxionOS CDN.' }
    $Recovery = Join-Path $Cache ('axion-recovery-' + ([datetime]$r.date).ToString('yyyyMMdd') + '.img')
    Get-File ("https://cdn.axionos.org" + $r.url) $Recovery $r.size
  }
  if (-not $Rom) {
    $zr = $list | Where-Object { $_.name -like "axion-*-OFFICIAL-$Variant-avicii.zip" } | Sort-Object { [datetime]$_.date } | Select-Object -Last 1
    if (-not $zr) { Fail "No $Variant AxionOS build found." }
    Say "Latest: $($zr.name)" Green
    $Rom = Join-Path $Cache $zr.name
    Get-File ("https://cdn.axionos.org" + $zr.url) $Rom $zr.size
  }
}
if ($Mode -eq 'Firmware') { $Rom = $null }
if (-not $Firmware) { $Firmware = $F24Url; Say 'Firmware: OxygenOS 12.1 F.24 (official OTA, firmware images only)' }
$fwRemote = $Firmware -match '^https?://'
foreach ($f in @($Recovery | Where-Object { $_ }) + @($Rom | Where-Object { $_ }) + @($Firmware | Where-Object { -not $fwRemote })) { if (-not (Test-Path $f)) { Fail "Not found: $f" } }
if (-not $fwRemote) { $Firmware = (Resolve-Path $Firmware).Path }
if ($Recovery) { $Recovery = (Resolve-Path $Recovery).Path }
if ($Rom) { $Rom = (Resolve-Path $Rom).Path }

$work = Join-Path $env:TEMP ('avicii-fw-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$fwDir = $null
if ($fwRemote) { $names = @('payload.bin') }
if (-not $fwRemote -and (Get-Item $Firmware).PSIsContainer) {
  $fwDir = if (Test-Path (Join-Path $Firmware 'firmware-update')) { Join-Path $Firmware 'firmware-update' } else { $Firmware }
} else {
  if (-not $fwRemote) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $z = [IO.Compression.ZipFile]::OpenRead($Firmware)
    $names = $z.Entries | ForEach-Object FullName
  }
  if ($names -contains 'payload.bin') {
    if ($z) { $z.Dispose() }
    $py = (Get-Command python -ErrorAction SilentlyContinue).Source
    if (-not $py) { Fail 'Full OTA zip / URL needs Python 3 (python.org or winget install Python.Python.3.12).' }
    Say "Extracting firmware from payload.bin (this takes a minute)"
    $out = & $py -I (Join-Path $PSScriptRoot 'tools\payload_extract.py') $Firmware $work @Parts 2>&1 | Out-String
    Write-Host $out
    if ($out -match 'MISMATCH|Error|Traceback') { Fail 'Firmware extraction failed.' }
    $fwDir = $work
  } else {
    New-Item -ItemType Directory -Force $work | Out-Null
    foreach ($e in $z.Entries) {
      if ($e.FullName -match '^firmware-update/([^/]+\.img)$' -and ($Parts -contains ($Matches[1] -replace '\.img$'))) {
        [IO.Compression.ZipFileExtensions]::ExtractToFile($e, (Join-Path $work $Matches[1]), $true)
      }
    }
    $z.Dispose(); $fwDir = $work
  }
}
$missing = $Parts | Where-Object { -not (Test-Path (Join-Path $fwDir "$_.img")) }
if ($missing) { Fail "Firmware images missing: $($missing -join ', ')" }
Say "Firmware: 17/17 images in $fwDir" Green

if ($Recovery -and (Get-Item $Recovery).Length -lt 32MB) { Fail 'recovery.img looks too small.' }
if ($Rom) {
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $z = [IO.Compression.ZipFile]::OpenRead($Rom); $ok = ($z.Entries | ForEach-Object FullName) -contains 'payload.bin'; $z.Dispose()
  if (-not $ok) { Fail 'ROM zip has no payload.bin - is it the right file?' }
}

# --- 1. get to bootloader ---------------------------------------------------
if (-not (FbState)) {
  $s = AdbState
  if ($s -notmatch '\sdevice$') { Fail "Connect the phone booted into Android with USB debugging allowed (adb state: '$s')." }
  $dev = (Run $adb @('shell','getprop','ro.product.device')).Trim()
  if ($dev -notin 'Nord','avicii') { Fail "This is not a OnePlus Nord (ro.product.device=$dev)." }
  Say 'Rebooting to bootloader'
  Run $adb @('reboot','bootloader') | Out-Null
  if (-not $DryRun) { Wait-Until { FbState } 60 'fastboot' | Out-Null }
}
if (-not $DryRun -or (FbState)) {
  $info = Run $fb @('oem','device-info')
  if ($info -match 'Device unlocked: false') {
    Say 'Bootloader is locked. Sending unlock (THIS WIPES THE PHONE).' Yellow
    Run $fb @('flashing','unlock_critical') | Out-Null
    Ask 'On the phone: volume keys to "UNLOCK THE BOOTLOADER", then power button.'
    if (-not $DryRun) {
      Wait-Until { $i = Run $fb @('oem','device-info'); if ($i -match 'Device unlocked: true') { return $true }
                   if ((AdbState) -match '\sdevice$') { Run $adb @('reboot','bootloader') | Out-Null }; $false } 600 'bootloader unlock' | Out-Null
    }
  }
  Say 'Bootloader unlocked' Green
}

# --- 2. fastbootd ------------------------------------------------------------
Say 'Rebooting to fastbootd (stock recovery)'
Run $fb @('reboot','fastboot') | Out-Null
if (-not $DryRun) {
  Wait-Until { (Run $fb @('getvar','is-userspace')) -match 'is-userspace: yes' } 120 'fastbootd' | Out-Null
}

# --- 3. firmware -------------------------------------------------------------
Say 'Flashing firmware to both slots'
foreach ($slot in 'b','a') { foreach ($p in $Parts) {
  $o = Run $fb @('flash', "${p}_$slot", (Join-Path $fwDir "$p.img"))
  if ($o -match 'FAILED') { Fail "flash ${p}_$slot failed:`n$o" }
  if (-not $DryRun) { Write-Host "    ${p}_$slot OK" }
} }

# --- 4. recovery -------------------------------------------------------------
if ($Recovery) {
  Say 'Flashing recovery to both slots'
  foreach ($slot in 'a','b') {
    $o = Run $fb @('flash', "recovery_$slot", $Recovery)
    if ($o -match 'FAILED') { Fail "flash recovery_$slot failed:`n$o" }
  }
}
if ($Mode -eq 'Firmware') {
  if (Test-Path $work) { Remove-Item -Recurse -Force $work }
  Run $fb @('reboot','bootloader') | Out-Null
  Say 'Firmware done. The phone is in the bootloader.' Green
  if ($Recovery) { Ask 'Your recovery is flashed: Recovery mode -> install your ROM, then Format data.' }
  else { Ask "Now flash your ROM's recovery (fastboot flash recovery_a/recovery_b) and install the ROM." }
  Ask 'Stock OxygenOS 10 is not meant to run on this firmware; install a ROM before using the phone.'
  exit 0
}

# --- 5. sideload -------------------------------------------------------------
Say 'Rebooting to recovery'
Run $fb @('reboot','recovery') | Out-Null
Ask 'If the phone lands in the fastboot menu instead: volume keys to "Recovery mode", power button.'
Ask 'In recovery: Apply update -> Apply from ADB.'
if (-not $DryRun) {
  Wait-Until { if ((FbState) -match 'fastboot') { Run $fb @('reboot','recovery') | Out-Null }; (AdbState) -match 'sideload' } 600 'adb sideload mode' | Out-Null
}
Say 'Sideloading ROM (stopping at ~47% with "Total xfer: 1.00x" is normal)'
if ($DryRun) { Write-Host "    [dry-run] adb sideload $Rom" } else { cmd /c "`"$adb`" sideload `"$Rom`"" }

Say 'Finish on the phone:' Green
Ask '1. Back -> Factory reset -> Format data/factory reset -> confirm'
Ask '2. Reboot system now (first boot takes a few minutes)'
if (Test-Path $work) { Remove-Item -Recurse -Force $work }
