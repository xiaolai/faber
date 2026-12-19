# Web Parity preview

With Docker Desktop running, build the local preview image from the repository root.

```sh
docker build --tag faber-playwright:local tools/parity-preview
```

This build downloads the matching Playwright package and Linux browser binaries.
The daemon starts the image on demand through the local Docker socket. It never
pulls images at runtime, mounts project files, publishes ports, or opens a daily
browser profile. Each column uses an isolated, headless browser context.
WebKit, Chromium and Playwright Firefox previews are distinct from native browser
verification.

For a loopback development server, use its normal URL. Docker maps `faber-gateway.test` to
its host gateway for this container. The helper maps page and link addresses back
to the requested hostname. The server must accept that host header. If an HMR
client hardcodes localhost, configure it to use the page host. A capture samples
the live DOM and pixels without reloading the page.

On an **idle QA machine only**, a daemon launched with
`FABER_PARITY_LOCAL_PREVIEW=1` uses a locally installed Node.js, Playwright and its
matching browser binaries. This mode accepts only HTTP(S) loopback targets.
Remove the override and restart the daemon to restore container isolation.
