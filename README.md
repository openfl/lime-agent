# lime-agent

lime-agent lets a coding agent (Claude Code, Codex, Cursor and others) look at, read and drive a Lime app while you develop it. The agent can take a screenshot of your app's window, read its UI as a list of controls, read its logs and errors with stack traces, hear what it is playing, and click, drag, type, press keys and scroll.

It works with plain Lime, OpenFL, Feathers UI and Graphaxe apps. You add one haxelib and set an environment variable when you launch a development build. Your app's code does not change; native builds use libhxcpp (see [Install](#install)).

## What MCP is

MCP (Model Context Protocol) is a standard way for coding agents to use tools. An MCP server is a small program the agent starts on your machine and talks to over its standard input and output. It lists tools ("screenshot", "click"...), and the agent calls them while it works, the same way it reads files or runs commands.

lime-agent has two parts:

- **The library**, compiled into your app. When you launch the app with `LIME_AGENT=1`, it listens on `127.0.0.1` for requests from the MCP server and answers them from inside the app's frame loop. The endpoint is [crossbyte](https://github.com/dimensionscapeorg/crossbyte)'s HTTP server, and the app also answers over a WebSocket, for tools of your own (see [WebSocket](#websocket)).
- **The MCP server**, `haxelib run lime-agent mcp`. Your agent starts it. It finds running apps through a small per-user registry and turns each tool call into a request to the app.

```
Claude Code <-- stdin/stdout --> lime-agent mcp <-- 127.0.0.1 + token --> your app (LIME_AGENT=1)
```

## Install

```bash
haxelib install lime-agent
haxelib run libhxcpp setup
```

Native builds use [libhxcpp](https://github.com/openfl/libhxcpp), not stock hxcpp: stock hxcpp is outdated, and crossbyte, which lime-agent's endpoint runs on, needs libhxcpp. `haxelib install lime-agent` installs crossbyte and libhxcpp with it, and `haxelib run libhxcpp setup` (once per machine) makes the Haxe compiler and Lime use libhxcpp wherever they ask for hxcpp. libhxcpp's README says how to switch back.

From a checkout instead:

```bash
haxelib dev lime-agent path/to/lime-agent
haxelib install crossbyte 1.0.0
haxelib install libhxcpp
haxelib run libhxcpp setup
haxe run.hxml
```

(`haxe run.hxml` builds `run.n`, the MCP server that `haxelib run` starts.)

## Enable it in your app

Add the haxelib to `project.xml`:

```xml
<haxelib name="lime-agent" />
```

or `-lib lime-agent` in an hxml build. That is the only change. Builds made with `-final` leave it out.

Launch with the agent turned on:

```bash
LIME_AGENT=1 LIME_AGENT_INPUT=1 lime test windows
```

In PowerShell:

```powershell
$env:LIME_AGENT = '1'; $env:LIME_AGENT_INPUT = '1'; lime test windows
```

`LIME_AGENT=1` lets agents look and listen (screenshot, UI tree, logs, errors, audio). `LIME_AGENT_INPUT=1` also lets them click, drag, type, press keys and scroll; leave it out when you only want the agent to watch. On start the app prints a line like `[lime-agent listening on 127.0.0.1:50916 (WebSocket 50917), input on]`.

### Web builds (HTML5)

A page cannot listen on a socket, so a web build dials out to the **relay**, a loopback listener that the MCP server runs on `127.0.0.1:47811`. Open the page with the agent turned on in its address:

```
http://localhost:3000/index.html?lime-agent=1&lime-agent-input=1
```

or build with `-D lime-agent-autostart` (and `-D lime-agent-input`). The page proves itself with a per-user web token that the build reads from `%LOCALAPPDATA%\lime-agent\web-token` (`~/Library/Application Support/lime-agent/web-token` on macOS, `~/.local/state/lime-agent/web-token` on Linux); the first build or relay to need it makes it. The relay registers the page, and every tool works on it as on a native app. `list_apps` names it by an id, `page web-1a2b3c4d "My Game"`. The page redials every 2 seconds, so it finds the relay whichever starts first.

Without an agent running, `haxelib run lime-agent relay` runs the relay alone. `LIME_AGENT_RELAY_PORT` moves it (give the page `lime-agent-relay=<port>` or build with `-D lime-agent-relay-port=<port>`), `LIME_AGENT_RELAY=0` keeps an MCP server from running one, and `LIME_AGENT_WEB_ORIGINS` admits a dev server that is not on `localhost` or `127.0.0.1` (exact origins, separated by spaces or commas).

Keep the page's tab visible: browsers stop drawing hidden tabs, so screenshots, input and `wait_idle` wait for a frame that does not come.

### Android

An Android app has no launch environment, so build it with the agent on, as a debuggable build:

```bash
lime test android -debug -D lime-agent-autostart -D lime-agent-input
```

The MCP server finds `adb` (`ANDROID_HOME`, `ANDROID_SDK_ROOT`, Lime's `ANDROID_SDK`, or `PATH`), reads each device's lime-agent apps with `adb shell run-as` (which only debuggable builds allow), forwards their ports with `adb forward`, and lists them as `android emulator-5554 pid 4321 "My Game"`. Set `ANDROID_SERIAL` to look at one device only, or `LIME_AGENT_ANDROID=0` not to look at all. `-D lime-agent-port=` and `-D lime-agent-ws-port=` fix the app's ports. `click` and `drag` take `touch: true` to use a finger, and `input_sequence` takes `touch_start`, `touch_move` and `touch_end`, on every platform.

## Connect your agent

The command is the same everywhere: `haxelib run lime-agent mcp`.

**Claude Code**

```bash
claude mcp add lime-agent -- haxelib run lime-agent mcp
```

Add `--scope project` to save it in the project's `.mcp.json`, so everyone working on the project gets it. Run `/mcp` inside Claude Code to check that it is connected.

**Codex**

```bash
codex mcp add lime-agent -- haxelib run lime-agent mcp
```

or in `~/.codex/config.toml`:

```toml
[mcp_servers.lime-agent]
command = "haxelib"
args = ["run", "lime-agent", "mcp"]
```

**Cursor**, in `.cursor/mcp.json`:

```json
{
	"mcpServers": {
		"lime-agent": {"command": "haxelib", "args": ["run", "lime-agent", "mcp"]}
	}
}
```

Then ask in plain words, for example: "Take a screenshot of my app and tell me why the Save button is cut off", or "Click Start, wait, and tell me what errors were logged."

To see what the MCP server sees, run `haxelib run lime-agent list` in a terminal.

## Tools

| Tool | What it does |
| --- | --- |
| `list_apps` | Running apps with lime-agent on, their window size, whether input is allowed, and recent crashes |
| `app_info` | Current app info as JSON, including capabilities, window size and app-specific data registered with `LimeAgent.addInfo` |
| `app_command` | Run an app command by name with a JSON arguments object. Discover command names in `app_info` under capabilities. |
| `list_windows` | The app's open windows: id, title, size, position, which is the main one and which has focus |
| `screenshot` | One of the app's windows as an image |
| `record` | Screenshots of a window at up to 60 a second for up to 120 s, written into a folder as `frame-00000.png` on with `frames.json` (each frame's time), for making videos; nothing is returned but a summary. The rate it reaches is the app's PNG encoding speed (about 8 a second at 1920 by 1080). |
| `ui_tree` | The UI as an outline: kind, name, label, text and bounds of each control or game object, and whether a click reaches it |
| `click` | Click at a point (left, right or middle; double-click) |
| `drag` | Press at one point, move to another one frame at a time and release there: drag and drop, sliders, selections |
| `input_sequence` | Replay mouse, key, wheel or text events one per frame. Send arbitrary paths or pause between batches to inspect a held gesture. |
| `type` | Type text into the focused control |
| `key` | Press a key, with ctrl, shift, alt or meta |
| `scroll` | Scroll with the mouse wheel, optionally at a point |
| `logs` | `trace` output and Lime log messages |
| `errors` | Errors with stack traces; for an app that crashed, its crash record |
| `audio` | What the app is playing: each sound's name, group, state, position, length, loops, gain and pitch, its level now and the mixed level, once or sampled over a few seconds |
| `wait_idle` | Wait until the app has handled the input and settled |

Coordinates are pixels in the screenshot, so an agent clicks where it sees something. In `ui_tree`, an object a click cannot reach says so: `no-pointer` when it lets clicks through, `covered` when other objects cover all of it, and `click at x,y` when its centre is covered but another point is not. With one app running, tools use it; with several, they take an `app` argument (the pid or part of the name).

An app can have several windows, such as dialogs opened as windows of their own with OpenFL's `Lib.application.createWindow`. `list_windows` shows them, and `screenshot`, `ui_tree`, `click`, `drag`, `input_sequence`, `type`, `key`, `scroll` and `wait_idle` take a `window` argument (an id from `list_windows`, or part of its title) to act on one. Without it they act on the main window. A window that has closed is reported as closed, with the windows that are still open.

`audio` lets an agent hear: a build where a song's vocals are missing looks fine in a screenshot, but its vocal track reads silent. Every Lime `AudioSource` the app plays is listed while it plays or is paused, so OpenFL, Flixel and Graphaxe sound is covered without app changes. A sound's level is measured from its decoded samples just behind the play cursor (the last 200 ms by default), times its gain: RMS and peak, linear and in dBFS. The total mixes them. With `durationMs` the tool reads the levels repeatedly (20 times a second by default) and says how often each sound was silent (below -60 dBFS), which tells a silent track from a quiet one. Graphaxe voices are named by their sound's path and listed with their group (`music`, `sfx`); other sounds are named by their asset id when Lime's or OpenFL's asset cache holds them.

Input goes through Lime's own window events, the same path as a real mouse and keyboard, so your app's handlers run exactly as they would for a person.

## WebSocket

Besides HTTP, a running app answers over a WebSocket on a second loopback port, for tools that would rather keep one connection open, or want the app's logs and errors as they happen. The MCP server does not need it.

Each running app's registry entry (the directory `haxelib run lime-agent registry` prints, one `<pid>.json` per app) has the WebSocket port as `wsPort` and the token. Connect to `ws://127.0.0.1:<wsPort>/lime-agent/v1` with the header `Authorization: Bearer <token>`. The upgrade gets the same checks as an HTTP request, so a browser page cannot connect.

Send each call as a text message, and match answers by `id`, since a call that waits (`wait_idle`, `input`, `screenshot`) is answered when it finishes:

```json
{"id": 1, "op": "info", "args": {}}
{"id": 1, "status": 200, "result": {"protocol": {"version": 1, "min": 1}, ...}}
{"id": 2, "status": 403, "error": {"code": "input_disabled", "message": "..."}}
```

The ops, their arguments and the status of each answer are the same as over HTTP ([docs/design.md](docs/design.md)). One more op exists only here: `{"op": "subscribe", "args": {"events": ["log", "error"]}}` sends each new log line and error as `{"event": "log", "entry": {...}}` or `{"event": "error", "entry": {...}}` until the connection closes.

In Node 22 or later, for example:

```js
const app = JSON.parse(fs.readFileSync(entryPath, "utf8"));
const ws = new WebSocket(`ws://127.0.0.1:${app.wsPort}/lime-agent/v1`, {headers: {Authorization: `Bearer ${app.token}`}});
ws.onopen = () => ws.send(JSON.stringify({id: 1, op: "subscribe", args: {events: ["log", "error"]}}));
ws.onmessage = message => console.log(message.data);
```

Set `LIME_AGENT_WS_PORT` (1024 to 65535) for a fixed port, as `LIME_AGENT_PORT` fixes the HTTP one.

## Security

lime-agent is for development builds on your own machine.

- **Off unless you turn it on.** Without `LIME_AGENT=1` the app opens no socket. `-final` builds do not contain it at all.
- **Watching and driving are separate.** Input needs `LIME_AGENT_INPUT=1` as well.
- **Loopback only.** The app listens on `127.0.0.1` (one port for HTTP, one for the WebSocket), never on a network interface. On Android that is the device's loopback, which other apps on the device can reach as other programs on a PC can; the token stops them.
- **A token on every request and every WebSocket connection.** Each launch makes a new random 32-byte token. It is written only to the registry file, which only your user can read (`%LOCALAPPDATA%\lime-agent\apps` on Windows; a `0700` directory with `0600` files on macOS and Linux). If the app cannot make the directory private, it does not write the token.
- **Browsers are refused.** Any request with an `Origin` header, a `Host` other than the loopback address, or a non-JSON body is refused, so a web page cannot reach the app even if it guesses the port. A WebSocket upgrade with an `Origin` or a foreign `Host` is refused the same way. A web page's own port, which the relay opens for it, refuses them too.
- **Only your own pages reach the relay.** The relay is the one port meant for browsers, and it takes a page only from a loopback origin (`http://localhost:*`, `http://127.0.0.1:*`, `http://[::1]:*`, or one you list in `LIME_AGENT_WEB_ORIGINS`), with a loopback `Host`, carrying your web token in its first message. Browsers send a page's true origin and pages cannot change it, so a site on the internet, or one that points its name at 127.0.0.1, is refused before it can say anything, and cannot pose as an app to feed your agent what it likes.
- **A web build without `-final` carries your web token.** Do not publish one. If one gets out, delete the `web-token` file and rebuild: the relay reads the file for every page, so the old token stops working. Even with the token, a page on another site is refused by its origin.
- **No files, no commands.** The app answers only the operations listed above. It reads and writes no files except its own registry entry and crash record, and runs nothing.
- **Sensitive screens are blocked.** Password fields are reported as `[masked]`. An app can mark a moment as sensitive (`LimeAgent.sensitive`), which blocks screenshots, the UI tree and input until it ends.
- **The screenshot is the app's own framebuffer.** Other windows and the rest of your desktop are never captured.

## Optional: tell the agent more

Nothing below is required. Wrap calls in `#if lime_agent` if the haxelib is not always present.

```haxe
import limeagent.LimeAgent;

LimeAgent.sensitive = () -> settingsPanel.visible;     // block inspection and input while true
LimeAgent.busy = () -> loader.pending > 0;            // wait_idle waits while true
LimeAgent.addInfo("level", () -> game.levelName);     // extra facts in list_apps / info
LimeAgent.addCommand("restart_level", args -> {       // an action agents can run by name
	game.restart();
	return {ok: true};
});
LimeAgent.reportError(error);                         // an error you caught but want the agent to see
LimeAgent.capture = window -> renderer.capture(window); // for renderers readPixels cannot see (Vulkan); any of the app's windows
LimeAgent.addOverlay(window -> [{image: webViewImage, x: 320, y: 590}]); // native views over the window (a web view, a video), drawn onto its captures
LimeAgent.addAdapter(new MyTreeAdapter());            // a UI tree for a custom framework
LimeAgent.label = object -> object is Card ? (cast object : Card).id : null; // names game objects in ui_tree ("card KH")
```

OpenFL, Feathers UI and Graphaxe UI trees are built in. The Graphaxe tree lists every visible object, so a game's sprites, quads and images show with their bounds even when nothing names them; `LimeAgent.label` lets the app name them. A plain Lime app has no display list, so it shows a UI tree only if it adds an adapter; `samples/basic` shows how.

## Limits

- Native desktop builds through libhxcpp (Windows, macOS, Linux), Android builds through libhxcpp, and HTML5 builds through the relay. HashLink is not supported yet.
- A web page answers every op except the WebSocket's `subscribe`: the relay does not pass pushed events on, and other tools reach a page only through its HTTP port. An error a page throws does not end it, so it is listed by `errors` and there is no crash record. Audio levels need decoded samples, which a browser keeps to itself for most sounds: those are listed without a level.
- With crossbyte on the class path (lime-agent brings it), `haxe.Timer` is CrossByte's, and in a web build it never fires unless a CrossByte runtime is running; Lime's own uses of `haxe.Timer.delay` on HTML5 are affected too. This is CrossByte's to fix; lime-agent's page side does not use `haxe.Timer`.
- Android apps are found only in debuggable builds (`-debug`), since the MCP server reads their registry entry with `run-as`. An Android app's crash record stays on the device, where the MCP server does not read it: `adb shell run-as <package> cat files/lime-agent/apps/<pid>.crash.json`.
- On the x86_64 Android emulator, a screenshot ends an app built with Lime's debug native libraries from before [openfl/lime#2799](https://github.com/openfl/lime/pull/2799) (2026-12-09). Rebuild them from a newer Lime with `lime rebuild android -clean`. ARM devices have not been tried.
- The app answers from its frame loop. If the loop is stuck, the tools say the app is not responding, which is often the clue you need.
- Screenshots read the window's OpenGL framebuffer. Vulkan windows need `LimeAgent.capture` or a framework adapter that captures (Graphaxe's does).
- When an app dies on an uncaught exception, lime-agent writes a crash record first, and `errors` returns it. On Windows the dying app may show its own error box until you close it.
- Audio levels are what each sound sends to the mixer, not what the speakers play: the system volume and effects applied after the mixer are not included. A streamed sound (Graphaxe's `AudioEngine.stream`, Lime's streamed Vorbis) is listed with its state and position but no level, since its decoded samples are not kept.
- Graphaxe catches the errors its own callbacks throw. lime-agent lists each one, with the phase it was thrown in, from Graphaxe's `UNCAUGHT_ERROR` event and leaves it unhandled; one that no listener in the app handles is the crash record.

## Tests

The tests need no network beyond loopback and make no API calls.

```bash
haxe run.hxml
haxelib run lime build samples/basic windows
haxelib run lime build samples/feathers windows
cd samples/graphaxe && haxelib run graphaxe build windows && cd ../..
haxelib run lime build samples/basic html5
cd samples/graphaxe && haxelib run graphaxe build html5 && cd ../..
haxe tests.hxml
```

The web builds are opened in a headless Chrome, Edge or Chromium (`LIME_AGENT_TEST_BROWSER` names another), served from loopback, and reached through the relay of an MCP server; they are skipped when not built or when no browser is found. They launch the samples, check every endpoint over HTTP and the WebSocket (including the security refusals), drive the samples through the MCP server (dragging cards in the Graphaxe sample), and crash them on purpose to check the crash record. The Graphaxe sample needs Graphaxe and `haxelib dev lime-agent` pointing at the checkout; the tests skip it when it is not built. The samples build with libhxcpp, like any app that uses lime-agent.

## Protocol

The endpoint protocol, the WebSocket, the registry format and the plan for hot reload are in [docs/design.md](docs/design.md). Changes by version are in [CHANGELOG.md](CHANGELOG.md).

## License

[Mozilla Public License 2.0](LICENSE).
