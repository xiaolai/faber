# HarmonyOS NEXT screen capture

Faber defaults to `uitest screenCap` and reports `sampledPreview`. The optional
ARM64 guest executable in this directory requests video-only recording through
[OH_AVScreenCapture](https://github.com/openharmony/docs/blob/master/en/application-dev/media/media/avscreencapture-c-basic-process.md).
The system displays its normal permission prompt. Faber never accepts the prompt
and never records microphone or application audio.

Build on a Mac with the DevEco native SDK. Set `OHOS_NATIVE_SDK` to the
`openharmony/native` directory for a nonstandard installation.

```sh
mkdir -p "$HOME/.faber/vms/harmony"
tools/faber-oh-capture/build.sh "$HOME/.faber/vms/harmony/faber-oh-capture"
```

Start the direct daemon with `FABER_HARMONY_AV_CAPTURE=1` in its environment.
Use `FABER_HARMONY_AV_AGENT` for a different absolute path to the built executable.
Open a new managed DevEco session and make the recording decision on the guest.
The doctor always uses the sampled path so it can run unattended.

The driver transfers the binary to a unique temporary guest path through the
selected HDC connection. The guest writes a frame only after the operating
system reports `OH_SCREEN_CAPTURE_STATE_STARTED`. Each packet contains
`FSC1`, three big-endian 32-bit integers giving width, height and sequence
number, then packed RGBA pixels. The driver checks dimensions, sequence and
PNG conversion before reporting `continuousVideo`.

Missing tools, restricted guest policies, denial, revocation, invalid frames
and a stopped stream fall back to **Sampled**. A new session can request
permission again. The driver removes the temporary guest executable when the
stream closes.
