# Local browser comparison

Start the managed macOS Tart guest with its guest agent. Run the two app builds, Safari, Google Chrome, Firefox and their WebDriver services inside that guest. Enable Safari remote automation there. Set `FABER_W3C_SAFARI_URL`, `FABER_W3C_CHROME_URL` and `FABER_W3C_FIREFOX_URL` in the faberd environment to the services’ loopback URLs. The daemon runs the bundle and driver probes and all WebDriver requests through the guest agent. An absent driver leaves a gap.

Copy [web-matrix.json](web-matrix.json). Replace the example version strings with the exact browser and driver versions. If Safari omits the driver version from its handshake, Faber uses the guest’s full `safaridriver --version` output. Use distinct build IDs embedded by the build pipeline, a unique run ID, and the full guest URLs including query strings and fragments.

Each page exposes its own build, scene and fixture in HTML. For the first baseline scene the markup looks like this.

```html
<meta name="faber-build" content="BASELINE_BUILD_ID">
<meta name="faber-scene" content="list">
<meta name="faber-fixture" content="demo-200">
<button id="open-filter">Filter</button>
```

Choose an enabled, visible, non-destructive control for each `actionID`. The runner opens twelve separate sessions, checks the control fits the CSS viewport, presses Tab, then clicks that control. It checks for observable focus, input, URL or identified DOM changes and closes each session before the next one. Page metadata is an application assertion. It does not independently authenticate compiled binaries. A passing layout check covers the selected control’s bounds only.

With faberd running, issue these commands.

```sh
faber matrix --web-observe examples/web-matrix.json --json
faber matrix --web-run local-comparison-001 --json
```

The MCP tool `faber_matrix` accepts `webObserve` with the plan path or `webRun` with the run ID. The first operation sends input and freezes the observations. The second checks the saved evidence without launching new sessions. A run ID is write-once. Missing or damaged frames invalidate affected observations.
