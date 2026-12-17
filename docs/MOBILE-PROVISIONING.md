# Provision a mobile target

Use the direct build of Faber. The App Store build cannot install tools or run a guest.
Review a plan without installing packages, opening the Huawei portal or starting an emulator.

```sh
faber target provision ios --dry-run --json
faber target provision android --dry-run --json
faber target provision harmony --dry-run --json
```

Remove `--dry-run` to install and qualify a runtime. `faber vm setup <platform>` uses the
same mobile workflow. `--image <path>` selects import. The default names are
`faber-ios`, `faber-android` and `faber-harmony`. Use `--name` to keep a separate set of
devices. Android and HarmonyOS also create a device with the suffix `-fold`.

Faber reads the stack pins embedded in the executable. Provisioning uses the stable
channel, checks available disk and memory, and serializes installations per platform.
It runs a disposable guest through the runtime doctor before publishing
`~/.faber/vms/<platform>/installation.json`. The receipt includes the verified
runtime fingerprint and the record path. An unsuccessful check leaves the previous
installation record intact. Vendor tools may retain a downloaded package or a newly
created device for the next attempt.

## iOS

Select an Xcode with Simulator support. Faber checks the existing Simulator inventory
before downloading a missing runtime. It can use an existing WebDriverAgent build in
Xcode's DerivedData directory or an explicit `FABER_WDA_AGENT` path to a Simulator
`.xctestrun` or launcher. If neither is available, Faber downloads the
[Appium WebDriverAgent 17.3.2 source archive](https://registry.npmjs.org/appium-webdriveragent/17.3.2),
verifies the SHA-256 pinned in Faber and extracts only the native project sources,
license and script-free `WebDriverAgentRunner-nodebug` scheme. Xcode builds the
Simulator target in private derived data with signing and automatic package
resolution disabled. This step does not run npm, shell build phases or a Simulator.
The runtime doctor then launches a disposable guest for qualification.

The launcher receives the simulator UDID,
HTTP port and MJPEG port as separate arguments. The doctor checks the Simulator
runtime and requires both MJPEG and XCTest evidence.

```sh
faber target provision ios --json
faber target import ios ~/Downloads/iOS.simruntime.dmg --json
```

Faber asks Xcode for the pinned ARM64 runtime. Import also accepts an
[Apple runtime export](https://developer.apple.com/documentation/xcode/downloading-and-installing-additional-xcode-components)
in an `.exportedBundle` directory. A matching, available Simulator runtime must appear
in the selected Xcode's inventory.

## Android

Install the [Android SDK command-line tools](https://developer.android.com/tools/sdkmanager)
under `cmdline-tools/latest`, and install scrcpy and ffmpeg. Honor any license prompts
from the vendor. Set `ANDROID_HOME` or `ANDROID_SDK_ROOT` for a custom SDK location.
Faber reuses the installed emulator, platform tools and pinned Google APIs ARM64
image when available. It checks the image metadata and both AVD configurations.
For new devices, Faber asks `avdmanager list device` for the Pixel 7 and Pixel Fold.
SDKs that lack a Pixel Fold profile can use their hinged `7.6in Foldable` profile.
The canary must confirm folded, half-open and unfolded states in the guest.
Faber refuses to overwrite an incompatible AVD.

```sh
faber target provision android --json
faber target import android ~/Downloads/arm64-v8a.zip --sha256 "$IMAGE_SHA256" --json
```

Import also accepts an extracted SDK image directory containing `system.img` and
`source.properties`. A local import requires the emulator, platform tools and
[AVD manager](https://developer.android.com/tools/avdmanager) to be installed already.
The canary targets an isolated emulator serial.

## HarmonyOS NEXT

```sh
faber target provision harmony --json
faber target import harmony --json
faber target import harmony ~/Downloads/devecostudio-mac-arm64.dmg --json
faber target import harmony ~/Downloads/system-image-phone.zip --sha256 "$IMAGE_SHA256" --json
```

Faber searches `/Applications/DevEco-Studio*.app`, `~/Library/Huawei/Sdk` and
`~/Downloads`. If the tools are absent, provisioning opens the
[Huawei portal](https://developer.huawei.com/consumer/en/deveco-studio/) and uses
FSEvents to watch Downloads for up to five minutes. Complete any required sign-in
or verification in the browser. Progress goes to standard error so the final JSON
receipt stays machine-readable. Use `target import harmony` to rescan locally after a
timeout.

Download the Apple silicon edition of DevEco Studio 6.1 or later. Faber mounts the DMG
read-only or extracts a ZIP into private staging, verifies Huawei's Developer ID and
the emulator's ARM64 slice, and installs the tools side by side. The
[Emulator CLI](https://developer.huawei.com/consumer/en/doc/harmonyos-guides/ide-emulator-command-line/)
must prove the required commands. Faber checks the ARM phone image against the pinned
API and can request it from the installed SDK's release catalog. Huawei limits
CLI image downloads to mainland China. If the catalog cannot supply the exact
stable API, provisioning opens the same portal and waits for both an image ZIP
and its adjacent `.sha256` file. A newer API or beta cannot replace the pin.
Use a ZIP with a `HarmonyOS-<version>/phone_arm/` directory containing
`info.json` and `system.img`, optionally within `system-image/`. The resulting guest
must pass the hdc and uitest screenshot, layout and stop checks.

## Integrity and recovery

For image ZIPs, supply the vendor's published SHA-256 via `--sha256` or save the
digest beside the archive with `.sha256` appended to the filename. Use an independently
verified digest. A checksum obtained from the same untrusted source as the image
does not establish publisher identity. Image imports reject symbolic links and
special files, including in companion files such as the kernel and ramdisk.
Reimporting an identical image reuses the existing directory. A different image
in the same SDK slot is left untouched.

Run `faber doctor --platform <platform> --deep --json` to recheck a registered
installation. For failed acquisition, use the receipt's remediation and repeat
the provision or import command. Exit 2 indicates usage, 3 indicates missing
infrastructure or evidence, and 5 indicates an incompatible runtime or failed
integrity check.
