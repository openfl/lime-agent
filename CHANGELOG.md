# Changelog

## Unreleased

### Added

- Web builds. A page cannot listen, so it dials the relay, a loopback WebSocket listener the MCP server runs on
  `127.0.0.1:47811` (`haxelib run lime-agent relay` runs it alone). The relay takes a page only from a loopback origin,
  with a loopback `Host`, carrying the per-user web token that the init macro compiles into web builds; it then opens a
  loopback port for the page, writes its registry entry (`platform: "html5"`, an `id` instead of a pid) and passes each
  request on that port to the page as a call, so every op and tool works on a page as on a native app: the screenshot
  is the WebGL canvas, input goes through the same Lime window events, and errors the page throws are listed. Turn it
  on with `?lime-agent=1` (`&lime-agent-input=1`) in the page's address or `-D lime-agent-autostart`. Native apps are
  unchanged. See docs/design.md, section 8.
- Android. An app built with `-D lime-agent-autostart` (and `-D lime-agent-input`) keeps its registry entry in its own
  storage; the MCP server finds debuggable apps on every device through `adb shell run-as`, forwards their ports with
  `adb forward` and asks them with `Host` set to the port they listen on. `-D lime-agent-port` and
  `-D lime-agent-ws-port` fix the ports at compile time. See docs/design.md, section 9.
- Touch. `input` takes `touch_start`, `touch_move` and `touch_end` (with a finger `id`), sent through Lime's `Touch`
  signals on every platform; `click` and `drag` take `touch: true`.
- Tools name a web page by its id and an Android app by its device and pid, and `app` selects either by its id.

- Agents can hear. An `audio` op and MCP tool list what an app is playing: each sound with its name or asset path when
  known, whether it plays or is paused, position and length, loops, gain, pitch, Graphaxe group and volume, and its
  level now, RMS and peak (linear and dBFS) from its decoded samples at the play cursor times its gain, plus the mixed
  level of them all. `durationMs` reads the levels repeatedly (`rateHz`, default 20) and reports each sound's series
  and how often it was silent, to tell a silent track from a quiet one. Every Lime `AudioSource` is tracked through a
  build macro, so OpenFL, Flixel and Graphaxe sound is covered with no change to Lime or the app; the Graphaxe adapter
  adds paths and groups (`Adapter.audio()` lets any adapter name its sounds). Streamed sounds are listed without a
  level. `samples/basic` plays a tone and silence, `samples/graphaxe` a tone as music, and the tests check their
  levels.
- Keys reach games built on FunkinCrew's Lime fork, which delivers each key a second time through
  `onKeyDownPrecise`/`onKeyUpPrecise` with a nanosecond timestamp; Friday Night Funkin' reads note hits only from
  those. lime-agent dispatches them too, stamped from the clock that game compares against, whenever the window has
  them. They are found by name, so stock Lime is unaffected and no fork is needed to compile.
- The OpenFL and Feathers UI trees say whether a click reaches a node, as the Graphaxe tree does: `covered` when no
  point of it reaches it, `at` when its centre does not and another point does. Each point goes through OpenFL's own
  click hit test, so a row scrolled out of a list, or drawn over, is covered. A click taken by a container whose
  `mouseChildren` is off counts as reaching the children it is taken for, so a button's label is not called covered.
  Checked for objects that can be clicked and for objects with text, since text is what an agent finds a control by.

### Fixed

- Input goes out at most one event a frame wherever the timer that sends it runs more often than the frame loop, as the
  browser's does.
- A tool call could wait forever on an app that started its answer and then sent a little at a time without
  finishing, as a stalling frame loop writing a large `logs` answer can: the socket timeout restarted with every byte.
  Each call now gives up when its own timeout runs out, and says the app did not answer.
- Errors a Graphaxe app throws in its update, render, input or resize callbacks were missing from `errors`: Graphaxe
  catches them and shows its own error box. The Graphaxe adapter now listens for `UncaughtErrorEvent.UNCAUGHT_ERROR`
  on each runtime and lists every one with its phase and stack, without marking it handled. One no listener in the app
  handles ends the app, so it is recorded as the crash, before Graphaxe's error box opens.
- With several Graphaxe windows open, a screenshot or tree of the main one could be another's, with clicks scaled to the
  other's size, and the others had no tree at all. The Graphaxe adapter now acts on the window it is asked about, and
  describes every window Graphaxe runs. Looking at one leaves the app's current window as it was.
- `onUpdate` listeners take no frame time, so lime-agent compiles against Lime forks that pass it as a `Float`.

## 0.4.0 - 2026-11-01

### Added

- Several windows. A `windows` op and a `list_windows` tool list an app's open windows: id, title, size, position,
  which is the main one and, once Lime has said, which has focus. `screenshot`, `tree`/`ui_tree`, `input` (`click`,
  `drag`, `type`, `key`, `scroll`) and `wait_idle` take an optional `window`, an id or a title; without one they act
  on the main window as before. A window's tree is its own OpenFL stage, its screenshot its own framebuffer and its
  input goes through its own Lime signals, so dialogs an app opens with `Lib.application.createWindow` can be read
  and driven. A window that is not open answers 404 `window_not_found`, or 410 `window_closed` when it was open
  earlier, with the windows still open; an input batch that closes its window succeeds with `windowClosed`.
- `Adapter.window` and `Adapter.handles(window)`, so an adapter can describe windows besides the main one. An adapter
  written before 0.4.0 is asked only about the main window. `LimeAgent.capture` is called with the window to capture.
- `samples/feathers` opens a Rename dialog in a window of its own, and the tests drive it.

### Changed

- Input is sent from a Lime timer at the start of a frame, where real input arrives, not from inside `onUpdate`. Sent
  from inside it, an app that added a run-once `onUpdate` listener while handling the input lost that listener, so,
  for one, a dialog that closed itself on the next frame stayed open.
- The MCP server refuses `window` for an app whose lime-agent is older than 0.4.0, which would otherwise act on its
  main window.

## 0.3.1 - 2026-11-01

### Fixed

- `list_apps`, and every tool that has to pick an app, waited about two seconds on Windows for each registry entry
  left by an app that had ended without removing it, one entry after another: a refused loopback connection there
  takes that long. With eight such entries a call took 16 seconds. A running app now holds `<pid>.lock` open beside
  its entry, and on Windows the MCP server prunes an entry at once when it can delete that lock, which Windows only
  allows once the app has ended. Entries from apps before 0.3.1, and every entry elsewhere, are asked for `info` all
  at once, so a call waits at most about two seconds however many there are, and three for apps that are stuck.

## 0.3.0 - 2026-10-24

### Added

- A `drag` tool: press at `fromX, fromY`, move to `toX, toY` in `steps` moves (10 by default), one a frame, and
  release there, through the app's own mouse events like `click`. `holdMs` holds the button at the start first, for
  apps that wait for a long press. It needs `LIME_AGENT_INPUT=1`, as all input does, and works with apps on 0.2.0.
- `LimeAgent.label`, a function that names display objects in the UI tree ("card KH", "pile t3"). A labelled object is
  always listed, in the OpenFL, Feathers UI and Graphaxe trees.
- Tree nodes say whether a click reaches them: `pointer: false` for an object that lets clicks through, `covered` for
  one other objects hide completely, and `at`, a point that reaches it, when its centre is covered. `hidden` marks the
  invisible objects that `includeHidden` lists.
- `maxDepth` (30 by default) bounds the tree as `maxNodes` does, and `more` on a node counts the children either left
  out. `ui_tree` takes both.
- `samples/graphaxe`, a Graphaxe scene of cards to drag onto a pile, and tests that drive it.

### Changed

- The Graphaxe tree lists every visible object, not only controls and named objects, so a game's sprites, quads and
  images show with their class, name, label, text and bounds. Bounds are the object's bounds on the stage, so a
  rotated or pivoted object is placed right.

## 0.2.0 - 2026-10-24

### Changed

- The endpoint runs on [crossbyte](https://github.com/dimensionscapeorg/crossbyte): its `HTTPServer` for HTTP and its
  `ServerWebSocket` for the WebSocket, in a crossbyte runtime advanced from the app's frame loop, or in the app's own
  runtime when it already runs crossbyte. lime-agent's own HTTP server is gone. The HTTP protocol, its checks and its
  answers are the same as before, so the MCP server and scripts written for 0.1.0 work unchanged.
- lime-agent depends on crossbyte 1.0.0 and [libhxcpp](https://github.com/openfl/libhxcpp). Native builds use libhxcpp,
  not stock hxcpp: stock hxcpp is outdated, and crossbyte needs libhxcpp. (Upgrading)
- The launch line names both ports: `[lime-agent listening on 127.0.0.1:50916 (WebSocket 50917), input on]`.
- Tokens come from crossbyte's `SecureRandom`.
- A request with a chunked body is read, within the same 64 KB limit, where 0.1.0 answered it 411.

### Added

- A WebSocket on a second loopback port, `ws://127.0.0.1:<wsPort>/lime-agent/v1`. The upgrade gets the same checks as
  every HTTP request: the bearer token, a loopback `Host` and no browser `Origin`. A message is
  `{"id", "op", "args"}`, answered with `{"id", "status", "result"}` or `{"id", "status", "error"}`, the status being
  the one the same call gets over HTTP. Several calls can be in flight on one connection, each answered when it
  finishes.
- `subscribe` on the WebSocket, with `events: ["log", "error"]`, pushes each log line and error as the app records it.
- `wsPort` in the registry entry, and `LIME_AGENT_WS_PORT` for a fixed WebSocket port.

### Upgrading

- `haxelib install lime-agent` installs crossbyte and libhxcpp. Then run `haxelib run libhxcpp setup` once, so the
  Haxe compiler and Lime build with libhxcpp wherever they ask for hxcpp. libhxcpp's README says how to switch back.

## 0.1.0 - 2026-10-23

First development release: screenshot, UI tree, logs, errors, input and an MCP server.
