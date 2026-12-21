<p align="center">
  <img src="assets/repo-header.png" alt="MaccyZig repository header">
</p>

<h1 align="center">MaccyZig</h1>

<p align="center">
  <a href="README.md">简体中文</a> · <a href="README.en.md">English</a>
</p>

<p align="center">
  <img alt="Platform" src="https://img.shields.io/badge/platform-macOS-000000?logo=apple&logoColor=white">
  <img alt="macOS" src="https://img.shields.io/badge/macOS-14%2B-blue">
  <img alt="Zig" src="https://img.shields.io/badge/Zig-0.16.0-f7a41d?logo=zig&logoColor=white">
  <img alt="UI" src="https://img.shields.io/badge/UI-AppKit%20%2B%20Cocoa-5c6bc0">
</p>

MaccyZig helps you find and reuse things you copied on macOS.

It lives in the menu bar, keeps a searchable clipboard history, and lets you quickly paste old text, links, images, and files without switching apps or digging through notes.

## Download

Prebuilt macOS builds are published on the GitHub [Releases](https://github.com/ChaNg1o1/Maccy-zig/releases) page. You can also use the Releases panel on the right side of the repository page.

Download `MaccyZig-*-macOS.zip`, unzip it, then move `MaccyZig.app` to `/Applications`.

Because the release build is ad-hoc signed (not notarized), macOS Gatekeeper blocks the first launch with an "Apple could not verify" dialog. To open it:

1. Double-click `MaccyZig.app` (dialog appears, close it)
2. Open **System Settings → Privacy & Security**, scroll down, click **Open Anyway**
3. Confirm the dialog

Alternative (terminal):
```sh
xattr -d com.apple.quarantine /Applications/MaccyZig.app
```

The default global hotkey is `⌘⇧V` (configurable from the menu).

## What You Can Do

- Open clipboard history from the macOS menu bar.
- Search recent copied text, links, images, and files.
- Paste an item normally, or paste it as plain text.
- Mark important items as favorites so they stay around.
- Preview copied images before using them.
- Clear old unpinned items when the history gets noisy.
- Configure the history limit from the settings menu.
- Resize the window and keep that size next time.
- Switch the interface between English and Simplified Chinese.

## For Developers

MaccyZig is built with Zig, Objective-C, AppKit, Cocoa, and SQLite. The repository also includes CLI commands for capture, watch, stats, listing, benchmarking, and importing existing Maccy data.

## Requirements

- macOS 14 or newer to run the app.
- Zig `0.16.0` or a compatible recent build to build from source.
- Xcode Command Line Tools to compile the macOS bridge code.
- A codesigning identity pinned in `.signing-identity` (or `CODESIGN_IDENTITY`). See [Code signing and Accessibility](#code-signing-and-accessibility).

Install common prerequisites:

```sh
xcode-select --install
```

## Build

Build the debug/development binary:

```sh
zig build
```

Run the app from the build output:

```sh
zig build run
```

Build an optimized release binary:

```sh
zig build -Doptimize=ReleaseFast
```

## Package The App

Create `dist/MaccyZig.app`:

```sh
./scripts/package-app.sh
```

The packaging script:

- builds `maccy-zig` in `ReleaseFast`
- creates the app bundle under `dist/MaccyZig.app`
- copies `resources/Info.plist`
- generates `AppIcon.icns`
- renders the menu bar template image from `assets/menubar.svg`
- signs the app with the pinned identity (`CODESIGN_IDENTITY`, else `.signing-identity`)

To force a specific signing identity:

```sh
CODESIGN_IDENTITY="Apple Development: Your Name (TEAMID)" ./scripts/package-app.sh
```

### Code signing and Accessibility

macOS remembers an Accessibility grant by the app's *designated requirement*. An
ad-hoc signature has no certificate, so its requirement is a bare
`cdhash H"..."` that changes on every rebuild: System Settings keeps showing a
ticked MaccyZig while `AXIsProcessTrusted()` returns false, and every paste
re-prompts. Signing with a certificate produces a requirement built from the
bundle id and the certificate, which survives rebuilds and reinstalls.

Packaging therefore refuses to guess. Pin one identity, once:

```sh
security find-identity -v -p codesigning
echo "Apple Development: Your Name (TEAMID)" > .signing-identity   # gitignored
```

`CODESIGN_IDENTITY=-` still produces an ad-hoc build for throwaway testing, and
says so. When the identity changes, `scripts/install-replace.sh` notices the
requirement no longer matches and runs `tccutil reset Accessibility` so you
re-grant the permission once instead of on every build.

## Build and Install Locally

Build and install from source:

```sh
./scripts/install-replace.sh
```

This script packages the app and installs it to `/Applications/MaccyZig.app`. MaccyZig installs alongside upstream Maccy — it never modifies `/Applications/Maccy.app` or the original Maccy data.

## Developer CLI

Show help:

```sh
./zig-out/bin/maccy-zig --help
```

Capture the current pasteboard once:

```sh
zig build run -- once
```

Watch the pasteboard continuously:

```sh
./zig-out/bin/maccy-zig watch --max-blob-mib 4
```

List stored history rows:

```sh
./zig-out/bin/maccy-zig list
```

Show storage statistics:

```sh
./zig-out/bin/maccy-zig stats
```

Use a custom database path:

```sh
./zig-out/bin/maccy-zig watch --db /tmp/maccy-zig.sqlite
```

Useful options:

```text
--db PATH            SQLite path
--interval-ms N      Watch polling interval, default 500
--max-items N        Unpinned history cap, default 500
--max-blob-mib N     Skip individual pasteboard blobs above N MiB, default 16
--max-age-days N     Auto-delete unpinned items older than N days, default 0 = off
--no-images          Store text/html/rtf/file URLs only
```

## Verification

Run unit tests:

```sh
zig build test
```

Smoke test the packaged app bundle:

```sh
./scripts/smoke-package.sh
```

Smoke test app launch:

```sh
./scripts/smoke-bundle-launch.sh
```

Generated verification artifacts are written to:

```text
dist/verification/
```

## Release Builds

Release builds are created by GitHub Actions when a tag like `v0.1.0` is pushed, or when the `Release` workflow is run manually from the Actions tab.

The CI runner has no signing certificate, so release builds are ad-hoc signed by explicit request
(`CODESIGN_IDENTITY=-`): the first launch needs the steps in the release notes, and the Accessibility
permission has to be granted again after every upgrade — see the code-signing section above for why.
Both slices take their minimum macOS version from `LSMinimumSystemVersion` in `resources/Info.plist`,
and `scripts/smoke-package.sh` checks that the binary agrees with it.

Each release includes:

- `MaccyZig-<tag>-macOS.zip`
- `MaccyZig-<tag>-macOS.zip.sha256`
- release notes with a small ASCII logo and install notes

## Project Layout

```text
.
├── build.zig
├── assets/
│   ├── logo.png
│   ├── logo-mark.png
│   ├── logo-thumb.png
│   └── menubar.svg
├── resources/
│   └── Info.plist
├── scripts/
│   ├── package-app.sh
│   ├── install-replace.sh
│   ├── smoke-package.sh
│   └── smoke-bundle-launch.sh
└── src/
    ├── main.zig
    ├── capture_service.zig
    ├── storage.zig
    ├── macos_app.m
    ├── macos_clipboard.m
    ├── macos_hotkey.m
    └── macos_paste.m
```

## Data Storage

Default database path:

```text
~/Library/Application Support/MaccyZig/Storage.sqlite
```

The database uses WAL mode and stores metadata in `history_items` and pasteboard payloads in `history_contents`.

## Permissions

Like other clipboard managers, the app reads the system pasteboard. Pasting into other apps may require macOS Accessibility permissions depending on the paste path and target application.

If paste actions do not work, open:

```text
System Settings -> Privacy & Security -> Accessibility
```

Then add or enable `MaccyZig.app`. If the checkbox is already ticked but paste
still prompts, the app was ad-hoc signed — see
[Code signing and Accessibility](#code-signing-and-accessibility).

## Task memory and local suggestions

In *Settings → Suggestions → Task memory…*, enable *Predict from my current task*. The feature is off by default and works independently of Jev without an API key. Accessibility provides field and selection context. With Screen Recording permission, opening the panel also lets Vision compare a local crop and read nearby text.

When you leave a conversation, collect an error screenshot, a request ID and a link, then return to that conversation, the app can use the earlier request, source labels, matching IDs and recent actions. It considers the retained history within your active search and tab. Strong matches can move the selection. Ambiguous matches highlight up to two alternatives. You still decide whether to paste.

- **Local prediction** keeps about ten minutes of window and task context in memory. Derived search features live with the corresponding history items. There is no continuous screen capture or global keystroke log.
- **Read missing labels at copy time** is a separate opt-in. For short values missing field labels, it can examine one small area in the still-active source window. Only a unique match can supply a category. The screenshot stays local and is discarded.
- **Learn from my choices** retains up to 4,096 events with keyed location hashes, item references, outcomes and corrections in the local `task_events` table. Turning learning off stops reads and writes. *Forget learning…* clears these examples and temporary task context while keeping clipboard items. Deleting history items removes their associated learning records. The Jev evaluation log is separate.
- **Local integrations** accept limited hints from optional helpers for the active app. Use *Open integrations folder* to find the unpacked Chrome extension, per-user host registration script, Zed task and zsh hook. Packaging does not change your personal configuration. See the [integration guide](integrations/README.md).
- **Let Jev compare older candidates** requires Jev and separate consent for each endpoint. With permission the request may include up to twelve candidates drawn from the retained history and short match reasons. Otherwise Jev only sees candidates from the first twelve rows. Image permissions still apply. A decisive local match saves a request.

`task-self-check` uses synthetic fixtures. `task-report --limit 100` reports panel choices, clipboard writes, posted paste shortcuts and observed text insertions offline. Only short, accessible text can be verified. Direct pastes outside this panel are not tracked. After packaging, use `node scripts/test-context-integrations.mjs` to check the helper contracts.

## Jev suggestions (optional, off by default)

With *Settings → Suggestions* switched on and no decisive local match, opening the panel asks
[TypeSafe's Jev model](https://docs.typesafe.ai/) which history entry belongs in
the app you are about to paste into, and preselects it. Jev answers with a typed
choice over the candidate row ids, so the answer feeds the selection directly.
The footer shows what it picked and how sure it was; *Actions… → Suggest what to
paste (Jev)* is the same switch, for toggling without opening Settings.

On the left of the key row in *Settings → Suggestions*, choose which service Jev
is reached through, paste that service's API key and press **Save & Check**: a
real round trip confirms it works, and only then is the key stored in the login
keychain (device-only, never in NSUserDefaults and never in the repo) and the
field cleared. Each service keeps its own key, so switching back and forth never
loses one.

All three speak the same TypeSafe wire format; only the address, the model's
name there and the credentials differ:

| Service | Request URL | Model | Key |
| --- | --- | --- | --- |
| TypeSafe (direct) | `https://api.typesafe.ai/v1/systemone` | `jev-1.16.0` | TypeSafe API key |
| Vercel AI Gateway | `https://ai-gateway.vercel.sh/typesafe/v1/systemone` | `typesafe-ai/jev-1.16.0` | AI Gateway API key |
| Custom endpoint | `<base URL>/v1/systemone` | `jev-1.16.0` unless changed | whatever the upstream wants |

- **Vercel AI Gateway** is used through its
  [TypeSafe-compatible API](https://vercel.com/docs/ai-gateway/sdks-and-apis/typesafe). No TypeSafe
  account is needed: create an API key under AI Gateway in the Vercel dashboard. Vercel bills TypeSafe's
  list price with no markup and gives every team monthly free credits, but those cover only a subset of
  models — whether Jev is one of them is whatever Vercel's
  [Free Tier model list](https://vercel.com/ai-gateway/models?freeTier=true) says.
- **Cloudflare AI Gateway**: choose *Custom endpoint…*. Create a
  [custom provider](https://developers.cloudflare.com/ai-gateway/configuration/custom-providers/) in
  Cloudflare with `base_url` `https://api.typesafe.ai` and a slug such as `typesafe`, then enter
  `https://gateway.ai.cloudflare.com/v1/<account_id>/<gateway_id>/custom-typesafe` as the base URL. The
  API key is still your TypeSafe key, which the gateway forwards. For an authenticated gateway, put
  `cf-aig-authorization` and `Bearer <token>` into the extra header; its value is kept in the keychain
  too. The gateway itself is free (logs, caching, rate limiting), but it is a proxy in front of your own
  TypeSafe key: the model calls are still billed by TypeSafe.
- A custom endpoint has to be `https://`: the API key and previews of the clipboard travel to it.

### Search images

Type text, a color, an app name, a date or a barcode type in *All* or *Images*. Try `503`, “red error”, “yesterday” or “QR code”. Apple Vision processes one image at a time in the background. Results appear as the index warms up. Text, tags and search thumbnails live in memory and are rebuilt after restart. Local search works without a key.

Open *Settings → Suggestions → Image privacy…* to choose which pictures can leave this Mac. **Both permissions default to off** and require the main Jev switch. Permissions are saved for each service, with separate settings for each custom base URL.

| Permission | When | Additional data sent to the selected service |
| --- | --- | --- |
| Clipboard images and image searches | Paste suggestion | Up to 3 screened thumbnails from the candidate list |
| Clipboard images and image searches | 350 ms after typing stops in *Images* | The search and up to 8 shortlisted thumbnails. Search requests omit the paste destination. |
| Screen around the paste target | Paste suggestion with Accessibility and Screen Recording access | One crop of the destination app near the insertion point |

For visual search, choose *Images* and try “terminal screenshot on a dark background” or “last week’s architecture diagram”. Jev rates each shortlisted image. Exact local matches come first. Local results remain available when the service is unavailable. Changing tabs or editing the query cancels the previous request.

**Privacy and costs.** The app skips uploads when a scan fails or detects a barcode or credential pattern in a picture. Barcode and QR searches stay local. Text detection can miss personal information. Even thumbnails can contain legible details. [Image inputs](https://docs.typesafe.ai/images) are experimental and count toward [input token charges](https://docs.typesafe.ai/models). Custom gateways must support images and pass the opt-in header through. *Save & Check* validates the key using text only.

### Recommendations and evaluation

Jev receives up to 12 text previews of 200 characters each, their source and reuse signals, and the destination app and field context. Screen Recording lets Vision recognize nearby text locally. Up to 600 characters may be sent even when screen image sharing is off. Recognized secure fields and credential-bearing fields suppress suggestions. Credential-like entries and OCR lines are filtered out.

A request with pictures asks for both a text choice and a visual choice. A confident visual answer can preselect a row, marked *Jev visual pick*. The text answer serves as a baseline. An uncertain answer leaves the selection alone. A manual selection takes precedence. When a gateway rejects images, the app can retry once with text at the same endpoint within the original deadline.

*Actions… → Log Jev Decisions* shows the last capture, context, probabilities and timings in memory. The inspector can expose private information on screen. Separately, the local SQLite evaluation log keeps up to 2,000 samples from pastes, including text context, previews, decisions and metrics. Samples contain no image attachments or Base64. Clearing history also clears samples.

- `maccy-zig jev-report --limit 100` compares paired text and visual decisions offline, including agreement, wrong moves, latency and token usage.
- `maccy-zig jev-eval --limit 50` sends the **text** samples to the current service and incurs a charge per replay. Use the binary inside the app bundle.
- `maccy-zig jev-context` prints the focused field’s text context. `maccy-zig ocr-check` measures screen reading. See [Jev context](docs/jev-context.md) for details.

These offline checks use synthetic data. The image check covers Vision, privacy filtering, thumbnail sizing, SQLite recall and ranking. The UI check builds offscreen windows in both languages and exercises the image consent controls without saving changes. Set `MZ_UI_SNAPSHOT_DIR` to render the windows to PNG files.

```sh
./zig-out/bin/maccy-zig task-self-check
./zig-out/bin/maccy-zig jev-self-check
./zig-out/bin/maccy-zig image-self-check
./zig-out/bin/maccy-zig ui-self-check
```

On Apple silicon, use the native build. Forcing Rosetta can prevent Vision’s accurate text recognizer from loading. Colors and barcode types remain searchable locally, and failed scans block image uploads.

## Shipping Checklist

Before publishing a release on GitHub:

- Run `zig build test`.
- Run the Jev, image and UI checks above.
- Run `./scripts/smoke-package.sh`.
- Run `./scripts/smoke-bundle-launch.sh`.
- Verify the packaged app on a clean macOS account or machine.
- Confirm the packaged bundle identifier is `io.github.chang1o1.MaccyZig` (separate from upstream Maccy so TCC permissions stay isolated).

## License

MaccyZig is available under the MIT License. See [LICENSE](LICENSE).
