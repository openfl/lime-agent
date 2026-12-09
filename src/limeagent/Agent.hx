package limeagent;

#if lime_agent_active
import haxe.CallStack;
import haxe.Json;
import haxe.crypto.Base64;
import lime.app.Application;
import lime.graphics.Image;
import lime.graphics.ImageFileFormat;
import lime.graphics.RenderContext;
import lime.ui.MouseWheelMode;
import lime.ui.Window;
import limeagent.Adapter;
#if js
import limeagent.net.WebLink;
#else
import limeagent.net.Endpoint;
#end
import limeagent.net.Request;

typedef LogEntry = {seq:Int, time:Float, level:String, message:String, ?source:String};
typedef ErrorEntry = {seq:Int, time:Float, message:String, stack:Array<String>, fatal:Bool};

private class AgentError {
	public var status:Int;
	public var code:String;
	public var message:String;

	public function new(status:Int, code:String, message:String) {
		this.status = status;
		this.code = code;
		this.message = message;
	}
}

/**
	The in-app side of lime-agent: a loopback endpoint (HTTP and WebSocket) pumped from `Application.onUpdate`.
	Attached by the init macro when the first Application is constructed; does nothing unless `LIME_AGENT=1`.
**/
@:access(limeagent.LimeAgent)
class Agent {
	public static inline var PROTOCOL = 1;
	static inline var PREFIX = "/lime-agent/v1/";
	static var LEVELS = ["verbose", "debug", "trace", "info", "warn", "error"];
	static var EVENTS = ["mouse_move", "mouse_down", "mouse_up", "wheel", "key_down", "key_up", "text", "touch_start", "touch_move", "touch_end"];
	static inline var CLOSED = "window_closed";

	public static var logs(default, null) = new Journal<LogEntry>(1000);
	public static var errors(default, null) = new Journal<ErrorEntry>(100);

	static var app:Application;
	static var window:Window;
	static var server:#if js WebLink #else Endpoint #end;
	static var token:String;
	static var id:String;
	static var input = false;
	static var failed = false;
	static var crashed = false;
	static var frame = 0;
	static var registryPath:Null<String>;
	static var adapters:Array<Adapter> = [];
	static var captures:Array<{request:Request, deadline:Float, window:Window}> = [];
	static var inputs:Array<{request:Request, events:Array<Dynamic>, next:Int, settle:Int, window:Window}> = [];
	/**
		Sends queued input at the start of each frame. Lime runs timers before it dispatches `onUpdate`, which is where a
		real mouse or key event arrives too: outside any Lime event dispatch. Sent from inside `onUpdate`, input reached
		apps in the middle of that dispatch, where a run-once `onUpdate` listener the app added while handling it was
		dropped without being called.
	**/
	static var inputTimer:Null<haxe.Timer>;
	static var inputInterval:Null<Int>;
	/** The frame the last input event went out in. */
	static var sentFrame = -1;
	static var waiters:Array<{request:Request, deadline:Float, quiet:Int, idleFrom:Int, started:Float, window:Null<Window>, closed:Null<Dynamic>}> = [];
	/** Every window the app has opened, by id, with its last known title, so a closed one is named as closed. */
	static var seen = new Map<Int, String>();
	/** The window that last had keyboard focus, from Lime's focus events; null when none has or it is not known. */
	static var focused:Null<Int> = null;
	static var lastErrorValue:Dynamic;
	static var lastError:Null<ErrorEntry>;

	public static function attach(application:Application):Void {
		if (app != null || !requested()) return;
		app = application;
		var previous = haxe.Log.trace;
		haxe.Log.trace = (value:Dynamic, ?infos:haxe.PosInfos) -> {
			var text = Std.string(value);
			if (infos != null && infos.customParams != null) text += ", " + infos.customParams.map(Std.string).join(", ");
			log("trace", text, infos == null ? null : infos.fileName + ":" + infos.lineNumber);
			previous(value, infos);
		};
		// Lime passes the frame time as an Int, some forks (FunkinCrew's) as a Float; the agent needs neither
		application.onUpdate.add(_ -> update(), false, -100000);
		application.onExit.add(_ -> stop(), false, -100000);
		application.onCreateWindow.add(hook);
	}

	/** Every window, the main one and any the app opens later: capture at the end of its render, and follow its focus. */
	static function hook(target:Window):Void {
		if (target == null || seen.exists(target.id)) return;
		seen.set(target.id, target.title);
		target.onRender.add(_ -> render(target), false, -1000000);
		target.onFocusIn.add(() -> focused = target.id);
		target.onFocusOut.add(() -> if (focused == target.id) focused = null);
	}

	public static function serving():Bool {
		return server != null;
	}

	/** True from the moment the agent attaches to a launch that asked for it, before the endpoint is up. */
	static function watching():Bool {
		return app != null && !failed;
	}

	static function requested():Bool {
		#if lime_agent_autostart
		return true;
		#else
		return env("LIME_AGENT") == "1";
		#end
	}

	/**
		A launch setting: the environment on native builds; on the web, which has none, the page's query string, where
		`LIME_AGENT_INPUT` is `lime-agent-input`.
	**/
	static function env(name:String):Null<String> {
		#if js
		var search = js.Browser.location == null ? null : js.Browser.location.search;
		if (search == null || search == "") return null;
		var wanted = StringTools.replace(name.toLowerCase(), "_", "-");
		for (pair in search.substr(1).split("&")) {
			var at = pair.indexOf("=");
			var key = StringTools.urlDecode(at < 0 ? pair : pair.substr(0, at));
			if (key == wanted) return at < 0 ? "" : StringTools.urlDecode(pair.substr(at + 1));
		}
		return null;
		#else
		return Sys.getEnv(name);
		#end
	}

	/** Seconds on a steady clock, for deadlines and intervals. */
	public static inline function now():Float {
		return haxe.Timer.stamp();
	}

	/** A line for the developer: the console, or the browser's console on the web. */
	public static function announce(line:String):Void {
		#if js
		js.Browser.console.log("[" + line + "]");
		#else
		Sys.println("[" + line + "]");
		#end
	}

	static function start(target:Window):Void {
		window = target;
		input = #if lime_agent_input true #else env("LIME_AGENT_INPUT") == "1" #end;
		adapters = LimeAgent.adapters.concat(builtInAdapters());
		#if js
		server = new WebLink(relayPort(), {
			op: "hello", protocol: PROTOCOL, app: {name: appName(), title: window.title, capabilities: capabilities(), lime: limeVersion(),
				frameworks: frameworks(), url: js.Browser.location.href}
		}, handle);
		watchPage();
		#else
		startEndpoint();
		#end
		for (adapter in adapters) try adapter.install() catch (error:Dynamic) log("warn", 'lime-agent: ${adapter.name} hooks failed: $error');
		for (open in openWindows()) hook(open);
		#if js
		// The browser's own timer, as the page side runs no CrossByte: with crossbyte on the class path, haxe.Timer is
		// CrossByte's, which on the web waits for a CrossByte runtime that a page never starts.
		inputInterval = js.Browser.window.setInterval(() -> if (server != null) pumpInput(), 0);
		#else
		inputTimer = new haxe.Timer(0);
		// Not caught: an exception the app throws while handling input is the app's own uncaught error.
		inputTimer.run = () -> if (server != null) pumpInput();
		#end
		#if js
		var line = 'lime-agent dialing the relay on 127.0.0.1:${server.port}, input ${input ? "on" : "off"}';
		log("info", line);
		announce(line);
		#end
	}

	#if js
	/** The relay's port: `-D lime-agent-relay-port`, else `lime-agent-relay` in the query, else the default. */
	static function relayPort():Int {
		var fixed = haxe.macro.Compiler.getDefine("lime_agent_relay_port");
		var text = fixed != null && fixed != "1" ? fixed : env("LIME_AGENT_RELAY");
		if (text == null || text == "") return WebLink.DEFAULT_PORT;
		var port = Std.parseInt(text);
		if (port == null || port < 1024 || port > 65535) throw "The relay port must be between 1024 and 65535.";
		return port;
	}

	/** Errors the page's frame loop throws reach the browser, not `Application.exec`: listed, not fatal, as the page lives on. */
	static function watchPage():Void {
		js.Browser.window.addEventListener("error", (event:js.html.ErrorEvent) -> {
			var error:Dynamic = event.error != null ? event.error : event.message;
			if (error == lastErrorValue) return;
			var stack = event.error != null && Std.isOfType(event.error.stack, String) ? (event.error.stack : String).split("\n").slice(1).map(StringTools.trim) : [];
			recordError(error, null, false, Std.isOfType(error, String) ? error : describe(error));
			if (lastError != null && lastError.stack.length == 0) lastError.stack = stack;
		});
		js.Browser.window.addEventListener("unhandledrejection", (event:Dynamic) -> recordError(event.reason, null, false, "Unhandled rejection: " + describe(event.reason)));
	}
	#else
	static function startEndpoint():Void {
		var envToken = env("LIME_AGENT_TOKEN");
		if (envToken == "") envToken = null;
		if (envToken != null && envToken.length < 24) throw "LIME_AGENT_TOKEN must be at least 24 characters.";
		token = envToken != null ? envToken : randomHex(32);
		server = new Endpoint(envPort("LIME_AGENT_PORT", haxe.macro.Compiler.getDefine("lime_agent_port")),
			envPort("LIME_AGENT_WS_PORT", haxe.macro.Compiler.getDefine("lime_agent_ws_port")), token, PREFIX, handle);
		var pid = Native.pid();
		id = pid > 0 ? Std.string(pid) : randomHex(8);
		registryPath = try Registry.publish(id, {
			protocol: PROTOCOL, pid: pid, name: appName(), title: window.title, port: server.port, wsPort: server.webSocketPort, token: token,
			started: Date.now().getTime(), capabilities: capabilities(), lime: limeVersion(), frameworks: frameworks(), exe: Sys.programPath()
		}) catch (error:Dynamic) {
			log("warn", 'lime-agent: registry not written: $error');
			null;
		};
		var line = 'lime-agent listening on 127.0.0.1:${server.port} (WebSocket ${server.webSocketPort}), input ${input ? "on" : "off"}'
			+ (registryPath == null ? "; not registered because the registry directory is not private" : "");
		log("info", line);
		announce(line);
	}

	/** A fixed port from the environment, else from a compile-time define, or 0 for a free one. */
	static function envPort(name:String, fixed:Null<String>):Int {
		var text = env(name);
		if ((text == null || text == "") && fixed != "1") text = fixed;
		if (text == null || text == "") return 0;
		var port = Std.parseInt(text);
		if (port == null || port < 1024 || port > 65535) throw '$name must be between 1024 and 65535.';
		return port;
	}

	static function randomHex(length:Int):String {
		var bytes:haxe.io.Bytes = crossbyte.crypto.SecureRandom.getSecureRandomBytes(length);
		return bytes.toHex();
	}
	#end

	static function builtInAdapters():Array<Adapter> {
		var list:Array<Adapter> = [];
		#if graphaxe
		list.push(new limeagent.adapters.GraphaxeAdapter());
		#end
		#if feathersui
		list.push(new limeagent.adapters.FeathersAdapter());
		#elseif openfl
		list.push(new limeagent.adapters.OpenFLAdapter());
		#end
		return list;
	}

	static function stop():Void {
		#if !js
		Registry.remove(registryPath);
		Registry.release();
		#end
		registryPath = null;
		if (inputTimer != null) inputTimer.stop();
		inputTimer = null;
		#if js
		if (inputInterval != null) js.Browser.window.clearInterval(inputInterval);
		inputInterval = null;
		#end
		if (server != null) try server.close() catch (_:Dynamic) {}
		server = null;
		failed = true;
	}

	static function update():Void {
		if (failed) return;
		if (server == null) {
			if (app.window == null) return;
			try start(app.window) catch (error:Dynamic) {
				failed = true;
				log("error", 'lime-agent not started: $error');
				announce('lime-agent not started: $error');
			}
			return;
		}
		frame++;
		server.pump();
		pumpWaiters();
		pumpCaptures();
		Audio.pump();
	}

	// Requests

	/** Called by the endpoint once a request has passed its checks (host, origin, token) and its arguments parsed. */
	static function handle(request:Request):Void {
		try {
			dispatch(request.op, request.args, request);
		} catch (error:AgentError) {
			fail(request, error);
		} catch (error:Dynamic) {
			fail(request, new AgentError(400, "bad_request", Std.string(error)));
		}
	}

	static function dispatch(op:String, args:Dynamic, request:Request):Void {
		switch op {
			case "info":
				ok(request, info());
			case "windows":
				ok(request, {windows: [for (open in openWindows()) describeWindow(open)]});
			case "screenshot":
				var target = targetWindow(args.window);
				requireView(target);
				var image = immediateCapture(target);
				if (image != null) ok(request, encode(image, target));
				else {
					captures.push({request: request, deadline: now() + 3, window: target});
					requestRender(target);
				}
			case "tree":
				var target = targetWindow(args.window);
				requireView(target);
				ok(request, tree(target, integer(args.maxNodes, 400, 1, 5000), args.includeHidden == true, integer(args.maxDepth, 30, 1, 200)));
			case "input":
				requireInput();
				var target = targetWindow(args.window);
				requireView(target);
				inputs.push({request: request, events: parseEvents(args.events, target), next: 0, settle: -1, window: target});
			case "logs":
				var minimum = args.minLevel == null ? 0 : LEVELS.indexOf(args.minLevel);
				if (minimum < 0) throw 'minLevel must be one of ${LEVELS.join(", ")}.';
				ok(request, logs.since(integer(args.since, 0, 0, null), integer(args.limit, 100, 1, 1000), entry -> LEVELS.indexOf(entry.level) >= minimum));
			case "errors":
				ok(request, errors.since(integer(args.since, 0, 0, null), integer(args.limit, 20, 1, 100)));
			case "wait_idle":
				var timeout = integer(args.timeoutMs, 5000, 0, 30000);
				// A window that closed is no reason to refuse: closing is often what the input before was for.
				var closed:Null<Dynamic> = null;
				var target = args.window == null ? null : try targetWindow(args.window) catch (error:AgentError) {
					if (error.code != CLOSED) throw error;
					closed = args.window;
					null;
				};
				waiters.push({request: request, deadline: now() + timeout / 1000, quiet: integer(args.quietFrames, 3, 1, 600), idleFrom: -1, started: now(),
					window: target, closed: closed});
			case "audio":
				if (isSensitive()) throw new AgentError(423, "sensitive", "The app is showing something sensitive; inspection and input are blocked.");
				var windowMs = integer(args.windowMs, 200, 20, 1000), duration = integer(args.durationMs, 0, 0, 10000);
				if (duration == 0) ok(request, Audio.snapshot(windowMs));
				else Audio.sample(request, windowMs, duration, integer(args.rateHz, 20, 1, 60));
			case "command":
				requireInput();
				requireView(app.window);
				var run = LimeAgent.commands.get(Std.string(args.name));
				if (run == null) throw new AgentError(404, "unknown_op", 'This app has no command "${args.name}".');
				ok(request, {result: run(args.args)});
			default:
				throw new AgentError(404, "unknown_op", 'Unknown op "$op". Check capabilities in info.');
		}
	}

	static function info():Dynamic {
		var sensitive = isSensitive();
		var view = viewSize(window);
		var result:Dynamic = {
			protocol: {version: PROTOCOL, min: PROTOCOL},
			app: {name: appName(), version: app.meta.get("version"), pid: Native.pid(), title: window.title},
			lime: limeVersion(),
			frameworks: frameworks(),
			capabilities: capabilities(),
			window: {id: window.id, width: window.width, height: window.height, scale: window.scale, viewWidth: view.width, viewHeight: view.height},
			windows: openWindows().length,
			frame: frame,
			sensitive: sensitive,
			busy: isBusy(),
			input: input,
			lastLog: logs.last,
			lastError: errors.last
		};
		if (!sensitive && LimeAgent.infos.length > 0) {
			var extra = {};
			for (item in LimeAgent.infos) Reflect.setField(extra, item.name, try item.read() catch (error:Dynamic) 'error: $error');
			result.extra = extra;
		}
		return result;
	}

	static function capabilities():Array<String> {
		var list = ["info", "windows", "screenshot", "logs", "errors", "wait_idle", "audio"];
		if (adapters.length > 0) list.push("tree");
		if (input) {
			list.push("input");
			for (name in LimeAgent.commands.keys()) list.push("command:" + name);
		}
		return list;
	}

	static function requireView(target:Null<Window>):Void {
		if (target == null || app.window == null) throw new AgentError(503, "unavailable", "The app has no window.");
		if (isSensitive()) throw new AgentError(423, "sensitive", "The app is showing something sensitive; inspection and input are blocked.");
	}

	static function requireInput():Void {
		if (!input) throw new AgentError(403, "input_disabled", "Input was not enabled for this launch (LIME_AGENT_INPUT=1).");
	}

	static function isSensitive():Bool {
		return try LimeAgent.sensitive() catch (_:Dynamic) true;
	}

	static function isBusy():Bool {
		return try LimeAgent.busy() catch (_:Dynamic) false;
	}

	// Windows

	static function openWindows():Array<Window> {
		return [for (open in app.windows) if (open != null) open];
	}

	static function isOpen(target:Window):Bool {
		return app.windows.indexOf(target) >= 0;
	}

	static function describeWindow(target:Window):Dynamic {
		seen.set(target.id, target.title);
		var view = viewSize(target);
		var result:Dynamic = {id: target.id, title: target.title, main: target == app.window, x: target.x, y: target.y, width: target.width,
			height: target.height, scale: target.scale, viewWidth: view.width, viewHeight: view.height};
		if (focused != null) result.focused = focused == target.id;
		if (target.hidden) result.hidden = true;
		if (target.minimized) result.minimized = true;
		return result;
	}

	/** The window a request names, by id or title; the main window when it names none. */
	static function targetWindow(selector:Dynamic):Window {
		if (app.window == null) throw new AgentError(503, "unavailable", "The app has no window.");
		if (selector == null) return app.window;
		var open = openWindows();
		if (Std.isOfType(selector, Int)) {
			var id:Int = selector;
			for (candidate in open) if (candidate.id == id) return candidate;
			if (seen.exists(id)) throw closed('Window $id ("${seen.get(id)}") has closed.');
			throw missing('No window $id.');
		}
		if (!Std.isOfType(selector, String)) throw "window must be a window id or a title.";
		var wanted:String = selector, lower = (selector : String).toLowerCase();
		var matches = open.filter(candidate -> candidate.title == wanted);
		if (matches.length == 0) matches = open.filter(candidate -> candidate.title != null && candidate.title.toLowerCase().indexOf(lower) >= 0);
		if (matches.length == 1) return matches[0];
		if (matches.length > 1) throw 'Several windows match "$wanted": ${[for (match in matches) '${match.id} "${match.title}"'].join(", ")}. Pass its id.';
		for (id => title in seen) if (title == wanted) throw closed('Window $id ("$title") has closed.');
		throw missing('No window titled "$wanted".');
	}

	static function closed(message:String):AgentError {
		return new AgentError(410, CLOSED, message + " Open windows: " + listing() + ".");
	}

	static function missing(message:String):AgentError {
		return new AgentError(404, "window_not_found", message + " Open windows: " + listing() + ".");
	}

	static function listing():String {
		return [for (open in openWindows()) '${open.id} "${open.title}"${open == app.window ? " (main)" : ""}'].join(", ");
	}

	// View and screenshots

	/** The adapters that can describe `target`, each told which window it is now about. */
	static function activeAdapters(target:Window):Array<Adapter> {
		var result = [];
		for (adapter in adapters) {
			adapter.window = target;
			if (try adapter.handles(target) && adapter.active() catch (_:Dynamic) false) result.push(adapter);
		}
		return result;
	}

	/** The coordinate space of screenshots, trees and input in `target`. */
	static function viewSize(target:Window):{width:Int, height:Int} {
		for (adapter in activeAdapters(target)) {
			var size = adapter.viewSize();
			if (size != null && size.width > 0 && size.height > 0) return size;
		}
		return {width: Math.round(target.width * target.scale), height: Math.round(target.height * target.scale)};
	}

	static function immediateCapture(target:Window):Null<Image> {
		if (LimeAgent.capture != null) return LimeAgent.capture(target);
		for (adapter in activeAdapters(target)) {
			var image = adapter.capture();
			if (image != null) return image;
		}
		return null;
	}

	static function requestRender(target:Window):Void {
		for (adapter in activeAdapters(target)) try adapter.requestRender() catch (_:Dynamic) {}
	}

	/** Lowest priority on each window's `onRender`: the frame is drawn and not yet presented. */
	static function render(target:Window):Void {
		if (captures.length == 0) return;
		var pending = captures.filter(item -> item.window == target);
		if (pending.length == 0) return;
		captures = captures.filter(item -> item.window != target);
		var result:Dynamic = null, failure:AgentError = null;
		try {
			requireView(target);
			var image = readFramebuffer(target);
			if (image == null) throw new AgentError(503, "unavailable", "This window's renderer cannot be read back; set LimeAgent.capture.");
			drawOverlays(target, image);
			result = encode(image, target);
		} catch (error:AgentError) {
			failure = error;
		} catch (error:Dynamic) {
			failure = new AgentError(500, "internal", Std.string(error));
		}
		for (item in pending) failure != null ? fail(item.request, failure) : ok(item.request, result);
	}

	/** The app's native views over `target` (`LimeAgent.addOverlay`), drawn onto its framebuffer's image. */
	@:access(limeagent.LimeAgent)
	static function drawOverlays(target:Window, image:Image):Void {
		for (read in LimeAgent.overlays) {
			var views = try read(target) catch (error:Dynamic) {
				recordError('An overlay for window ${target.id} failed: $error', CallStack.exceptionStack(), false);
				null;
			}
			if (views == null) continue;
			for (view in views) {
				if (view == null || view.image == null) continue;
				image.copyPixels(view.image, new lime.math.Rectangle(0, 0, view.image.width, view.image.height), new lime.math.Vector2(view.x, view.y));
			}
		}
	}

	static function readFramebuffer(target:Window):Null<Image> {
		var image:Image;
		switch target.context.type {
			case OPENGL, OPENGLES, WEBGL:
				// The app may have left an offscreen framebuffer bound; read the window's own.
				var gl = target.context.webgl;
				var bound = gl.getParameter(gl.FRAMEBUFFER_BINDING);
				gl.bindFramebuffer(gl.FRAMEBUFFER, null);
				image = target.readPixels();
				gl.bindFramebuffer(gl.FRAMEBUFFER, bound);
			default:
				image = target.readPixels();
		}
		if (image == null) return null;
		// Framebuffer alpha is whatever the last clear left; the window itself is opaque.
		// `data`, not `buffer.data`: a web capture is a canvas until its pixels are asked for.
		var data = image.data;
		var i = 3;
		while (i < data.length) {
			data[i] = 255;
			i += 4;
		}
		return image;
	}

	static function pumpCaptures():Void {
		if (captures.length == 0) return;
		var now = now();
		for (item in captures.copy()) {
			if (!isOpen(item.window)) {
				captures.remove(item);
				fail(item.request, closed('Window ${item.window.id} ("${seen.get(item.window.id)}") closed before its screenshot.'));
			} else if (now > item.deadline) {
				captures.remove(item);
				fail(item.request, new AgentError(503, "unavailable", "The app did not render a frame within 3 seconds."));
			} else requestRender(item.window);
		}
	}

	static function encode(image:Image, target:Window):Dynamic {
		var view = viewSize(target);
		if (image.width != view.width || image.height != view.height) image.resize(view.width, view.height);
		var png = image.encode(ImageFileFormat.PNG);
		if (png == null) throw new AgentError(500, "internal", "PNG encoding failed.");
		return {pngBase64: Base64.encode(png), width: image.width, height: image.height, window: target.id};
	}

	static function tree(target:Window, maxNodes:Int, includeHidden:Bool, maxDepth:Int):Dynamic {
		var options = new TreeOptions(maxNodes, includeHidden, maxDepth);
		for (adapter in activeAdapters(target)) {
			var nodes = adapter.tree(options);
			if (nodes != null) {
				var view = viewSize(target);
				return {adapter: adapter.name, window: target.id, width: view.width, height: view.height, truncated: options.truncated, nodes: nodes};
			}
		}
		if (target != app.window) throw new AgentError(501, "unsupported", 'No UI tree adapter describes window ${target.id} ("${target.title}").');
		throw new AgentError(501, "unsupported", "No UI tree adapter is active. Plain Lime apps can add one with LimeAgent.addAdapter.");
	}

	// Input

	static function parseEvents(list:Dynamic, target:Window):Array<Dynamic> {
		if (!Std.isOfType(list, Array)) throw "events must be an array.";
		var events:Array<Dynamic> = list;
		if (events.length == 0 || events.length > 200) throw "Send between 1 and 200 events.";
		var view = viewSize(target);
		var result:Array<Dynamic> = [];
		for (event in events) {
			var type = Std.string(event.type);
			if (EVENTS.indexOf(type) < 0) throw 'Event type must be one of ${EVENTS.join(", ")}.';
			switch type {
				case "mouse_move", "mouse_down", "mouse_up":
					var x = number(event.x), y = number(event.y);
					if (x < 0 || y < 0 || x >= view.width || y >= view.height) throw 'Point $x,$y is outside the ${view.width}x${view.height} view.';
					var button = switch event.button {
						case null, "left": 0;
						case "middle": 1;
						case "right": 2;
						default: throw "button must be left, middle or right.";
					};
					result.push({type: type, x: x, y: y, button: button});
				case "wheel":
					if (event.x != null || event.y != null) result.push(parseEvents([{type: "mouse_move", x: event.x, y: event.y}], target)[0]);
					var dx = event.dx == null ? 0.0 : number(event.dx), dy = event.dy == null ? 0.0 : number(event.dy);
					if (Math.abs(dx) > 100 || Math.abs(dy) > 100) throw "Wheel steps must be at most 100.";
					result.push({type: type, dx: dx, dy: dy});
				case "key_down", "key_up":
					result.push({type: type, code: Keys.code(event.key), modifiers: Keys.modifiers(event.modifiers)});
				case "touch_start", "touch_move", "touch_end":
					var x = number(event.x), y = number(event.y);
					if (x < 0 || y < 0 || x >= view.width || y >= view.height) throw 'Point $x,$y is outside the ${view.width}x${view.height} view.';
					var finger = event.id == null ? 0 : event.id;
					if (!Std.isOfType(finger, Int) || finger < 0 || finger > 9) throw "A touch id must be a whole number from 0 to 9.";
					result.push({type: type, x: x, y: y, id: finger});
				case "text":
					if (!Std.isOfType(event.text, String) || (event.text : String).length > 16000) throw "text must be a string of at most 16000 characters.";
					result.push({type: type, text: event.text});
			}
		}
		return result;
	}

	/** One event per frame, so an app that polls input each frame sees a press and a release separately. */
	static function pumpInput():Void {
		if (inputs.length == 0) return;
		var batch = inputs[0];
		if (!batch.request.waiting()) {
			inputs.shift();
			return;
		}
		if (!isOpen(batch.window)) {
			inputs.shift();
			// Every event went out and the window closed: often what the input was for, like OK in a dialog.
			if (batch.next >= batch.events.length) ok(batch.request, {frame: frame, window: batch.window.id, windowClosed: true});
			else fail(batch.request, closed('Window ${batch.window.id} ("${seen.get(batch.window.id)}") closed; ${batch.next} of ${batch.events.length} events were sent.'));
			return;
		}
		if (batch.next < batch.events.length) {
			if (isSensitive()) {
				inputs.shift();
				fail(batch.request, new AgentError(423, "sensitive", "The app became sensitive; the remaining input was not sent."));
				return;
			}
			// One event a frame. Lime's own timers run once a frame; the browser's run several times between two.
			if (frame == sentFrame) return;
			sentFrame = frame;
			var event = batch.events[batch.next++];
			if (batch.next == batch.events.length) batch.settle = frame + 2;
			send(event, batch.window);
			return;
		}
		if (frame >= batch.settle) {
			inputs.shift();
			ok(batch.request, {frame: frame, window: batch.window.id});
		}
	}

	/** Through `target`'s own signals, as Lime delivers that window's real mouse and keyboard. */
	static function send(event:Dynamic, target:Window):Void {
		var window = target;
		switch (event.type : String) {
			case "mouse_move", "mouse_down", "mouse_up":
				var point = inputPosition(target, event.x, event.y);
				switch (event.type : String) {
					case "mouse_move": window.onMouseMove.dispatch(point.x, point.y);
					case "mouse_down": window.onMouseDown.dispatch(point.x, point.y, event.button);
					case "mouse_up": window.onMouseUp.dispatch(point.x, point.y, event.button);
				}
			// Agents scroll down with a positive dy; Lime, like SDL, scrolls up with one.
			case "wheel": window.onMouseWheel.dispatch(event.dx, -event.dy, MouseWheelMode.LINES);
			case "key_down":
				window.onKeyDown.dispatch(event.code, event.modifiers);
				sendPrecise(window, "onKeyDownPrecise", event.code, event.modifiers);
			case "key_up":
				window.onKeyUp.dispatch(event.code, event.modifiers);
				sendPrecise(window, "onKeyUpPrecise", event.code, event.modifiers);
			case "text": window.onTextInput.dispatch(event.text);
			case "touch_start", "touch_move", "touch_end": sendTouch(event, target);
		}
	}

	/** Fingers that are down, by id, as Lime reuses one `Touch` per finger. */
	static var touches = new Map<Int, lime.ui.Touch>();

	/**
		Through Lime's `Touch` signals, as a finger on a phone arrives: the position as a fraction of the window, and the
		move since the last event of that finger.
	**/
	static function sendTouch(event:Dynamic, target:Window):Void {
		var point = inputPosition(target, event.x, event.y);
		var x = target.width > 0 ? point.x / target.width : 0.0, y = target.height > 0 ? point.y / target.height : 0.0;
		var finger:Int = event.id;
		var touch = touches.get(finger);
		switch (event.type : String) {
			case "touch_start":
				if (touch == null) touches.set(finger, touch = new lime.ui.Touch(x, y, finger, 0, 0, 1, 0));
				touch.dx = touch.dy = 0;
				touch.x = x;
				touch.y = y;
				touch.pressure = 1;
				lime.ui.Touch.onStart.dispatch(touch);
			default:
				if (touch == null) touch = new lime.ui.Touch(x, y, finger, 0, 0, 1, 0);
				touch.dx = x - touch.x;
				touch.dy = y - touch.y;
				touch.x = x;
				touch.y = y;
				if (event.type == "touch_move") lime.ui.Touch.onMove.dispatch(touch);
				else {
					touch.pressure = 0;
					touches.remove(finger);
					lime.ui.Touch.onEnd.dispatch(touch);
				}
		}
	}

	static function inputPosition(target:Window, x:Float, y:Float):{x:Float, y:Float} {
		for (adapter in activeAdapters(target)) {
			var point = adapter.inputPosition(x, y);
			if (point != null) return point;
		}
		var view = viewSize(target);
		return {x: x * target.width / view.width, y: y * target.height / view.height};
	}

	/**
		FunkinCrew's Lime fork delivers each key twice, as Lime does and again through `onKeyDownPrecise` or
		`onKeyUpPrecise` with the native event's timestamp, and Friday Night Funkin' listens only to those. Found by
		name, so stock Lime has nothing to find and lime-agent needs no fork to compile.
	**/
	static function sendPrecise(window:Window, name:String, code:Int, modifiers:Int):Void {
		#if !js
		var signal:Dynamic = Reflect.field(window, name);
		if (signal == null) return;
		// The clock native key events are stamped with, and that games compare them against: nanoseconds in that fork.
		var timestamp = haxe.Int64.fromFloat(@:privateAccess lime._internal.backend.native.NativeCFFI.lime_system_get_timer());
		Reflect.callMethod(signal, Reflect.field(signal, "dispatch"), [code, modifiers, timestamp]);
		#end
	}

	static function pumpWaiters():Void {
		if (waiters.length == 0) return;
		var idle = inputs.length == 0 && !isBusy();
		var now = now();
		for (waiter in waiters.copy()) {
			if (!idle) waiter.idleFrom = -1;
			else if (waiter.idleFrom < 0) waiter.idleFrom = frame;
			var settled = waiter.idleFrom >= 0 && frame - waiter.idleFrom >= waiter.quiet;
			if (!settled && now <= waiter.deadline && waiter.request.waiting()) continue;
			waiters.remove(waiter);
			var result:Dynamic = {idle: settled, frame: frame, waitedMs: Math.round((now - waiter.started) * 1000)};
			if (!settled) result.reason = inputs.length > 0 ? "input queued" : "app busy";
			if (waiter.window != null) result.window = waiter.window.id;
			if (waiter.closed != null) result.window = waiter.closed;
			if (waiter.closed != null || (waiter.window != null && !isOpen(waiter.window))) result.windowClosed = true;
			ok(waiter.request, result);
		}
	}

	// Logs and errors

	static function log(level:String, message:String, ?source:String):Void {
		var entry:LogEntry = {seq: 0, time: Date.now().getTime(), level: level, message: message.length > 4000 ? message.substr(0, 4000) + "..." : message};
		if (source != null) entry.source = source;
		logs.add(entry);
		if (server != null) server.publish("log", entry);
	}

	/** Called from lime.utils.Log through the init macro. */
	public static function limeLog(level:String, message:Dynamic, info:Null<haxe.PosInfos>):Void {
		if (app == null) return;
		var threshold:Int = cast lime.utils.Log.level;
		if ((level == "debug" && threshold < 4) || (level == "verbose" && threshold < 5)) return;
		var source = info == null ? null : info.className;
		if (level == "error") recordError(message, CallStack.callStack().slice(2), false);
		else log(level, Std.string(message), source);
	}

	/** One entry per thrown value: OpenFL reports an error once as uncaught, then again when it ends the app. */
	public static function recordError(error:Dynamic, stack:Null<Array<StackItem>>, fatal:Bool, ?message:String):Void {
		if (app == null) return;
		if (lastError != null && lastErrorValue == error) {
			if (fatal) lastError.fatal = true;
			return;
		}
		lastErrorValue = error;
		lastError = errors.add({seq: 0, time: Date.now().getTime(), message: message != null ? message : describe(error), stack: frames(stack), fatal: fatal});
		if (server != null) server.publish("error", lastError);
		log("error", lastError.message);
	}

	/**
		Called from the init macro's wrapper around `Application.exec` with the error that is ending the app, and by
		adapters for a framework that catches such an error itself and reports it before the app ends.
	**/
	public static function fatal(error:Dynamic, ?stack:Array<StackItem>, ?message:String):Void {
		if (app == null || crashed) return;
		crashed = true;
		if (stack == null) stack = Std.isOfType(error, haxe.Exception) ? (cast (cast error : haxe.Exception).stack : Array<StackItem>) : CallStack.exceptionStack();
		recordError(error, stack, true, message);
		#if !js
		if (id != null) try Registry.writeCrash(id, {
			pid: Native.pid(), name: appName(), time: Date.now().getTime(), message: lastError.message, stack: lastError.stack,
			logs: logs.tail(50).map(entry -> '[${entry.level}] ${entry.message}')
		}) catch (_:Dynamic) {}
		#end
		stop();
	}

	static function describe(error:Dynamic):String {
		if (Std.isOfType(error, String)) return error;
		var message = Std.isOfType(error, haxe.Exception) ? (cast error : haxe.Exception).message : Std.string(error);
		var kind = Type.getClass(error) == null ? null : Type.getClassName(Type.getClass(error));
		return kind == null ? message : '$kind: $message';
	}

	static function frames(stack:Null<Array<StackItem>>):Array<String> {
		if (stack == null) return [];
		return [for (item in stack.slice(0, 60)) StringTools.trim(StringTools.replace(CallStack.toString([item]), "Called from ", ""))];
	}

	// Helpers

	static function ok(request:Request, data:Dynamic):Void {
		if (request.waiting()) request.respond(200, Json.stringify(data));
	}

	static function fail(request:Request, error:AgentError):Void {
		if (request.waiting()) request.respond(error.status, Request.error(error.code, error.message));
	}

	/** `fail` for code outside this file, which cannot make an `AgentError`. */
	static function refuse(request:Request, status:Int, code:String, message:String):Void {
		fail(request, new AgentError(status, code, message));
	}

	static function integer(value:Dynamic, fallback:Int, min:Int, max:Null<Int>):Int {
		if (value == null) return fallback;
		if (!Std.isOfType(value, Int)) throw "Expected an integer.";
		var n:Int = value;
		if (n < min || (max != null && n > max)) throw 'Expected an integer from $min${max == null ? "" : " to " + max}.';
		return n;
	}

	static function number(value:Dynamic):Float {
		if (!Std.isOfType(value, Float) && !Std.isOfType(value, Int)) throw "Expected a number.";
		var n:Float = value;
		if (!Math.isFinite(n)) throw "Expected a finite number.";
		return n;
	}

	static function appName():String {
		var name = app.meta.get("name");
		if (name == null || name == "") name = app.meta.get("file");
		#if js
		var program = js.Browser.location.pathname;
		#else
		var program = Sys.programPath();
		#end
		return name == null || name == "" ? haxe.io.Path.withoutDirectory(haxe.io.Path.withoutExtension(program)) : name;
	}

	static function limeVersion():String {
		return haxe.macro.Compiler.getDefine("lime");
	}

	static function frameworks():Array<String> {
		var list = [];
		#if openfl
		list.push("openfl " + haxe.macro.Compiler.getDefine("openfl"));
		#end
		#if feathersui
		list.push("feathersui " + haxe.macro.Compiler.getDefine("feathersui"));
		#end
		#if graphaxe
		list.push("graphaxe " + haxe.macro.Compiler.getDefine("graphaxe"));
		#end
		return list;
	}
}
#end
