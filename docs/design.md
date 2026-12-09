# lime-agent design (phase 1)

lime-agent lets a coding agent look at, read and drive a running Lime app while you develop it. It has two halves:

- **The library**, compiled into a development build of the app. A native build serves a loopback endpoint, HTTP and a WebSocket, from the app's own frame loop, using crossbyte. A web build cannot listen, so it dials out to the relay instead (section 8).
- **The MCP server** (`haxelib run lime-agent mcp`), started by Claude Code, Codex or Cursor. It finds running apps through a per-user registry and turns the endpoint into MCP tools. It also runs the **relay**, the loopback listener web builds dial, and finds apps on Android devices and emulators through `adb` (section 9).

Phase 1 changes nothing in an app's code: add the haxelib, launch with `LIME_AGENT=1`. Native builds use libhxcpp, which crossbyte needs (section 7). Phase 2 (a CPPIA hot-reload runtime that may ship with Lime) plugs into the same registry, protocol and tools.

Phase 1 targets native desktop builds through libhxcpp (Windows, macOS, Linux), Android builds through libhxcpp (section 9) and HTML5 builds in a browser (section 8). HashLink and Neko would need a secure random source and `chmod`, and are left for later.

## 1. Opting in

| Step | What it does |
| --- | --- |
| `<haxelib name="lime-agent" />` in `project.xml` (or `-lib lime-agent`) | Compiles the agent in. The haxelib's `include.xml` and `extraParams.hxml` add one init macro. Builds made with `-final`, or with `-D lime-agent-disable`, compile nothing. |
| `LIME_AGENT=1` in the launch environment | Starts the endpoint. Without it the agent does nothing: no socket, no hooks, no registry entry. `-D lime-agent-autostart` does the same at compile time. |
| `LIME_AGENT_INPUT=1` (or `-D lime-agent-input`) | Additionally allows input. Without it the app can be watched, not driven. |

Web builds have no environment: they take `-D lime-agent-autostart` and `-D lime-agent-input`, or `lime-agent=1` and `lime-agent-input=1` in the page's query string (section 8). Android apps have no launch environment either: `-D lime-agent-autostart` and `-D lime-agent-input` (section 9).

Optional: `LIME_AGENT_PORT` and `LIME_AGENT_WS_PORT` (1024 to 65535), or `-D lime-agent-port=` and `-D lime-agent-ws-port=` at compile time (the environment wins), and `LIME_AGENT_TOKEN` (24 characters or more) for scripts that want fixed ports and a fixed token. Otherwise the app binds two free ports and makes a 32-byte random token from crossbyte's `SecureRandom`, the system's secure random source.

The init macro adds `@:build` hooks to `lime.app.Application` (attach on construction, record a fatal error around `exec`) and `lime.utils.Log` (copy warnings and errors), and defines `HXCPP_STACK_TRACE` and `HXCPP_STACK_LINE` so release builds keep stacks (`-D lime-agent-no-stack` opts out). No app code changes are needed for the default behaviour.

## 2. Endpoint protocol (version 1)

HTTP/1.1 on `127.0.0.1:<port>`, one request per connection. Every request is:

```
POST /lime-agent/v1/<op>
Authorization: Bearer <token>
Content-Type: application/json
Host: 127.0.0.1:<port>    (or localhost:<port>)

{ ...arguments... }
```

Refused with 403 before anything else: a wrong or missing token, any `Origin` header, a `Host` that is not loopback with this port (DNS rebinding), a non-JSON content type (form CSRF). Methods other than POST get 405, bodies over 64 KB get 413 (chunked bodies are read, within the same limit). At most 4 connections; a request must arrive within 5 seconds.

Success is HTTP 200 with a JSON object. Failure is a non-200 status with `{"error": {"code": "...", "message": "..."}}`. Codes: `unauthorized` 403, `input_disabled` 403, `unknown_op` 404, `window_not_found` 404, `window_closed` 410, `bad_request` 400, `too_large` 413, `sensitive` 423, `unsupported` 501 (no tree adapter), `unavailable` 503 (no window, or no frame within 3 seconds), `internal` 500.

Tree nodes leave out what does not apply. `label` is the app's name for the object (`LimeAgent.label`). `hidden` marks an invisible object, listed only with `includeHidden`. `pointer: false` means a click there does not reach it: it, or an ancestor, takes no pointer input. `covered` means it takes input but other objects cover every point of it, and `at` is a point that reaches it when its centre is covered. `more` counts children that `maxNodes` or `maxDepth` left out, and `truncated` says that happened anywhere. The Graphaxe adapter lists every visible object and fills in `pointer`, `covered` and `at` by Graphaxe's own hit test; the OpenFL and Feathers adapters list named, labelled, text and clickable objects and flatten the rest.

All coordinates are **screenshot pixels**: the pixel grid of the PNG that `screenshot` returns. The app divides by the window scale before dispatching to Lime, so an agent can click exactly where it sees something.

| Op | Arguments | Result |
| --- | --- | --- |
| `info` | none | `protocol {version, min}`, `app {name, version, pid, title}`, `lime`, `frameworks`, `capabilities`, `window {id, width, height, scale, viewWidth, viewHeight}` (the main window), `windows` (how many are open), `frame`, `sensitive`, `busy`, `input`, `lastLog`, `lastError`, `extra` (app-supplied facts, left out while sensitive) |
| `windows` | none | `windows`: `{id, title, main, x, y, width, height, scale, viewWidth, viewHeight, focused, hidden, minimized}` for each open window (from 0.4.0) |
| `screenshot` | `window` | `pngBase64`, `width`, `height` (always the view size), `window` |
| `tree` | `window`, `maxNodes` (default 400), `maxDepth` (default 30), `includeHidden` | `adapter`, `window`, `width`, `height`, `truncated`, `nodes`: nested `{kind, name, label, text, x, y, width, height, enabled, focused, hidden, pointer, covered, at, children, more}` |
| `input` | `window`, `events`: 1 to 200 of `{type: mouse_move \| mouse_down \| mouse_up \| wheel \| key_down \| key_up \| text, ...}`; the whole batch is validated before any is sent | `{frame, window}` once every event has been dispatched and two more frames have run; `windowClosed` when the window closed after the last one |
| `logs` | `since` (sequence; 0 for the newest), `limit`, `minLevel` | `entries {seq, time, level, message, source}`, `next`, `dropped` (1000 kept) |
| `errors` | `since`, `limit` | `entries {seq, time, message, stack, fatal}`, `next`, `dropped` (100 kept) |
| `wait_idle` | `window`, `timeoutMs` (default 5000, max 30000), `quietFrames` (default 3) | `idle`, `frame`, `waitedMs`, and `reason` when not idle; with `window`, `window` and `windowClosed` when it has closed |
| `audio` | `windowMs` (default 200, 20 to 1000), `durationMs` (default 0, max 10000), `rateHz` (default 20, 1 to 60) | `windowMs`, `voices`: `{id, kind, name, group, playing, paused, positionMs, lengthMs, loops, gain, volume, pitch, sampleRate, channels, level {rms, peak, rmsDb, peakDb}, unmeasured}` for each sound playing or paused, and `total` (the mix: `rms, peak, rmsDb, peakDb, playing, unmeasured`). With `durationMs`, answered when it has passed: `samples`, `times` (ms from the start), each voice with `series {rms, peak}` (one slot per reading: 0 while paused, null where it was not listed or had no level) and `over {readings, meanRms, maxRms, maxPeak, silent}`, `ended` for one that stopped meanwhile, and `total` with the same summary and its `rms` and `peak` series (from 0.5.0) |
| `command` | `name`, `args` | whatever the app's handler returns |

**Windows** (from 0.4.0). An app can have several windows: OpenFL opens one with `Lib.application.createWindow`, each with its own stage, as a desktop app does for a dialog. `windows` lists them; `id` is Lime's window id and `main` marks `Application.current.window`. Lime has no notion of an owner window, so none is reported; `focused` comes from Lime's focus events and is left out until one has arrived. `screenshot`, `tree`, `input` and `wait_idle` take an optional `window`: an id, or a title (exact, else a unique part of it). Without one they act on the main window, as before 0.4.0. Each window has its own view size; screenshot, tree and input coordinates are in the named window's grid, its tree is its own stage's, and its input goes through its own signals. A window that is not open answers 404 `window_not_found`, or 410 `window_closed` when it was open earlier in this run; both list the open windows. A screenshot or input batch whose window closes before it is done answers 410, except an input batch whose events were all sent, which succeeds with `windowClosed: true`: closing is often what the input was for, like OK in a dialog. `wait_idle` with a closed window still waits and reports `windowClosed`.

Input events are dispatched one per frame through the window's own Lime events (`onMouseMove`, `onMouseDown`, `onMouseUp`, `onMouseWheel`, `onKeyDown`, `onKeyUp`, `onTextInput`), so a game polling input every frame sees a down and an up as separate frames. From 0.4.0 they are sent at the start of a frame, from a Lime timer, which is where real input arrives: outside any Lime event dispatch. Sent from inside `onUpdate`, as before, an app that added a run-once `onUpdate` listener while handling the input lost it: Lime's `Event` removes the wrong listener when one is added ahead of the one running. Keys are names (`a`, `enter`, `f5`, `left`...) with `modifiers: ["ctrl", "shift", "alt", "meta"]`. Mouse `button` is `left`, `middle` or `right`. Wheel `dx`/`dy` are steps; a positive `dy` scrolls down (the app sees Lime's usual sign, which is the opposite); `x`/`y` on a wheel event move the pointer first.

`wait_idle` answers when no input is queued, the app's `busy` hook (if any) is false, and both have held for `quietFrames` update ticks in a row. It counts updates, not renders, because OpenFL skips rendering unchanged frames.

`screenshot` is taken from the app's own framebuffer at the end of its render (a lowest-priority `window.onRender` listener calling `window.readPixels` with the window's framebuffer bound), never from the desktop. Other windows and overlays are never included. Frameworks that skip unchanged frames (OpenFL) are asked to render one. An adapter that can capture directly (Graphaxe renders its stage to a texture) answers at once instead. If the captured image differs from the view size it is scaled to it, so screenshot, tree and input always share one grid.

### WebSocket

The same ops over one connection, on a second port: `ws://127.0.0.1:<wsPort>/lime-agent/v1`, with `wsPort` in the registry entry. The upgrade request gets the HTTP checks: the bearer token in `Authorization`, a loopback `Host` with this port, and no `Origin` (every browser sends one, so pages cannot connect). A failed check answers the upgrade 403; another path, 404. At most 4 sessions; the upgrade must finish within 5 seconds; messages up to 64 KB.

Calls are text messages, `{"id": <any JSON value>, "op": "<op>", "args": {...}}`. Each is answered once, `{"id", "status", "result"}` on success or `{"id", "status", "error": {code, message}}` otherwise, with the status and code the same call gets over HTTP. A call that waits (`screenshot`, `input`, `wait_idle`) is answered when it finishes, so answers can come in another order than the calls: match them by `id`. A message that is not a JSON object with a string `op` is answered with `id` null and 400.

One op exists only here. `subscribe` with `{events: ["log", "error"]}` (either or both; a later `subscribe` replaces the list) answers `{events}`, then sends `{"event": "log", "entry": {seq, time, level, message, source}}` for each log line and `{"event": "error", "entry": {seq, time, message, stack, fatal}}` for each error, as the app records them, the error that ends the app included. Entries have the same `seq` as `logs` and `errors`, so a client that reconnects can page back with those ops.

**Versioning.** The version is in the path. A later v2 adds `/lime-agent/v2/...` and the app can keep serving v1. `info.protocol.min` says the oldest version the app still answers. New ops inside v1 are announced through `capabilities` and never change an existing op's meaning, so agents keep working.

**Audio** (from 0.5.0). The setup macro adds a call to the start of `lime.media.AudioSource`'s `play`, `pause`, `stop` and `dispose`, so every source is noted when it starts playing and dropped when it stops or is disposed; one that ends on its own is dropped when Lime's native backend no longer reports it playing. No Lime change is needed, and forks with the same methods work. At most 256 are kept, dropping a paused one first, so a source an app abandons while paused is not kept forever. A level is RMS and peak over every channel of the frames between the play cursor (`offset + currentTime`) and `windowMs` of playback before it (scaled by pitch), times the source's gain; near the start of a sound the window starts at the beginning instead. Linear values are full scale = 1; `rmsDb` and `peakDb` are dBFS, null for silence. The total mixes the measured sources on a 24 kHz grid, left and right, and takes the same over both; `unmeasured` counts playing sources without decoded samples (streamed). `silent` is the share of readings below 0.001 (-60 dBFS). Adapters name sources through `Adapter.audio()`, which returns `AudioTrack {source, name, group, volume}`; the Graphaxe adapter lists each live engine's voices (`AudioEngine.getEngines`, `getVoices`). Sources no adapter claims are named from Lime's and OpenFL's asset caches when they hold the buffer. Sampling runs from the frame loop like `wait_idle` and never blocks it; a sensitive app refuses `audio` (423) and stops a sampling call.

**Capabilities** in v1: `info`, `screenshot`, `tree`, `logs`, `errors`, `wait_idle`, `audio`, `input` (only when input is enabled), `command:<name>` per app command. Reserved for phase 2: `reload`, `state`.

## 3. Registry of running apps

A per-user directory with one file per running app:

| OS | Directory |
| --- | --- |
| Windows | `%LOCALAPPDATA%\lime-agent\apps` (the per-user profile ACL) |
| macOS | `~/Library/Application Support/lime-agent/apps` |
| Linux | `$XDG_RUNTIME_DIR/lime-agent/apps`, else `~/.local/state/lime-agent/apps` |
| Any (tests) | `LIME_AGENT_REGISTRY` |

`<pid>.json`: `{protocol, pid, name, title, port, wsPort, token, started, capabilities, lime, frameworks, exe}` (`started` in epoch milliseconds; `wsPort` from 0.2.0). Written atomically after the port is listening; deleted when the app exits. From 0.3.1 the app also holds `<pid>.lock` (empty, no token) open for as long as it runs. Windows refuses to delete a file another process has open, so on Windows the MCP server knows an app has ended when it can delete its lock, without connecting: a refused loopback connection there takes about two seconds. Otherwise, and for apps from before 0.3.1, it asks every app for `info` at once and prunes an entry whose port refuses connections or whose app rejects its token.

On macOS and Linux the directory is set to 0700 and the file to 0600, and the app reads the modes back. If they are still group or world accessible the token is not written; the endpoint still runs, reachable only by someone who has the token from the environment. Windows relies on the profile directory's ACL (the user, SYSTEM and Administrators).

When an app dies on an uncaught exception it writes `<pid>.crash.json` (message, stack, last 50 log lines, no token) before the process ends. The MCP server shows crash records from dead apps, prunes registry entries whose port no longer answers, and keeps the 10 newest crash records.

## 4. App-facing API

Nothing is required. For apps that want more, `limeagent.LimeAgent` (all no-ops when the agent is compiled out, so calls need no `#if`):

```haxe
LimeAgent.sensitive = () -> settingsPanel.isOpen;      // blocks screenshot, tree, input and commands; info leaves out extra
LimeAgent.busy = () -> loader.pending > 0;             // consulted by wait_idle
LimeAgent.addInfo("workspace", () -> store.root);      // extra facts in info
LimeAgent.addCommand("open_preferences", args -> {...}); // app-chosen actions, advertised as command:<name>
LimeAgent.reportError(error);                          // errors the app caught itself
LimeAgent.capture = window -> renderer.capture();      // replace readPixels (Vulkan, custom renderers)
LimeAgent.addOverlay(window -> overlays);              // native views over a window, in framebuffer pixels, drawn onto its captures
LimeAgent.addAdapter(adapter);                         // custom UI tree, view size or capture
LimeAgent.label = object -> ...;                       // a short name for a display object in the tree ("card KH"), or null
LimeAgent.setStateHooks(snapshot, restore);            // phase 2; stored, unused in phase 1
```

Adapters the app adds come first. An adapter's `window` is the window the current call is about, and `handles(window)` says whether it can describe that window; by default only the main window, so an adapter written before 0.4.0 is never asked about a dialog. The OpenFL and Feathers adapters describe any window with an OpenFL stage. `LimeAgent.capture` is called with the window to capture. Built-in tree adapters, picked automatically by what is compiled in (most specific first): **Graphaxe** (every visible object, controls and game objects alike), **Feathers UI** (`feathers.controls.*`), **OpenFL** display list (any `DisplayObject`, `TextField` text). Password fields are always reported as `[masked]`. A plain Lime app without a framework has no tree unless it adds an adapter.

The library has no file access beyond its own registry and crash records, runs no commands, and serves no files.

## 5. MCP tools

`lime-agent mcp` is a stdio MCP server (JSON-RPC 2.0, one message per line). It talks only to loopback ports listed in the registry. Each tool takes an optional `app` (pid or part of the name); with exactly one app running it is used by default. `screenshot`, `ui_tree`, `click`, `drag`, `type`, `key`, `scroll` and `wait_idle` take an optional `window` (an id from `list_windows`, or part of its title); without it they act on the main window. Given to an app whose lime-agent is older than 0.4.0, `window` is refused rather than sent to its main window.

| Tool | Does |
| --- | --- |
| `list_apps` | Running apps (pid, name, title, size, capabilities, input on or off, how many windows) and recent crashes |
| `app_info` | Current `info` as JSON, including the app's `extra` fields when available |
| `list_windows` | The app's open windows: id, title, size, position, main, focus |
| `screenshot` | One of the app's windows as an image |
| `record` | `screenshot` again and again, paced to `fps` for `seconds`, each PNG written by the MCP server into `folder` (the app still writes nothing), with `frames.json` |
| `ui_tree` | The UI as an indented outline, one control per line with its bounds |
| `click` | Move, press, release at `x, y`; `button`, `double` |
| `drag` | Move to and press at `fromX, fromY`, `steps` moves (default 10) to `toX, toY`, release there; `button`, `holdMs` |
| `type` | Committed text into the focused control |
| `key` | A key press with modifiers (`press`, `down` or `up`) |
| `scroll` | Wheel steps at an optional point |
| `logs` | Log lines since a sequence number |
| `errors` | Errors with stacks, including the crash record of an app that died |
| `audio` | Each sound with its state and level, and the mix; `windowMs`, `durationMs`, `rateHz` |
| `wait_idle` | Wait until the app has settled after input |

`input_sequence` passes an `events` array to the same input queue as
`click` and `drag`. It takes the same optional `window` argument and
supports inspecting between batches of a held gesture.

A tool for a capability the app does not advertise returns a plain explanation instead of failing. Later capabilities (`reload`) get new tools in the MCP server; existing tools do not change.

## 6. Phase 2 seams

Phase 2 generalizes Phasor's `ClientHost`: a native host that loads the app as a CPPIA script, swaps it on a new build, and rolls back if the new script fails. Phase 1 leaves room for it:

- The host advertises `reload` and `state` in `capabilities` and the registry; agents discover it the same way.
- `reload` becomes a v1 op (`{force}` returning `{generation, accepted, error}`), the same shape as `ClientHost.requestReload` plus its result file, but over the authenticated endpoint instead of a marker file.
- `setStateHooks(snapshot, restore)` is ClientHost's `snapshot()` and `create(saved, true)` under a framework-neutral name.
- The endpoint, registry entry and log rings live in the native host, not in the script, so they survive a reload: the agent sees one app with an increasing `generation`, not a new pid.

## 7. Decisions for Chris

1. **crossbyte for the endpoint (changed in 0.2.0).** 0.1.0 had no dependency: its endpoint was a ~250-line loopback HTTP server on `sys.net.Socket`, since Lime could not ship a crossbyte dependency and crossbyte's native builds need libhxcpp. From 0.2.0 lime-agent depends on crossbyte 1.0.0 and libhxcpp, and serves HTTP with crossbyte's `HTTPServer` and the WebSocket with its `ServerWebSocket`. The reasons: stock hxcpp is outdated, crossbyte needs libhxcpp, and crossbyte brings the WebSocket and its pushed events without a second hand-written server. The runtime is a crossbyte `HostApplication` advanced from `Application.onUpdate`; an app that already runs crossbyte keeps its own, and the endpoint runs on it. The MCP server (`run.n`, on Neko) keeps a blocking client on `sys.net.Socket`: crossbyte's WebSocket client needs a secure random source that Neko lacks, and one request per tool call needs no event loop.
2. **Compiled in unless `-final`.** Adding the haxelib compiles the agent into debug and release builds; `-final` strips it. It still does nothing without `LIME_AGENT=1`. The stricter alternative is debug builds only.
3. **MCP server as `run.n`**, like Lime's own tools, so `haxelib run lime-agent mcp` works wherever Haxe is installed, with no separate download.

## 8. Web builds (HTML5)

A page cannot listen on a socket, so a web build dials out, and the listener lives on the developer's side: the **relay**.

```
lime-agent mcp ──HTTP + token──► relay: one loopback port per page ──WebSocket──► page (the app, in a browser)
                                  relay: 127.0.0.1:47811 ◄── the page dials it, proves itself with the web token
```

**Who listens.** The relay listens on `127.0.0.1:47811` (`LIME_AGENT_RELAY_PORT` to change it). It is a thread of the MCP server, so it runs whenever an agent does; `haxelib run lime-agent relay` runs it alone, for tests and for tools without MCP. Only one process can hold the port: every MCP server tries to bind it when it starts and again every 2 seconds while it does not hold it, so when the server that holds it exits, another takes over and the pages, which redial every 2 seconds, come back. `LIME_AGENT_RELAY=0` keeps an MCP server from listening. The relay is plain Neko (`run.n`) on `sys.net.Socket`, one thread with `select`, and serves nothing else: no files, no other paths.

**Turning it on.** As on native, the haxelib compiles the agent into every build except `-final` (and `-D lime-agent-disable`). It does nothing until asked: `-D lime-agent-autostart`, or `lime-agent=1` in the page's query string (`index.html?lime-agent=1`). Input needs `-D lime-agent-input` or `lime-agent-input=1`. The page dials `ws://127.0.0.1:<port>/lime-agent/v1/page`, with the port from `-D lime-agent-relay-port=`, else `lime-agent-relay=` in the query, else 47811; the host is always `127.0.0.1`. While it is not connected it redials every 2 seconds, quietly.

**Proving itself: the web token.** A page has no registry to read and no environment, so the secret is compiled in. Each user has one web token, 32 random bytes in hex, in a file beside the registry: `%LOCALAPPDATA%\lime-agent\web-token` on Windows, `~/Library/Application Support/lime-agent/web-token` on macOS, `$XDG_STATE_HOME/lime-agent/web-token` (else `~/.local/state/lime-agent/web-token`) on Linux, `0600` in a `0700` directory there. `LIME_AGENT_REGISTRY` does not move it, so a test registry still meets the builds the developer made. Whichever needs it first makes it, the build or the relay, from the system's random source: `/dev/urandom` on macOS and Linux and, on Windows, `RandomNumberGenerator` through PowerShell, since neither Neko nor the Haxe macro interpreter has one of its own. The init macro reads it into web builds only (never native ones), and the relay reads it again for every page, so deleting the file and rebuilding retires the old token. A web build made without `-final` therefore carries the token: it is a development build and should not be published. Even if one is, the token alone is not enough (next paragraph).

**Keeping other pages out.** The relay's port is a WebSocket a browser can reach, so its checks are the reverse of the app endpoint's, which refuses every `Origin`:

- The upgrade needs `Host` `127.0.0.1:<port>` or `localhost:<port>` (DNS rebinding), the path `/lime-agent/v1/page`, and an `Origin` that is loopback: `http://` or `https://` with `localhost`, `127.0.0.1` or `[::1]`, any port. A browser always sends the page's true `Origin` on a WebSocket upgrade and a page cannot change it, so a site on the internet, or one that rebinds its name to 127.0.0.1, is refused at the upgrade with 403. No `Origin` at all is refused too: only pages dial the relay. `LIME_AGENT_WEB_ORIGINS` (exact origins, separated by spaces or commas) adds others, for a dev server on a LAN name.
- Within 5 seconds the page's first message must be `{"op": "hello", "token": "<web token>", "protocol": 1, "app": {...}}`. The token is compared in constant time. Anything else closes the connection (1008) and nothing is registered. At most 8 pages, messages from a page up to 64 MB (a screenshot), the upgrade within 5 seconds and 8 KB.

So a page must come from this machine and carry the token, and only a page can be registered: a foreign site cannot pose as an app to feed an agent what it likes.

**How the page appears in the registry.** For a page that said hello, the relay opens a second loopback port just for it (the page's *app port*), makes a token for it from a seed it drew from the system's random source when it started, and writes `<id>.json` as an app would, `id` being `web-<relay pid>-<n>`: `{protocol, id, platform: "html5", pid: 0, name, title, port, token, started, capabilities, lime, frameworks, url, relay}`, with no `wsPort`. It holds `<id>.lock` open for the page, as an app holds its own, so a reader on Windows knows the entry is dead when the relay's process is. When the page's socket closes (the tab closed or reloaded) or the relay stops, it deletes both. A reloaded page is a new entry.

**The app port** gets exactly the checks of a native app's HTTP endpoint (section 2): no `Origin`, a loopback `Host` with this port, the bearer token, a JSON content type, POST, 64 KB bodies, 4 connections, 5 seconds for the request. The relay sends each request to the page as the WebSocket protocol's call message, `{"id": <n>, "op": "<op>", "args": {...}}`, and the page answers as a native app answers over its WebSocket, `{"id", "status", "result"}` or `{"id", "status", "error"}`, which the relay returns as the HTTP response. So the MCP server talks to a page exactly as to a native app, with the same `AppClient`, the same ops and the same tools. A page that closes while a call waits answers it 503 `unavailable`.

**What the page serves.** The same ops, from the same `Agent`: `info`, `windows` (one), `screenshot` (the canvas, copied with `drawImage` from the lowest-priority `onRender` listener, before the browser composites, so WebGL needs no `preserveDrawingBuffer`; a canvas-2D window the same way), `tree` (the same adapters), `input` (the same Lime window events, plus touch), `logs`, `errors` (also the page's `error` and `unhandledrejection` events), `wait_idle`, `command` and `audio`. Audio lists every `AudioSource` with its state; the browser decodes sound itself, so a source whose buffer holds no samples is listed with `unmeasured`.

Not on the web: the WebSocket `subscribe` op (the relay does not pass pushed events on), crash records (an uncaught error in a frame does not end a page; it is in `errors`), a pid (`info.app.pid` is 0, and tools name the page by its `id`). Browsers stop `requestAnimationFrame` in a hidden tab, so a page in a background tab answers `info`, `logs` and `errors` but not `screenshot`, `input` or `wait_idle`: keep its tab visible, or use a headless browser, as the tests do.

## 9. Android

The native endpoint runs as it is inside an Android app (libhxcpp, crossbyte). What Android adds:

**Turning it on.** An app on a device has no launch environment, so `-D lime-agent-autostart` and `-D lime-agent-input` turn the agent and input on, and `-D lime-agent-port=` and `-D lime-agent-ws-port=` fix its ports. The endpoint binds `127.0.0.1` on the device, which other apps on the device can reach, as other processes on a PC can: the token is what stops them.

**Registry.** The app writes its entry in its own storage, `<applicationStorageDirectory>/lime-agent/apps/<pid>.json`, which only the app (and `run-as` for a debuggable build) can read.

**Finding it from the PC.** The MCP server looks for `adb` (`$ANDROID_HOME`, `$ANDROID_SDK_ROOT`, Lime's `ANDROID_SDK` in `~/.lime/config.xml`, then `PATH`) and, when it finds one, asks each device that is online (only `$ANDROID_SERIAL` when it is set) for its lime-agent apps, in one `adb shell` per device: for each third-party package, `run-as <package> cat files/lime-agent/apps/*.json`. `run-as` works only for a debuggable build, which a development build is (`lime test android -debug`). For each entry it forwards both ports with `adb forward tcp:<local> tcp:<device port>`, the same port number on the PC when it is free, and lists the app with `platform: "android"`, the device's serial and the device's pid. Nothing is written into the PC's registry: every MCP server finds the apps itself, at most every 5 seconds, and `list_apps` always looks again. `LIME_AGENT_ANDROID=0` turns this off.

**Host.** A forwarded request arrives at the app as the PC sent it. The MCP server sends `Host: 127.0.0.1:<device port>`, the port the app listens on, so the app's check stays as tight as on a PC and nothing in the app changes. A tool of your own that uses a forwarded WebSocket port does the same.

**Touch.** `input` takes `touch_start`, `touch_move` and `touch_end` events with `x`, `y` in screenshot pixels and an optional finger `id` (0 to 9, default 0), dispatched through Lime's `Touch.onStart`, `onMove` and `onEnd` with the position as a fraction of the window, as Lime reports a real finger. They work on every platform, so touch handling can be tested on a PC too. `click` and `drag` take `touch: true` to use a finger instead of the mouse.

**Screenshots.** Lime's `readPixels` reads the window's default framebuffer with `glReadPixels(GL_RGBA)`, which GLES allows, so the native path serves Android unchanged.

## 10. Status

Built and tested on Windows 10 with libhxcpp 6.0.0, crossbyte 1.0.0, Lime 8.4.0, OpenFL 9.5.2 and Feathers UI 1.3.0: `samples/basic` (plain Lime), `samples/feathers` (OpenFL and Feathers UI, with a dialog in a window of its own) and `samples/graphaxe` (a Graphaxe scene of cards to drag) pass `haxe tests.hxml` over HTTP, the WebSocket and the MCP server. The macOS and Linux paths (registry location, `chmod` and its check, `/dev/urandom`) have not been built yet.

Web builds (2026-12-09): the HTML5 builds of `samples/basic` and `samples/graphaxe` run in headless Chrome with WebGL from SwiftShader and pass the web tests through an MCP server's relay: the relay's refusals, the page port's refusals, and screenshot, tree, click, type, key, scroll, drag, touch, logs, errors, commands and audio through the MCP tools. Tested on Windows only; Edge, Firefox and Safari have not been tried (Firefox and Safari send the same `Origin` on a WebSocket upgrade, so the checks should hold).

Android (2026-12-09): `samples/basic`, built for x86_64 with `-debug -D lime-agent-autostart -D lime-agent-input`, runs on the API 30 emulator (`pw30`), is found by the MCP server through `adb`, and answers `info`, `tree`, `input` (mouse, touch, text, keys), `wait_idle`, `logs`, `errors` and `command` through the forwarded ports with its Host check unchanged. `screenshot` reads the GLES framebuffer, but the app then dies in Lime's PNG encoder: `lime_image_encode` → libpng → zlib-ng's x86 `crc32_pclmulqdq` → `crc32_fold_load` (`_mm_load_si128` on a stack `crc32_fold ALIGNED_(16)`) takes SIGSEGV `SI_KERNEL`, a general-protection fault, on the x86_64 emulator. That is Lime's to fix; ARM devices take another CRC path and have not been tried. The build needed CrossByte's Android fixes (commit `57c2c94a`, not yet on CrossByte's main) and Lime's Android ndll rebuilt from the current sources (the prebuilt one in the Lime checkouts is older and fails at boot). `samples/graphaxe` (Graphaxe 1.0.0-rc.1, built `android -emulator -debug`) runs there too: its scene tree, cards dragged onto the pile by the mouse and by a finger, logs, and the error Graphaxe catches, all through the MCP tools; its screenshot ends in the same PNG crash. The Android test (`LIME_AGENT_TEST_ANDROID=<serial>`) covers the basic sample.
