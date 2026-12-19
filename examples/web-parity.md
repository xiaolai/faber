# Web Parity

Web Parity opens one page in three browser columns. A board contains the viewport, appearance, locale, captures and DOM evidence for each column. The Direct Workbench, CLI and MCP share the same boards through the local Faber daemon.

## Serve the fixture

On the QA machine, start Docker Desktop and build the preview image from the repository root. Then serve the examples directory in a terminal.

```sh
docker build --tag faber-playwright:local tools/parity-preview
python3 -m http.server 8765 --bind 127.0.0.1 --directory examples
```

Use `http://localhost:8765/web-parity.html` in Faber. The preview container bridges the loopback URL through Docker Desktop and maps captured links back to the original URL. A custom development server must accept Docker Desktop's forwarded host header. The image build installs the matching Playwright browsers. The daemon starts the prebuilt image on demand.

With the matching daemon running, check `faber daemon status --json`. The **Live Preview** columns are WebKit, Chromium and Firefox Preview. **Browser Verification** uses Safari, Chrome and Firefox inside the managed macOS guest. For verification, start the guest and its browser drivers, enable Safari remote automation there and set the daemon's `FABER_W3C_SAFARI_URL`, `FABER_W3C_CHROME_URL` and `FABER_W3C_FIREFOX_URL` to their guest loopback endpoints. Serve the fixture inside the guest if you want to use the same loopback page URL for verification. A missing browser or driver appears as a column gap.

## Use the Workbench

1. Open **Compare**, select **Browsers**, leave **Live Preview** selected and open the fixture URL. Use **Devices** in the same picker to return to desktop and device comparison.
2. With **Sync** on, follow **Open the field record** from any column. The destination shows a three-row readings table. Turn **Sync** off and follow **Back to the inlet** in one column to test independent navigation.
3. Change the viewport and try **Dark** or a different locale. The fixture reflows at narrow widths, follows the color scheme and formats its fixed observation date in the browser locale. Drag **Scroll** to the lower sections.
4. Use **Pin Note**, then click a point in a capture and save a note. Change the page and review the saved note against its original revision. Use **Boards** to retrieve or join a board ID shared through CLI or MCP.
5. Use **Reload** after editing the static fixture. **Live** captures the current page after a development server updates it through hot reload.
6. **Boards → Close Board** releases the three sessions for all clients. Boards with notes reappear under **Saved** even after a restart. Open one to review the original screenshots. Use **Open New Board** to compare that URL again.

### Sharing a board

The Workbench closes boards it created when you leave Browsers or switch to another board. Joining an existing board leaves its sessions running when you leave. To keep a live comparison available across Workbench tabs, open it from the CLI or MCP, then join it from **Boards**. If closing fails, retry the close to release any remaining sessions.

After another client closes the board, `status` returns the latest marked revision with `archived: true` if notes exist. Missing peers remain visible as gaps in the saved record. A closed board without notes returns `conflict` and the requested board ID. Use `list` to discover available boards.

### Reading the evidence

The columns show sampled screenshots. Visible HTTP links, viewport scrolling and reloads can be synchronized. Typing into pages, invoking arbitrary JavaScript controls and mirroring login state are outside this workflow. An appearance or viewport change preserves the preview page. A locale change creates a fresh browser context. Native verification reports a gap when requested appearance or locale cannot be enforced.

Findings compare visible DOM elements by unique key on matching URLs at similar scroll positions. Layout shifts over 2 CSS pixels, clipping, changes to computed styles and controls leaving the sample are review hints. A note records the selected element and its matching peers when available. Changes during a capture can leave the screenshot without usable DOM evidence. Wait for a stable frame before marking it. Use [Web Matrix](web-matrix.md) for the formal build comparison.

Each marked screenshot, visible text, URL and note is saved locally and readable by other clients of the same Faber profile. Use a test account and pages suitable for capture.

## Use CLI and MCP

Discovery works without a daemon. The URL shortcut opens a preview board and generates an operation ID. For scripted writes, use a unique operation ID and retain it if you retry the same operation.

```sh
faber matrix --parity '{"op":"describe"}' --json
faber matrix --parity '{"op":"list"}' --json
faber matrix --parity 'http://localhost:8765/web-parity.html' --json
faber matrix --parity - --json <<'JSON'
{"op":"open","mode":"preview","url":"http://localhost:8765/web-parity.html","operationId":"fixture-open-1","width":1024,"height":768,"theme":"dark","locale":"en-GB"}
JSON
```

Copy the returned `id` to `BOARD_ID`. Copy the revision from a capture to `REVISION`.

```sh
faber matrix --parity '{"op":"navigate","id":"BOARD_ID","url":"http://localhost:8765/web-parity.html?view=detail","browser":"webkit"}' --json
faber matrix --parity '{"op":"scroll","id":"BOARD_ID","scroll":0.75}' --json
faber matrix --parity '{"op":"capture","id":"BOARD_ID"}' --json
faber matrix --parity '{"op":"frame","id":"BOARD_ID","browser":"webkit","revision":"REVISION"}' --json
faber matrix --parity '{"op":"mark","id":"BOARD_ID","browser":"webkit","revision":"REVISION","x":0.4,"y":0.2,"note":"Check the reading label","operationId":"fixture-mark-1"}' --json
faber matrix --parity '{"op":"notes","id":"BOARD_ID"}' --json
faber matrix --parity '{"op":"close","id":"BOARD_ID"}' --json
```

Use the MCP tool `faber_matrix` with a typed `parity` object as its only argument. For example, pass the following tool arguments.

```json
{"parity":{"op":"status","id":"BOARD_ID"}}
```

### Request and evidence limits

- `--parity -` accepts one JSON object up to 64 KiB and reads until EOF. Requests accept the fields advertised by `describe`. Supply a literal URL for the CLI shortcut or use the typed object with MCP.
- URLs must use HTTP or HTTPS, omit credentials and fit within 4,096 bytes. Optional viewport dimensions come as a pair, with width 320–2,560 and height 240–2,160 in CSS pixels. Appearance accepts `system`, `light` or `dark`. Use `system` or a locale such as `en-US`.
- Scroll and note coordinates are normalized to 0–1. Identifiers support up to 128 bytes and notes support up to 4,096 bytes. `open` and `mark` require an operation ID in the request object.
- The daemon supports up to three open preview boards, one open verification board and 128 notes per board. Each column returns up to 150 DOM elements and an 8 MiB PNG. Open boards retain their current revision. Marked frames remain available through `frame` after closing a board or restarting the daemon.
- Browser columns can return partial evidence. Check `ok`, `code` and each column's `problem`, warnings and version. `frame` returns the requested revision's PNG as base64 in `data` when available. CLI exit codes are 2 for invalid requests, 3 for gaps, 4 for conflicts and 1 for other failures.

### Workbench scenario evidence

For a Playwright target, declare the Web platform baseline and WCAG version in the project manifest. The preview observes the browser language and contrast media queries while sampling the DOM before and after capture. An instrumented page can report its applied fixture and text multiplier on the root element with `data-faber-fixture` and `data-faber-text-scale`. Publish these values only after applying the state. Clear them while transitioning. The static example represents its typical dataset at normal text scale.

Run `faber target smoke --id web --manifest faber.yaml --json` on the isolated QA host. Missing, mismatched or stale observations remain unverified. The report also requires working media, the declared URL, successful audits and a clean session stop. Page acknowledgements do not independently verify the contents of a database or the visual correctness of the page.
