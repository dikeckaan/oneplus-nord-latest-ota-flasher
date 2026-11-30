# oneplus-nord-latest-ota-flasher

OnePlus Nord (`avicii`, AC2001/AC2003): from a fresh **MSM Download Tool** restore (OxygenOS 10) to
any current custom ROM (for example [AxionOS](https://cdn.axionos.org/#avicii)), in one script, without flashing
OxygenOS 11 and 12 first.

![install.ps1 asking what to install](docs/menu.png)

## The problem

- The Nord's MSM package restores **OxygenOS 10.5.x** firmware.
- Current ROMs (Android 15/16) and their recoveries are built for **OxygenOS 12 (F.xx) firmware**.
  On OOS 10 firmware their recovery never starts. The phone falls back to the fastboot menu or a
  Qualcomm CrashDump screen.
- Flashing the firmware from the bootloader fails for everything except `modem`:
  `FAILED (remote: 'Flashing is not allowed for Critical Partitions')`.
  `fastboot flashing unlock_critical` answers `Device already : unlocked!` on an unlocked phone,
  and relocking to retry does not take.

## The fix

Stock OxygenOS 10 recovery, which MSM puts back, includes **fastbootd**. fastbootd *does* accept the
critical partitions. So the order is:

1. Unlock the bootloader (`fastboot flashing unlock_critical`, confirm on the phone).
2. `fastboot reboot fastboot` → stock fastbootd.
3. Flash the 17 OxygenOS 12 firmware partitions to **both** slots.
4. Only now replace stock recovery with the ROM's recovery. The order matters because fastbootd
   lives in stock recovery.
5. Boot recovery → *Apply from ADB* → `adb sideload rom.zip` → *Format data* → reboot.

`install.ps1` does steps 1–5 and waits for you wherever the phone needs a button press.

## Requirements

- Windows 10/11 (uses the built-in `curl.exe`), [platform-tools](https://developer.android.com/tools/releases/platform-tools)
  35 or newer. Old `adb` builds bundled with other tools break sideload.
- Python 3 (no extra modules), only when the firmware comes from a full OTA zip or URL (the default).
- OnePlus USB drivers (the phone's built-in "OnePlus Device Driver" CD-ROM installs them).
- Phone freshly restored with MSM, booted, **USB debugging** and **OEM unlocking** enabled.

## Usage

### Run it

```powershell
.\install.ps1 -PlatformTools C:\platform-tools
```

The script asks what to install:

```
What do you want to install?
  [1] Firmware only  - latest OxygenOS 12.1 firmware (F.24) on both slots; flash your own ROM afterwards
  [2] Full ROM       - firmware + your ROM's recovery + your ROM
```

For a full ROM it asks for the paths to your ROM zip and its `recovery.img`, or offers to download
[AxionOS](https://cdn.axionos.org/#avicii) as an example ROM (VANILLA or GMS).

- Firmware: pulled straight from the official OxygenOS 12.1 **F.24** full OTA. Only the 17 firmware
  images (~260 MB) are fetched with HTTP Range requests, not the whole 4.16 GB. Every image is
  checked against the SHA-256 in the OTA manifest.
- Downloads are cached in `.\downloads` and resumed if interrupted.

### Without questions

```powershell
# your ROM
.\install.ps1 -Mode Rom -Rom .\rom.zip -Recovery .\recovery.img -PlatformTools C:\platform-tools
# firmware only
.\install.ps1 -Mode Firmware -PlatformTools C:\platform-tools
# example ROM (AxionOS)
.\install.ps1 -Mode Rom -Example -Variant GMS -PlatformTools C:\platform-tools
# your own firmware source instead of the F.24 OTA
.\install.ps1 -Firmware .\OnePlus_Nord_11-F-23-AC01AA_global_firmware.zip -Rom .\rom.zip -Recovery .\recovery.img
```

`-Firmware` accepts:
- a recovery-flashable firmware zip (`firmware-update/*.img`),
- a folder with `abl.img … xbl_config.img`,
- a full OxygenOS 12 OTA zip, local or `https://` URL.

`-Mode Firmware` installs only the firmware (plus `-Recovery` if given) and stops in the bootloader.

Run with `-DryRun` first. It downloads and checks everything, then prints every
fastboot/adb command without flashing. If PowerShell blocks the script:
`powershell -ExecutionPolicy Bypass -File .\install.ps1 ...`

When it finishes: **Factory reset → Format data/factory reset**, then **Reboot system now**.

## Links

| What | Link |
|---|---|
| OxygenOS 12.1 **AC2003_11_F.24** (EU) full OTA, 4.16 GB (the script's default firmware source) | [OnePlus CDN](https://gauss-componentotamanual.allawnofs.com/remove-3db9f9055320d8563a36ae751e406139/component-ota/25/10/15/cfc0469eed9f42e78df8c9f4138672c4.zip) |
| F.23 → F.24 incremental (stock OOS only, not needed here), 49 MB | [OnePlus CDN](https://gauss-componentotamanual.allawnofs.com/remove-3db9f9055320d8563a36ae751e406139/component-ota/25/10/15/46160cf0b4ec4f12907fdf745ac5d22c.zip) |
| AxionOS (example ROM) + recovery for avicii | [cdn.axionos.org/#avicii](https://cdn.axionos.org/#avicii) |
| AxionOS XDA thread | [xdaforums.com](https://xdaforums.com/t/rom-official-16-gms-vanilla-oneplus-nord-avicii-axion-os-v2-x.4793099/) |
| MSM unbrick tool thread | [xdaforums.com](https://xdaforums.com/t/opnord-oos-ac01aa-ba-da-unbrick-tool-to-restore-your-device-to-oxygenos.4148415/) |

OnePlus CDN links can stop working. If the default one does, pass any other full OxygenOS 12 OTA
(zip or URL) or a firmware zip with `-Firmware`.

## Firmware partitions

`abl aop bluetooth devcfg dsp featenabler hyp imagefv keymaster logo modem qupfw storsec tz uefisecapp xbl xbl_config`,
written to `_a` and `_b`. This is the same set that AxionOS 2.9's own payload carries. AxionOS 2.9
for avicii bundles exactly the F.23 global firmware.

The full OxygenOS 12.1 **F.24 EU** OTA (`AC2003_11_F.24`, 4.16 GB) has the same firmware as F.23 global
except `abl`. All other 16 images are byte-identical, so F.23 is enough. Both work with `-Firmware`.

## Tested

| Item | Value |
|---|---|
| Device | OnePlus Nord AC2003, global |
| Start | MSM `avicii_14_O.13_210204` (OxygenOS 10.5.11.AC01AA) |
| Firmware | OxygenOS 12.1 F.23 AC01AA |
| ROM | AxionOS 2.9 NOESIS 20261105 VANILLA (Android 16) |

## tools/payload_extract.py

Dependency-free extractor for **full** A/B OTA payloads, from a local zip or straight from a URL
(HTTP Range, only the requested partitions are downloaded) (`REPLACE`, `REPLACE_BZ`, `REPLACE_XZ`, `ZERO`).
It checks the SHA-256 of every image against the manifest.

```
python tools/payload_extract.py ota.zip out --list
python tools/payload_extract.py ota.zip out modem xbl abl
python tools/payload_extract.py https://example.com/ota.zip out --list
```

## Unbrick / backup

Anything goes wrong → MSM Download Tool (EDL, vol up + vol down while plugging in) brings the phone
back to OxygenOS 10 and you start over. The MSM package, firmware zips and recovery used here
will be mirrored on AndroidFileHost (link in the XDA thread).

## Disclaimer

You flash at your own risk. Unlocking wipes the phone. This repo contains no OnePlus or ROM binaries.

## License

MIT
