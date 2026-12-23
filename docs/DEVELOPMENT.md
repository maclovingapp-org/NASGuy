# Working on NAS Guy

## Run it

```bash
./script/build_and_run.sh            # stop, build (Release, Apple silicon), stage dist/, install to /Applications, launch
./script/build_and_run.sh --verify   # …then confirm the NASGuy process stays up as a foreground app with a window
./script/build_and_run.sh --logs     # …then stream the app's unified logs
./script/build_and_run.sh --telemetry  # …then stream NAS Guy's own subsystem at debug level (local only)
./script/build_and_run.sh --debug    # Debug build, launch, attach LLDB
./script/build_and_run.sh --test     # unit tests
./script/build_and_run.sh --ui-test  # UI tests (takes over the keyboard and pointer while running)
```

Release builds are installed to `/Applications/NAS Guy.app` (replacing the previous copy) and launched from there; `--no-install` runs from `dist/` instead, and Debug/fixture builds always run from `dist/`. Development copies live in `build/DerivedData.noindex` and `build/dist.noindex` (with `dist/` linking there), which Spotlight skips, so only the installed app appears in search and Launchpad. The staged app is `dist/NAS Guy.app` (bundle ID `com.macloving.nasguy`, executable/process `NASGuy`). It uses automatic signing with your team (Apple Development for local builds), so its identity is stable across rebuilds: Keychain items and Local Network permission stay granted. Releases are notarized and distributed through macloving.app. The build script passes `-allowProvisioningUpdates` and `-scmProvider xcode` (the shared About window comes from the private MaclovingKit package, fetched with Xcode's saved GitHub account).

### Fixture mode (Debug builds only)

Deterministic scenarios that run the real stores, services, encoders, and decoders against an in-memory Synology simulator — no NAS needed:

```bash
./script/build_and_run.sh --fixture standard            # also: offline, warnings, transfers, limitedPermissions
./script/build_and_run.sh --fixture standard --onboarding
```

Fixture mode is compiled out of Release builds and only activates from the `-NASGuyFixtureMode` launch argument. In fixture mode, `-NASGuyWindowSize 940x700` sizes the window and `-NASGuyResizeStress YES` runs it through extreme sizes (layout stress testing without UI scripting or Accessibility permission). `-NASGuySnapshot name.png` draws the window into a PNG in the app's temporary folder and quits, for screenshots without Screen Recording permission. `-NASGuyPerfScenario YES` runs a scripted workload (scroll the 1,250-item fixture folder as a list and as thumbnails, move the selection, switch sections, resize, scroll System, idle in Downloads), marks each step as a Points of Interest signpost for Instruments, writes per-step timings to `perf-results.json` in the app's temporary folder, and quits. Fixture data is marked with an orange “Fixture” badge in the sidebar. Fixture sign-ins: `admin` / `nasguy` (administrator), `viewer` / `nasguy` (limited), `otp` / `nasguy` with code `123456`. The host `selfsigned.nas.test` exercises the certificate decision; QuickConnect IDs `nasguy-demo` and `relay-only` exercise direct and relay routes.

## What it does

**Connections** — direct hostname/IP, DDNS/custom domain, or QuickConnect ID; HTTPS by default. Staged connection progress (finding → TLS → API discovery → sign-in → File Station → Download Station → system access) and an honest capability summary. Two-factor codes, “Trust this Mac” device tokens, “Forget This User” (sidebar menu or the connection form) to sign out and drop a saved account while keeping the NAS, per-profile certificate pinning with full certificate details, changed-certificate blocking (old and new fingerprints shown), and an explicit, local-only HTTP option under Advanced.

**Files** — works like a Finder window: a list with resizable, sortable, reorderable columns and folders that open in place, or icons in any size; click, ⌘-click, ⇧-click and drag selection; drag items onto folders, the path bar or the sidebar to move them (Option copies), and to or from Finder; favorites in the sidebar, tabs, Duplicate, Compress, Extract, New Folder with Selection, folder sizes, Go to Folder, and Undo for moves, renames and new folders. Also: shared folders, browsing with back/forward/enclosing folder, server-side sorting with folders first, server pagination, inline rename, new folder, copy/cut/paste and Copy To/Move To (server background tasks with progress and Stop), delete with a NAS-named confirmation, streaming uploads (files and folders, drag and drop, ⇧⌘U), streaming downloads to a chosen folder (partial file → fsync → atomic rename; Replace / Keep Both), share links (password and expiry when offered), server-side search (debounced, cancellable, paginated, scoped), Quick Look that follows the arrow keys, opening files in their own app from a locked local copy (Open With too), and an inspector. Deletes, moves, renames and new folders show at once and are put back if the NAS refuses. Recently visited folders reappear instantly while a fresh listing loads, and selecting a folder starts loading it before you open it.

**Downloads** — Download Station tasks with filters, sorting, progress, rates, ETA, and an inspector, in a table whose columns can be sorted, reordered and hidden; drop a link or `.torrent` anywhere to add it; change a task's folder, copy its link, and set Download Station's speed limits, schedule and default folder (administrators); add HTTP/HTTPS/FTP/magnet links or a `.torrent` file; pause, resume, remove (optionally deleting downloaded files). One adaptive polling loop: ~1 s while visible and active, slower when hidden, a slow heartbeat while the app is inactive, paused across sleep.

**System** — overall health (never claimed from incomplete data), model/DSM/uptime/temperature, live CPU, memory, network and disk activity charts (in memory only), storage pools, volumes, and disk health. Restart (with bounded reconnect backoff you can stop) and shutdown (type the NAS name to confirm) — each sent at most once, never retried, only offered when the API and administrator permission were verified.

## How it talks to DSM

- Every connection starts with `SYNO.API.Info`; each call negotiates the highest version NAS Guy implements, uses the advertised path, and encodes parameters per the advertised `requestFormat` (JSON-quoted for DSM 7 APIs).
- All requests are POST form bodies. Session IDs travel in the body, SynoToken in the `X-SYNO-TOKEN` header; nothing secret is ever placed in a URL.
- Success requires both HTTP 200 and `"success": true`. Wire data is parsed into a tolerant JSON value and mapped into strict models (strings-as-numbers, 0/1 booleans, `"NULL"`, missing fields, unknown statuses → `Unknown`).
- Sessions are pooled per service context (`FileStation`, `DownloadStation`, `Core`). After an expired-session response NAS Guy signs in again once and replays only read-only requests; delete, move, rename, upload, share-link creation, task creation/deletion, restart, and shutdown are never replayed.
- QuickConnect lives entirely in `QuickConnectResolver` (the directory protocol is not a public SDK): LAN names → LAN IPs → direct external → relay, each probed with bounded timeouts and a DSM-shaped response check before any credentials are sent. The last LAN/direct address that worked is tried first (alongside the directory lookup), and a relay tunnel is only requested once every other route has failed. If it can't produce a working route, NAS Guy says so and suggests a DDNS name or direct address.

## Security & privacy

- Passwords, trusted-device tokens, and certificate pins live only in the Keychain (`kSecAttrAccessibleWhenUnlocked`, not synchronized). “Remember password” off keeps the password in memory for the process only.
- Certificate validation is never weakened globally: each profile gets its own `URLSession` whose delegate accepts only system-trusted certificates or the exact certificate the user pinned for that profile.
- Logs use `os.Logger` privacy interpolation and never receive credentials, codes, session IDs, tokens, share links, or full remote paths. Exported diagnostics are redacted (usernames, hosts, IPs, QuickConnect IDs, serials, paths, file names, links, tokens).
- Downloaded names are sanitized and every destination is checked to stay inside the folder you chose.
- Removing a NAS deletes its Keychain items and local metadata and signs out its sessions.

## Project layout

```
NASGuy/
  App/            app entry, delegate, commands, environment (fixture selection)
  Models/         domain models and typed errors
  Networking/     request encoding, envelope/error mapping, API catalog, client, session pool,
                  transports, TLS trust, direct + QuickConnect resolution, routing
  Services/       auth, File Station, Download Station, system info, power, transfers, search, connection flow
  Stores/         @MainActor @Observable stores (app, connections, files, downloads, system, settings, transfers)
  Persistence/    profile repository, Keychain vault, security-scoped bookmarks
  Views/          Root, Onboarding, Connections, Files, Downloads, System, Settings, Components
  AppKitBridges/  open/save panels, Quick Look, window access
  Support/        tolerant JSON, redaction, diagnostics, retry, semaphore, formatters, filename safety, fixtures (DEBUG)
  Resources/      asset catalog (adaptive colors) and AppIcon.icon (the “App Window” artwork)
NASGuyTests/      unit/integration tests + sanitized DSM fixtures and test certificates
NASGuyUITests/    XCUITests against fixture mode
script/           build_and_run.sh, capture.sh (fixture screenshots without UI scripting)
```

## Color

Colors are the Mac's own. `NASGuy/Views/Components/Palette.swift` maps roles (`Palette.canvas`, `Palette.warning`) to system colors, so the app follows the user's appearance and accent color, and text uses the system font.

## Tests

```bash
./script/build_and_run.sh --test
# Optional live checks against a real NAS (unauthenticated discovery + TLS pinning only, no credentials):
TEST_RUNNER_NASGUY_LIVE_HOST=192.168.1.20 xcodebuild test -project NASGuy.xcodeproj -scheme NASGuy \
  -destination 'platform=macOS' -only-testing:NASGuyTests/LiveHardwareTests
```

## Known limitations

- **Local Network privacy.** macOS asks once before NAS Guy may reach devices on your LAN. If access is off, NAS Guy explains how to enable it (System Settings › Privacy & Security › Local Network).
- **QuickConnect** uses Synology's undocumented directory protocol; if Synology changes it, resolution fails with a clear message and DDNS/direct connections keep working.
- **System APIs** (`SYNO.Core.System*`, `SYNO.Storage.CGI.Storage`) are internal DSM surfaces that vary by release and usually need an administrator; NAS Guy degrades to `SYNO.DSM.Info` or explains what's missing.
- **“Start immediately” off** — the documented Download Station API can't add tasks paused, so NAS Guy pauses new tasks as soon as they appear.
- **Deleting downloaded data** removes `/<destination>/<task title>` via File Station after confirming it exists; tasks whose files were renamed on the NAS won't match.
- **Keychain without a provisioning profile** — the data-protection keychain needs a profile-backed app identifier, so NAS Guy checks with a real write and otherwise saves to the login keychain. With the stable Apple Development signature, macOS asks at most once (choose Always Allow) and remembers it across rebuilds.
