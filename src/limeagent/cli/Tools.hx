package limeagent.cli;

import haxe.Json;
import limeagent.Registry;
import limeagent.cli.AppClient;

typedef ToolResult = {text:String, ?image:String, ?isError:Bool};

/** A live app: its registry entry, a client for it, and its latest `info`. */
typedef LiveApp = {client:AppClient, info:Dynamic};

/** The MCP tools. Each maps to one or two endpoint calls and answers in short plain text. */
class Tools {
	static var APP = {type: "string", description: "The app's pid, its id (a web page's or an Android app's, from list_apps) or part of its name. Optional when exactly one app is running."};
	static var TOUCH = {type: "boolean", description: "Use a finger (touch events) instead of the mouse, as on a phone."};
	static var WINDOW = {type: "string", description: "A window id from list_windows, or part of its title. Optional: the app's main window when left out."};

	public static function definitions():Array<Dynamic> {
		return [
			tool("list_apps", "List running Lime apps that have lime-agent enabled, with their window size and whether input is allowed, plus recent crashes.", {}, true),
			tool("app_info", "Read the app's current info as JSON, including capabilities, view size, and any app-specific inspection data in extra.", {app: APP}, true),
			tool("app_command", "Run a command registered by the app. Find command names in app_info capabilities (command:<name>) and app-specific arguments in extra.", {
				app: APP,
				name: {type: "string", minLength: 1},
				args: {type: "object", description: "Arguments accepted by the registered command."}
			}, false, ["name"]),
			tool("list_windows", "List the app's open windows: id, title, size, position, which is the main one and which has focus. "
				+ "Dialogs an app opens as windows of their own show here; pass a window's id to the other tools to act on it.", {app: APP}, true),
			tool("screenshot", "Capture one of the app's windows as a PNG (the main window unless window is given). Coordinates for click, drag and scroll are pixels in this image.",
				{app: APP, window: WINDOW}, true),
			tool("record", "Record one of the app's windows into a folder as PNG frames (frame-00000.png on), screenshots taken at up to fps for seconds, "
				+ "without returning them, and frames.json with each frame's time in milliseconds from the start. For videos: encode the frames with ffmpeg.", {
				app: APP,
				window: WINDOW,
				folder: {type: "string", description: "An absolute folder path; it is created if missing, and frames already in it are overwritten."},
				seconds: {type: "number", description: "How long to record (default 5, at most 120)."},
				fps: {type: "integer", description: "Frames a second to aim for (default 30, at most 60). The app's capture speed can hold it lower; the result says what it reached."}
			}, false, ["folder"]),
			tool("ui_tree", "The app's UI as an outline, one object per line: its kind, #name, (label), \"text\" and bounds [x,y width x height] in screenshot pixels, "
				+ "then whether a click there reaches it (no-pointer, covered, or a point to click at when its centre is covered). Later siblings draw on top.",
				{
					app: APP,
					window: WINDOW,
					maxNodes: {type: "integer", description: "At most this many objects (default 400)."},
					maxDepth: {type: "integer", description: "At most this many levels deep (default 30)."}
				}, true),
			tool("click", "Click at a point in screenshot pixels, through the window's own mouse events.", {
				app: APP,
				window: WINDOW,
				x: {type: "number"},
				y: {type: "number"},
				button: {type: "string", "enum": ["left", "right", "middle"]},
				double: {type: "boolean", description: "Double-click."},
				touch: TOUCH
			}, false, ["x", "y"]),
			tool("drag", "Press at one point, move to another and release there, through the app's own mouse events: drag and drop, sliders, selections. "
				+ "Coordinates are screenshot pixels. Moves go one per frame, so the app sees the motion.", {
				app: APP,
				window: WINDOW,
				fromX: {type: "number"},
				fromY: {type: "number"},
				toX: {type: "number"},
				toY: {type: "number"},
				button: {type: "string", "enum": ["left", "right", "middle"]},
				steps: {type: "integer", description: "Moves from the start to the end (default 10, at most 100)."},
				holdMs: {type: "integer", description: "Hold the button at the start this long before moving, for apps that wait for a long press (default 0, at most 10000)."},
				touch: TOUCH
			}, false, ["fromX", "fromY", "toX", "toY"]),
			tool("input_sequence", "Replay 1 to 200 events through the window's own Lime events, one per frame. "
				+ "Use screenshot pixels for pointer events. To inspect a held gesture, send the down and moves first, then send the up in a later call.", {
				app: APP,
				window: WINDOW,
				events: {type: "array", minItems: 1, maxItems: 200, items: {
					type: "object",
					required: ["type"],
					additionalProperties: false,
					properties: {
						type: {type: "string", "enum": ["mouse_move", "mouse_down", "mouse_up", "wheel", "key_down", "key_up", "text", "touch_start", "touch_move", "touch_end"]},
						x: {type: "number", description: "Required for mouse and touch events. For wheel events, x and y are optional as a pair."},
						y: {type: "number"},
						button: {type: "string", "enum": ["left", "right", "middle"]},
						dx: {type: "number", description: "Horizontal wheel steps."},
						dy: {type: "number", description: "Vertical wheel steps."},
						key: {type: "string", description: "Required for key_down and key_up. Use the same key names as the key tool."},
						modifiers: {type: "array", items: {type: "string", "enum": ["ctrl", "shift", "alt", "meta"]}},
						text: {type: "string", description: "Required for a text event."},
							id: {type: "integer", description: "Which finger, for touch events: 0 (default) to 9."}
					}
				}}
			}, false, ["events"]),
			tool("type", "Type text into the focused control of a window, as committed text input.", {app: APP, window: WINDOW, text: {type: "string"}}, false, ["text"]),
			tool("key", "Press a key, with optional modifiers. Keys: letters, digits, punctuation, enter, tab, escape, backspace, delete, space, arrows (left, right, up, down), home, end, pageup, pagedown, insert, f1-f12.", {
				app: APP,
				window: WINDOW,
				key: {type: "string"},
				modifiers: {type: "array", items: {type: "string", "enum": ["ctrl", "shift", "alt", "meta"]}},
				action: {type: "string", "enum": ["press", "down", "up"], description: "press (default) sends down then up."}
			}, false, ["key"]),
			tool("scroll", "Scroll with the mouse wheel. Positive dy scrolls down, positive dx scrolls right; units are wheel steps.", {
				app: APP,
				window: WINDOW,
				dx: {type: "number"},
				dy: {type: "number"},
				x: {type: "number", description: "Optional point to scroll at, in screenshot pixels."},
				y: {type: "number"}
			}, false),
			tool("logs", "Recent log lines (trace output and Lime log messages). Pass the returned next value as since to read only newer lines.", {
				app: APP,
				since: {type: "integer"},
				limit: {type: "integer", description: "Default 100."},
				minLevel: {type: "string", "enum": ["verbose", "debug", "trace", "info", "warn", "error"]}
			}, true),
			tool("errors", "Errors with stack traces: uncaught exceptions, Lime errors and errors the app reported. For an app that crashed, its crash record.", {
				app: APP,
				since: {type: "integer"}
			}, true),
			tool("audio", "What the app is playing: each sound (Lime source, or a Graphaxe voice with its asset path and group) with whether it plays or is paused, "
				+ "position, length, loops, gain, pitch and its level now (RMS and peak in dBFS, from its decoded samples at the play cursor, times its gain), "
				+ "and the mixed level of them all. Pass durationMs to read the levels repeatedly over that long, to tell silent from playing but quiet.", {
				app: APP,
				windowMs: {type: "integer", description: "Each level covers this much playback before the cursor (default 200, 20 to 1000)."},
				durationMs: {type: "integer", description: "Read the levels over this long instead of once (at most 10000)."},
				rateHz: {type: "integer", description: "Readings per second while sampling (default 20, at most 60)."}
			}, true),
			tool("wait_idle", "Wait until the app has handled queued input and is not busy, for a few frames in a row. Use after input, before a screenshot.", {
				app: APP,
				window: WINDOW,
				timeoutMs: {type: "integer", description: "Default 5000, at most 30000."},
				quietFrames: {type: "integer", description: "Default 3."}
			}, true)
		];
	}

	static function tool(name:String, description:String, properties:Dynamic, readOnly:Bool, ?required:Array<String>):Dynamic {
		var schema:Dynamic = {type: "object", properties: properties, additionalProperties: false};
		if (required != null) schema.required = required;
		return {name: name, description: description, inputSchema: schema, annotations: {readOnlyHint: readOnly, openWorldHint: false}};
	}

	public static function call(name:String, args:Dynamic):ToolResult {
		try {
			return switch name {
				case "list_apps": listApps();
				case "app_info": {text: Json.stringify(resolve(args.app).info, null, "  ")};
				case "app_command":
					if (!Std.isOfType(args.name, String) || StringTools.trim(args.name) == "") throw "name must be a command name.";
					var commandArgs = args.args == null ? {} : args.args;
					if (Type.typeof(commandArgs) != TObject) throw "args must be an object.";
					var response = commandClient(args.app).call("command", {name: args.name, args: commandArgs});
					{text: Json.stringify(response.result)};
				case "list_windows": listWindows(args);
				case "screenshot": screenshot(args);
				case "record": record(args);
				case "ui_tree": uiTree(args);
				case "click":
					var x = number(args.x, "x"), y = number(args.y, "y");
					var button = args.button == null ? "left" : args.button;
					var touch = args.touch == true;
					var press:Array<Dynamic> = touch ? [{type: "touch_start", x: x, y: y}, {type: "touch_end", x: x, y: y}]
						: [{type: "mouse_down", x: x, y: y, button: button}, {type: "mouse_up", x: x, y: y, button: button}];
					var move:Dynamic = {type: "mouse_move", x: x, y: y};
					var events:Array<Dynamic> = touch ? press : [move].concat(press);
					if (args.double == true) events = events.concat(press);
					input(args, events, touch ? '${args.double == true ? "Double-tapped" : "Tapped"} at $x,$y.' : '${args.double == true ? "Double-clicked" : "Clicked"} $button at $x,$y.');
				case "drag": drag(args);
				case "input_sequence":
					if (!Std.isOfType(args.events, Array)) throw "events must be an array.";
					var events:Array<Dynamic> = args.events;
					input(args, events, 'Sent ${events.length} input events.');
				case "type":
					if (!Std.isOfType(args.text, String)) throw "text is required.";
					input(args, [{type: "text", text: args.text}], 'Typed ${(args.text : String).length} characters.');
				case "key":
					var action = args.action == null ? "press" : args.action;
					var down = {type: "key_down", key: args.key, modifiers: args.modifiers}, up = {type: "key_up", key: args.key, modifiers: args.modifiers};
					var events:Array<Dynamic> = switch action {
						case "press": [down, up];
						case "down": [down];
						case "up": [up];
						default: throw "action must be press, down or up.";
					};
					var combo = (args.modifiers == null ? [] : (args.modifiers : Array<String>)).concat([args.key]).join("+");
					input(args, events, 'Key $action: $combo.');
				case "scroll":
					var event:Dynamic = {type: "wheel", dx: args.dx == null ? 0 : number(args.dx, "dx"), dy: args.dy == null ? 0 : number(args.dy, "dy")};
					if (args.x != null || args.y != null) {
						event.x = number(args.x, "x");
						event.y = number(args.y, "y");
					}
					input(args, [event], 'Scrolled ${event.dx},${event.dy}.');
				case "logs": logs(args);
				case "errors": errors(args);
				case "wait_idle": waitIdle(args);
				case "audio": audio(args);
				default: {text: 'Unknown tool "$name".', isError: true};
			}
		} catch (error:AppError) {
			return {text: explain(error), isError: true};
		} catch (error:Unreachable) {
			return {text: error.message, isError: true};
		} catch (error:Dynamic) {
			return {text: Std.string(error), isError: true};
		}
	}

	// Apps

	/** Every registered app that answers; entries whose app is gone are removed. */
	public static function liveApps(fresh = true):Array<LiveApp> {
		var items:Array<{path:Null<String>, entry:Dynamic}> = [];
		for (item in Registry.entries()) {
			if (Registry.ended(item.path) == true) Registry.prune(item.path);
			else items.push(item);
		}
		// Apps on Android devices, found through adb and forwarded; they are in no registry here.
		for (entry in Android.apps(fresh)) items.push({path: null, entry: entry});
		// Asked all at once: on Windows a refused loopback connection takes about two seconds, and a stuck app three.
		var answers = new sys.thread.Deque<{index:Int, info:Dynamic, error:Dynamic}>();
		for (i in 0...items.length) probe(i, new AppClient(items[i].entry), answers);
		var outcomes = [];
		for (_ in items) {
			var answer = answers.pop(true);
			outcomes[answer.index] = answer;
		}
		var result = [];
		for (i in 0...items.length) {
			var client = new AppClient(items[i].entry), error:Dynamic = outcomes[i].error;
			if (error == null) result.push({client: client, info: outcomes[i].info});
			else if (items[i].path == null) {
				// An Android app whose entry outlived it (killed, not closed): its forward leads nowhere.
				if (Std.isOfType(error, AppError) || (error : Unreachable).refused) Android.unforward(items[i].entry);
				else result.push({client: client, info: null});
			} else if (Std.isOfType(error, Unreachable)) {
				if ((error : Unreachable).refused) Registry.prune(items[i].path);
				else result.push({client: client, info: null});
			} else if (Std.isOfType(error, AppError) && (error : AppError).status == 403) {
				// Another process took the port: this entry's app is gone.
				Registry.prune(items[i].path);
			}
		}
		return result;
	}

	static function probe(index:Int, client:AppClient, answers:sys.thread.Deque<{index:Int, info:Dynamic, error:Dynamic}>):Void {
		sys.thread.Thread.create(() -> {
			var info:Dynamic = null, error:Dynamic = null;
			try info = client.call("info", null, 3) catch (caught:Dynamic) error = caught;
			answers.add({index: index, info: info, error: error});
		});
	}

	static function commandClient(selector:Dynamic):AppClient {
		var pid = Std.string(selector);
		if (~/^[1-9][0-9]*$/.match(pid)) {
			var match:Null<AppClient> = null;
			for (item in Registry.entries()) {
				if (Std.string(item.entry.pid) != pid) continue;
				if (Registry.ended(item.path) == true) {
					Registry.prune(item.path);
					continue;
				}
				if (match != null) return resolve(selector).client;
				match = new AppClient(item.entry);
			}
			// The registered command endpoint already checks authorization and input permissions.
			// A known PID can go directly there without spawning an info probe first.
			if (match != null) return match;
		}
		return resolve(selector).client;
	}

	static function resolve(selector:Dynamic):LiveApp {
		var apps = liveApps(false);
		if (selector != null) {
			var wanted = Std.string(selector).toLowerCase();
			apps = apps.filter(app -> Std.string(app.client.entry.pid) == wanted || Std.string(app.client.entry.id).toLowerCase() == wanted
				|| Std.string(app.client.entry.name).toLowerCase().indexOf(wanted) >= 0
				|| Std.string(app.client.entry.title).toLowerCase().indexOf(wanted) >= 0);
		}
		if (apps.length == 1) {
			if (apps[0].info == null) throw 'App ${describe(apps[0].client.entry)} is not responding; its frame loop may be stuck.';
			return apps[0];
		}
		if (apps.length == 0) {
			var crash = recentCrash(selector);
			throw (selector == null ? "No Lime app with lime-agent is running." : 'No running app matches "$selector".')
				+ " Launch a build that includes the lime-agent haxelib with LIME_AGENT=1 (and LIME_AGENT_INPUT=1 to allow input)."
				+ (crash == null ? "" : ' The most recent crash: ${crash.name} (pid ${crash.pid}): ${crash.message}. Call errors for its stack.');
		}
		throw "Several apps are running; pass app as one of: " + [for (app in apps) describe(app.client.entry)].join("; ");
	}

	/** How tools name an app: a native one by its pid, a web page by its id, an Android app by its device and pid. */
	static function describe(entry:Dynamic):String {
		return switch entry.platform {
			case "html5": 'page ${entry.id} "${entry.name}"';
			case "android": 'android ${entry.device} pid ${entry.pid} "${entry.name}"';
			default: 'pid ${entry.pid} "${entry.name}"';
		}
	}

	static function recentCrash(selector:Dynamic):Dynamic {
		for (crash in Registry.crashes()) {
			var entry = crash.entry;
			if (selector == null || Std.string(entry.pid) == Std.string(selector)
				|| Std.string(entry.name).toLowerCase().indexOf(Std.string(selector).toLowerCase()) >= 0) return entry;
		}
		return null;
	}

	// Tools

	static function listApps():ToolResult {
		var lines = [];
		for (app in liveApps()) {
			var entry = app.client.entry, info = app.info;
			if (info == null) {
				lines.push('${describe(entry)}: not responding');
				continue;
			}
			var title = info.app.title != entry.name && info.app.title != null && info.app.title != "" ? ' window "${info.app.title}"' : "";
			var line = '${describe(entry)}$title: ${info.window.viewWidth}x${info.window.viewHeight} pixels, input ${info.input ? "on" : "off"}';
			if (info.sensitive) line += ", sensitive view open";
			var frameworks:Array<String> = info.frameworks;
			line += ', Lime ${info.lime}' + (frameworks.length > 0 ? ", " + frameworks.join(", ") : "");
			if (info.windows != null && info.windows > 1) line += ', ${info.windows} windows';
			if (info.lastError > 0) line += ', ${info.lastError} error(s) so far';
			if (entry.platform == "html5" && entry.url != null && entry.url != "") line += ', web page ${entry.url}';
			if (entry.platform == "android") line += ', package ${entry.packageName}';
			var commands = (info.capabilities : Array<String>).filter(c -> StringTools.startsWith(c, "command:"));
			if (commands.length > 0) line += ", app commands: " + commands.map(c -> c.substr(8)).join(", ");
			lines.push(line);
		}
		if (lines.length == 0) lines.push("No Lime app with lime-agent is running. Launch one with LIME_AGENT=1 (and LIME_AGENT_INPUT=1 to allow input); "
			+ "open a web build with ?lime-agent=1 (&lime-agent-input=1); build an Android app with -D lime-agent-autostart (-D lime-agent-input) and -debug.");
		var crashes = Registry.crashes().slice(0, 3);
		if (crashes.length > 0) {
			lines.push("Recent crashes:");
			for (crash in crashes) lines.push('  ${describe(crash.entry)} at ${Date.fromTime(crash.entry.time).toString()}: ${crash.entry.message}');
		}
		return {text: lines.join("\n")};
	}

	/** The app and the arguments that name its window, refused for an app too old to know windows rather than sent to its main window. */
	static function target(args:Dynamic):{app:LiveApp, request:Dynamic} {
		var app = resolve(args.app);
		var request:Dynamic = {};
		if (args.window != null) {
			if ((app.info.capabilities : Array<String>).indexOf("windows") < 0)
				throw 'App ${describe(app.client.entry)} runs a lime-agent older than 0.4.0, which only knows its main window. Leave window out, or rebuild the app with lime-agent 0.4.0 or later.';
			request.window = windowArgument(args.window);
		}
		return {app: app, request: request};
	}

	/** Ids are numbers on the endpoint; a client may send one as a string. */
	static function windowArgument(value:Dynamic):Dynamic {
		if (Std.isOfType(value, Int)) return value;
		var text = StringTools.trim(Std.string(value));
		return ~/^[0-9]+$/.match(text) ? Std.parseInt(text) : text;
	}

	static function listWindows(args:Dynamic):ToolResult {
		var app = resolve(args.app);
		if ((app.info.capabilities : Array<String>).indexOf("windows") < 0)
			return {text: 'App ${describe(app.client.entry)} runs a lime-agent older than 0.4.0, which only knows its main window: ${app.info.window.viewWidth}x${app.info.window.viewHeight} pixels.'};
		var windows:Array<Dynamic> = app.client.call("windows").windows;
		var lines = ['Windows of ${describe(app.client.entry)}:'];
		for (window in windows) {
			var line = '  ${window.id} "${window.title}"${window.main ? " (main)" : ""}: ${window.viewWidth}x${window.viewHeight} pixels at ${window.x},${window.y}';
			if (window.focused == true) line += ", focused";
			if (window.minimized == true) line += ", minimized";
			if (window.hidden == true) line += ", hidden";
			lines.push(line);
		}
		return {text: lines.join("\n")};
	}

	static function screenshot(args:Dynamic):ToolResult {
		var target = target(args), app = target.app;
		var body = app.client.raw("screenshot", target.request, 10);
		// The PNG is the bulk of the answer; take it out without parsing megabytes of JSON.
		var key = '"pngBase64":"';
		var start = body.indexOf(key);
		if (start < 0) throw "The app returned no image.";
		start += key.length;
		var end = body.indexOf('"', start);
		var rest = body.substr(0, start) + body.substr(end);
		var width = ~/"width":([0-9]+)/, height = ~/"height":([0-9]+)/;
		var size = width.match(rest) && height.match(rest) ? '${width.matched(1)}x${height.matched(1)} pixels' : "Screenshot";
		var window = ~/"window":([0-9]+)/;
		var from = describe(app.client.entry) + (window.match(rest) ? ', window ${window.matched(1)}' : "");
		return {image: body.substring(start, end), text: '$size from $from. Click and scroll coordinates use this grid.'};
	}

	/**
		Screenshots one after another into `folder`, paced to `fps`: a frame that comes back late starts the next one
		straight away rather than bunching the ones after it. The app writes nothing; this server writes the files.
	**/
	static function record(args:Dynamic):ToolResult {
		if (!Std.isOfType(args.folder, String) || !haxe.io.Path.isAbsolute(args.folder)) throw "folder must be an absolute path.";
		var seconds = args.seconds == null ? 5.0 : number(args.seconds, "seconds");
		if (seconds <= 0 || seconds > 120) throw "seconds must be more than 0 and at most 120.";
		var fps = args.fps == null ? 30 : Std.int(number(args.fps, "fps"));
		if (fps < 1 || fps > 60) throw "fps must be from 1 to 60.";
		var target = target(args), app = target.app;
		var folder:String = args.folder;
		sys.FileSystem.createDirectory(folder);
		var key = '"pngBase64":"';
		var times:Array<Int> = [], size = "";
		var start = Sys.time(), next = start;
		while (Sys.time() - start < seconds) {
			var wait = next - Sys.time();
			if (wait > 0) Sys.sleep(wait);
			var at = Sys.time();
			var body = app.client.raw("screenshot", target.request, 10);
			var from = body.indexOf(key);
			if (from < 0) throw "The app returned no image.";
			from += key.length;
			var to = body.indexOf('"', from);
			if (size == "") {
				var rest = body.substr(to), width = ~/"width":([0-9]+)/, height = ~/"height":([0-9]+)/;
				if (width.match(rest) && height.match(rest)) size = '${width.matched(1)}x${height.matched(1)} ';
			}
			var name = "frame-" + StringTools.lpad(Std.string(times.length), "0", 5) + ".png";
			sys.io.File.saveBytes(haxe.io.Path.join([folder, name]), haxe.crypto.Base64.decode(body.substring(from, to)));
			times.push(Math.round((at - start) * 1000));
			next = Math.max(next + 1 / fps, Sys.time());
		}
		var took = Sys.time() - start;
		sys.io.File.saveContent(haxe.io.Path.join([folder, "frames.json"]), Json.stringify({fps: fps, times: times}));
		var reached = Math.round(times.length / took * 10) / 10;
		return {
			text: 'Recorded ${times.length} ${size}frames from ${describe(app.client.entry)} into $folder in ${Math.round(took * 10) / 10} s: '
				+ '$reached frames a second, aiming for $fps. frames.json has each frame\'s time in milliseconds.'
		};
	}

	static function uiTree(args:Dynamic):ToolResult {
		var target = target(args), app = target.app, request = target.request;
		if (args.maxNodes != null) request.maxNodes = args.maxNodes;
		if (args.maxDepth != null) request.maxDepth = args.maxDepth;
		var tree = app.client.call("tree", request);
		var of = describe(app.client.entry) + (tree.window != null && args.window != null ? ', window ${tree.window}' : "");
		var lines = ['UI of $of from the ${tree.adapter} adapter, ${tree.width}x${tree.height} pixels (same grid as screenshot):'];
		function walk(nodes:Array<Dynamic>, depth:Int) {
			for (node in nodes) {
				var line = StringTools.lpad("", " ", depth * 2) + node.kind;
				if (node.name != null) line += " #" + node.name;
				if (node.label != null) line += " (" + node.label + ")";
				if (node.text != null) {
					var text:String = StringTools.replace(StringTools.replace(node.text, "\r", ""), "\n", "\\n");
					line += ' "' + (text.length > 300 ? text.substr(0, 300) + "..." : text) + '"';
				}
				line += ' [${node.x},${node.y} ${node.width}x${node.height}]';
				if (node.enabled == false) line += " disabled";
				if (node.focused == true) line += " focused";
				if (node.hidden == true) line += " hidden";
				if (node.pointer == false) line += " no-pointer";
				if (node.covered == true) line += " covered";
				if (node.at != null) line += ' click at ${node.at.x},${node.at.y}';
				lines.push(line);
				if (node.children != null) walk(node.children, depth + 1);
				if (node.more != null) lines.push(StringTools.lpad("", " ", depth * 2 + 2) + '(${node.more} more)');
			}
		}
		walk(tree.nodes, 0);
		if ((tree.nodes : Array<Dynamic>).length == 0) lines.push("(no controls)");
		if (tree.truncated) lines.push("(some objects left out; pass a larger maxNodes or maxDepth for more)");
		return {text: lines.join("\n")};
	}

	/** Down at the start, `steps` moves along the line, up at the end: one event a frame, so the app sees each. */
	static function drag(args:Dynamic):ToolResult {
		var fromX = number(args.fromX, "fromX"), fromY = number(args.fromY, "fromY"), toX = number(args.toX, "toX"), toY = number(args.toY, "toY");
		var button = args.button == null ? "left" : args.button;
		var steps = whole(args.steps, "steps", 10, 1, 100), hold = whole(args.holdMs, "holdMs", 0, 0, 10000);
		var touch = args.touch == true;
		var press:Array<Dynamic> = touch ? [{type: "touch_start", x: fromX, y: fromY}]
			: [{type: "mouse_move", x: fromX, y: fromY}, {type: "mouse_down", x: fromX, y: fromY, button: button}];
		var moves:Array<Dynamic> = [for (i in 1...steps + 1) {type: touch ? "touch_move" : "mouse_move", x: fromX + (toX - fromX) * i / steps, y: fromY + (toY - fromY) * i / steps}];
		moves.push(touch ? {type: "touch_end", x: toX, y: toY} : {type: "mouse_up", x: toX, y: toY, button: button});
		var done = touch ? 'Dragged a finger from $fromX,$fromY to $toX,$toY in $steps moves.' : 'Dragged $button from $fromX,$fromY to $toX,$toY in $steps moves.';
		if (hold == 0) return input(args, press.concat(moves), done);
		// Held across two batches: the app sees the press, then nothing for holdMs, then the moves.
		var target = target(args), app = target.app, request = target.request;
		request.events = press;
		app.client.call("input", request, 15);
		Sys.sleep(hold / 1000);
		request.events = moves;
		app.client.call("input", request, 15);
		return {text: done};
	}

	static function input(args:Dynamic, events:Array<Dynamic>, done:String):ToolResult {
		var target = target(args), request = target.request;
		request.events = events;
		var result = target.app.client.call("input", request, 15);
		var text = args.window == null ? done : done.substr(0, done.length - 1) + ' in window ${windowArgument(args.window)}.';
		return {text: result.windowClosed == true ? text + " The window closed afterwards." : text};
	}

	static function logs(args:Dynamic):ToolResult {
		var app = resolve(args.app);
		var request:Dynamic = {};
		if (args.since != null) request.since = args.since;
		if (args.limit != null) request.limit = args.limit;
		if (args.minLevel != null) request.minLevel = args.minLevel;
		var result = app.client.call("logs", request);
		var lines = [for (entry in (result.entries : Array<Dynamic>))
			'#${entry.seq} [${entry.level}] ${entry.message}' + (entry.source == null ? "" : ' (${entry.source})')];
		if (lines.length == 0) lines.push("No log lines.");
		if (result.dropped > 0) lines.unshift('(${result.dropped} older lines were dropped from the ring)');
		lines.push('next: ${result.next}');
		return {text: lines.join("\n")};
	}

	static function errors(args:Dynamic):ToolResult {
		var app = try resolve(args.app) catch (error:Dynamic) {
			var crash = recentCrash(args.app);
			if (crash == null) throw error;
			return {text: 'The app is not running. Its crash record:\n' + formatError({seq: 0, fatal: true, message: crash.message, stack: crash.stack})
				+ "\nLast log lines:\n" + (crash.logs : Array<String>).join("\n")};
		};
		var result = app.client.call("errors", args.since == null ? {} : {since: args.since});
		var lines = [for (entry in (result.entries : Array<Dynamic>)) formatError(entry)];
		if (lines.length == 0) lines.push("No errors.");
		lines.push('next: ${result.next}');
		return {text: lines.join("\n")};
	}

	static function formatError(entry:Dynamic):String {
		var stack:Array<String> = entry.stack;
		return '#${entry.seq}${entry.fatal ? " fatal" : ""}: ${entry.message}' + (stack.length == 0 ? "" : "\n" + stack.map(f -> "    at " + f).join("\n"));
	}

	static function waitIdle(args:Dynamic):ToolResult {
		var target = target(args), app = target.app, request = target.request;
		if (args.timeoutMs != null) request.timeoutMs = args.timeoutMs;
		if (args.quietFrames != null) request.quietFrames = args.quietFrames;
		var timeout:Int = args.timeoutMs == null ? 5000 : args.timeoutMs;
		var result = app.client.call("wait_idle", request, timeout / 1000 + 5);
		var closed = result.windowClosed == true ? ' Window ${result.window} has closed.' : "";
		return result.idle ? {text: 'Idle after ${result.waitedMs} ms.$closed'} : {text: 'Not idle after ${result.waitedMs} ms (${result.reason}).$closed', isError: true};
	}

	static function audio(args:Dynamic):ToolResult {
		var app = resolve(args.app);
		if ((app.info.capabilities : Array<String>).indexOf("audio") < 0)
			throw 'App ${describe(app.client.entry)} runs a lime-agent older than 0.5.0, which cannot inspect audio. Rebuild it with lime-agent 0.5.0 or later.';
		var request:Dynamic = {};
		if (args.windowMs != null) request.windowMs = args.windowMs;
		if (args.durationMs != null) request.durationMs = args.durationMs;
		if (args.rateHz != null) request.rateHz = args.rateHz;
		var duration:Int = args.durationMs == null ? 0 : args.durationMs;
		var result = app.client.call("audio", request, duration / 1000 + 10);
		var voices:Array<Dynamic> = result.voices;
		var sampled = result.samples != null;
		var lines = [];
		if (sampled) {
			var total = result.total;
			lines.push('Audio of ${describe(app.client.entry)} over ${result.durationMs} ms, ${result.samples} readings of ${result.windowMs} ms each. '
				+ 'Mixed: ${overall(total)}.');
		} else {
			var total = result.total;
			lines.push('Audio of ${describe(app.client.entry)}: ${voices.length} ${voices.length == 1 ? "sound" : "sounds"}, ${total.playing} playing. '
				+ 'Mixed level over the last ${result.windowMs} ms: ${level(total)}' + (total.unmeasured > 0 ? ', not counting ${total.unmeasured} that could not be measured.' : "."));
		}
		for (voice in voices) {
			var line = '  #${voice.id} ${voice.group != null ? voice.group : voice.kind}';
			if (voice.name != null) line += ' "${voice.name}"';
			line += voice.ended == true ? " ended" : voice.playing ? " playing" : voice.paused ? " paused" : " stopped";
			// A web page doesn't always know how long a sound is.
			if (voice.positionMs != null) line += ' at ${seconds(voice.positionMs)}' + (voice.lengthMs == null ? "" : ' of ${seconds(voice.lengthMs)}');
			if (voice.loops != 0) line += voice.loops < 0 ? ", looping" : ', ${voice.loops} more loops';
			line += ', gain ${fixed(voice.gain)}';
			if (voice.volume != null) line += ' (volume ${fixed(voice.volume)})';
			if (voice.pitch != 1) line += ', pitch ${fixed(voice.pitch)}';
			line += ": " + (sampled ? overall(voice.over) : voice.level == null ? 'level unknown (${voice.unmeasured})' : level(voice.level));
			lines.push(line);
		}
		if (voices.length == 0) lines.push("  Nothing is playing or paused.");
		if (sampled) {
			var series:Array<Float> = result.total.rms;
			lines.push("Mixed RMS over time (dBFS): " + [for (value in series) value < 0.000001 ? "-inf" : Std.string(Math.round(20 * Math.log(value) / Math.log(10)))].join(" "));
		}
		return {text: lines.join("\n")};
	}

	static function level(level:Dynamic):String {
		return level.rmsDb == null ? "silent" : '${level.rmsDb} dBFS RMS, peak ${level.peakDb} dBFS';
	}

	/** A sampled summary: the share of silent readings tells "silent" from "playing but quiet". */
	static function overall(over:Dynamic):String {
		if (over.readings == 0) return "level unknown (no decoded samples)";
		var silent = Math.round(over.silent * 100);
		if (silent == 100) return 'silent in all ${over.readings} readings';
		return 'mean ${decibels(over.meanRms)}, loudest ${decibels(over.maxRms)} dBFS RMS, peak ${decibels(over.maxPeak)} dBFS'
			+ (silent > 0 ? ', silent in $silent% of ${over.readings} readings' : "");
	}

	static function decibels(value:Float):String {
		return value < 0.000001 ? "-inf" : Std.string(Math.round(20 * Math.log(value) / Math.log(10) * 10) / 10);
	}

	static function seconds(ms:Dynamic):String {
		return Std.string(Math.round(ms / 100) / 10) + " s";
	}

	static function fixed(value:Float):String {
		return Std.string(Math.round(value * 100) / 100);
	}

	static function explain(error:AppError):String {
		return switch error.code {
			case "input_disabled": "Input is off for this app. Relaunch it with LIME_AGENT_INPUT=1 to allow input.";
			case "sensitive": "The app is showing something sensitive, such as a password or key entry. Screenshots, the UI tree and input are blocked until it closes.";
			case "unauthorized": "The app refused the registry token; it may have restarted. Call list_apps.";
			default: error.message;
		}
	}

	static function whole(value:Dynamic, name:String, fallback:Int, min:Int, max:Int):Int {
		if (value == null) return fallback;
		if (!Std.isOfType(value, Int) || value < min || value > max) throw '$name must be a whole number from $min to $max.';
		return value;
	}

	static function number(value:Dynamic, name:String):Float {
		if (!Std.isOfType(value, Float) && !Std.isOfType(value, Int)) throw '$name must be a number.';
		return value;
	}
}
