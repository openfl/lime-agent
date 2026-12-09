package;

import haxe.Json;
import haxe.io.Bytes;
import haxe.io.Path;
import sys.FileSystem;
import sys.io.File;
import sys.io.Process;
import sys.net.Host;
import sys.net.Socket;
import RunTests.Mcp;
import RunTests.WebSocketClient;

/**
	Web builds in a headless browser, through the relay of an MCP server: the relay's refusals, then the basic and
	Graphaxe samples listed, screenshotted, read as a tree and driven through the MCP tools.
	Needs `haxelib run lime build samples/basic html5` (and `haxelib run graphaxe build html5` in samples/graphaxe) and
	Chrome, Edge or Chromium (`LIME_AGENT_TEST_BROWSER` names another).
**/
@:access(RunTests)
class WebTests {
	static inline var PAGE_PATH = "/lime-agent/v1/page";

	public static function run(root:String, registry:String):Void {
		var basic = Path.join([root, "samples", "basic", "Export", "html5", "bin"]);
		var graphaxe = Path.join([root, "samples", "graphaxe", "bin", "html5", "bin"]);
		if (!FileSystem.exists(Path.join([basic, "index.html"]))) {
			Sys.println("skip web builds (not built: haxelib run lime build samples/basic html5)");
			return;
		}
		var browser = Browser.find();
		if (browser == null) {
			Sys.println("skip web builds (no Chrome, Edge or Chromium; set LIME_AGENT_TEST_BROWSER)");
			return;
		}

		// The MCP server is the relay, on a port of the test's own.
		var relayPort = RunTests.freePort();
		Sys.putEnv("LIME_AGENT_RELAY", "1");
		Sys.putEnv("LIME_AGENT_RELAY_PORT", Std.string(relayPort));
		var mcp = new Mcp(root);
		Sys.putEnv("LIME_AGENT_RELAY", "0");
		RunTests.waitFor(() -> listening(relayPort), 10, "the relay to listen");
		relayRefusals(relayPort, registry);

		var server = new StaticServer(basic);
		var page = new Browser(browser, 'http://127.0.0.1:${server.port}/index.html?lime-agent=1&lime-agent-input=1&lime-agent-relay=$relayPort');
		try {
			basicPage(mcp, registry);
			page.close();
			RunTests.waitFor(() -> entries(registry).length == 0, 10, "the closed page to leave the registry");
			RunTests.ok("a page that closes leaves the registry");
		} catch (error:Dynamic) {
			page.close();
			throw error;
		}
		server.close();

		if (FileSystem.exists(Path.join([graphaxe, "index.html"]))) {
			var server = new StaticServer(graphaxe);
			var page = new Browser(browser, 'http://127.0.0.1:${server.port}/index.html?lime-agent=1&lime-agent-input=1&lime-agent-relay=$relayPort');
			try graphaxePage(mcp, registry) catch (error:Dynamic) {
				page.close();
				throw error;
			}
			var entry = waitEntry(registry, "Lime Agent Graphaxe Sample");
			mcp.close();
			RunTests.waitFor(() -> !FileSystem.exists(entry.path), 10, "the relay's pages to leave the registry when it stops");
			RunTests.ok("an MCP server that exits takes its relay's pages out of the registry");
			page.close();
			server.close();
		} else {
			Sys.println("skip Graphaxe web build (not built: haxelib run graphaxe build html5 in samples/graphaxe)");
			mcp.close();
		}
	}

	static function relayRefusals(port:Int, registry:String):Void {
		var relay = {wsPort: port, token: ""};
		var origin = "http://127.0.0.1:1234";
		check(WebSocketClient.upgrade(relay, [], PAGE_PATH) == 403, "no Origin (not a page)");
		check(WebSocketClient.upgrade(relay, ["Origin" => "https://example.invalid"], PAGE_PATH) == 403, "a foreign site");
		check(WebSocketClient.upgrade(relay, ["Origin" => "http://evil.example:80"], PAGE_PATH) == 403, "a name rebound to 127.0.0.1");
		check(WebSocketClient.upgrade(relay, ["Origin" => origin, "Host" => 'evil.example:$port'], PAGE_PATH) == 403, "a foreign Host");
		check(WebSocketClient.upgrade(relay, ["Origin" => origin], "/lime-agent/v1") == 404, "another path");
		var client = WebSocketClient.connect(relay, ["Origin" => origin], PAGE_PATH);
		client.send({op: "hello", token: StringTools.lpad("", "0", 64), protocol: 1, app: {name: "Impostor"}});
		var refused = try {
			client.next();
			null;
		} catch (error:Dynamic) Std.string(error);
		client.close();
		check(refused != null && refused.indexOf("1008") >= 0, "a wrong token is closed with 1008: " + refused);
		check(entries(registry).length == 0, "and nothing is registered");
		RunTests.ok("the relay refuses pages from other origins, foreign hosts, other paths and wrong tokens");
	}

	static function basicPage(mcp:Mcp, registry:String):Void {
		var entry = waitEntry(registry, "Lime Agent Sample");
		check(entry.platform == "html5" && entry.pid == 0 && entry.wsPort == null && ~/^web-[0-9a-f]{8}$/.match(entry.id), "a page's entry: " + Json.stringify(entry));
		check(entry.token.length == 64 && entry.url.indexOf("lime-agent=1") > 0, "its token and address");
		var app = {app: entry.id};

		// The page's app port has the native endpoint's checks.
		RunTests.expectStatus(RunTests.request(entry, "info", "{}", ["Authorization" => "Bearer wrong-token-wrong-token-wrong"]), 403, "wrong token");
		RunTests.expectStatus(RunTests.request(entry, "info", "{}", ["Origin" => "http://127.0.0.1:1234"]), 403, "a browser origin");
		RunTests.expectStatus(RunTests.request(entry, "info", "{}", ["Host" => "evil.example:" + entry.port]), 403, "foreign Host");
		RunTests.expectStatus(RunTests.request(entry, "info", "a=1", ["Content-Type" => "application/x-www-form-urlencoded"]), 403, "form content type");
		RunTests.expectStatus(RunTests.request(entry, "info", "{}", [], "GET"), 405, "GET");
		RunTests.expectStatus(RunTests.request(entry, "info", "[1]"), 400, "non-object body");
		RunTests.expectStatus(RunTests.request(entry, "nothing", "{}"), 404, "unknown op, answered by the page");
		RunTests.ok("a page's port refuses wrong tokens, browser origins, foreign hosts, forms and other methods, as a native app's does");

		var info = RunTests.call(entry, "info");
		check(info.app.name == "Lime Agent Sample" && info.app.pid == 0 && info.window.viewWidth == 640 && info.input == true, "info from the page: " + Json.stringify(info));
		var shot = RunTests.png(RunTests.call(entry, "screenshot").pngBase64);
		check(shot.width == 640 && shot.height == 400, "screenshot size");
		RunTests.checkColor(shot, 100, 60, 0x0066FF, "blue button");
		RunTests.checkColor(shot, 400, 300, 0x26262E, "background");
		RunTests.ok("info and a screenshot of the page's WebGL canvas through the relay");

		var list = mcp.tool("list_apps").text;
		check(list.indexOf('page ${entry.id} "Lime Agent Sample": 640x400 pixels, input on') >= 0 && list.indexOf("web page http://127.0.0.1:") >= 0, "list_apps: " + list);
		var tool = mcp.tool("screenshot", app);
		check(tool.image != null && RunTests.png(tool.image).width == 640 && tool.text.indexOf('page ${entry.id}') >= 0, "screenshot tool: " + tool.text);
		var tree = mcp.tool("ui_tree", app).text;
		check(tree.indexOf('Button #counter "Clicked 0" [40,40 200x80]') >= 0, "ui_tree: " + tree);
		check(!mcp.tool("click", {app: entry.id, x: 100, y: 60}).isError, "click");
		check(mcp.tool("wait_idle", app).text.indexOf("Idle") == 0, "wait_idle");
		RunTests.checkColor(RunTests.png(mcp.tool("screenshot", app).image), 100, 60, 0xFF8000, "orange button after one click");
		mcp.tool("type", {app: entry.id, text: "abc"});
		mcp.tool("key", {app: entry.id, key: "backspace"});
		mcp.tool("key", {app: entry.id, key: "a", modifiers: ["ctrl"]});
		mcp.tool("scroll", {app: entry.id, dy: 2, x: 100, y: 60});
		var after = mcp.tool("ui_tree", app).text;
		check(after.indexOf('"Clicked 1"') >= 0 && after.indexOf('#typed "ab"') >= 0, "click, type and key reached the page: " + after);
		var extra = RunTests.extra(entry);
		check(extra.lastKey == "ctrl+97" && extra.wheel == -2, "modifiers and wheel: " + Json.stringify(extra));
		var dragged = mcp.tool("drag", {app: entry.id, fromX: 320, fromY: 260, toX: 420, toY: 300, steps: 5});
		check(!dragged.isError && (RunTests.extra(entry).drag : Array<String>).length == 7, "drag, one event a frame: " + Json.stringify(RunTests.extra(entry).drag));
		check(~/Chip #chip \[400,280 40x40\]/.match(mcp.tool("ui_tree", app).text), "the chip where it was dropped");
		check(!mcp.tool("input_sequence", {app: entry.id, events: [{type: "touch_start", x: 100, y: 300, id: 1}, {type: "touch_move", x: 150, y: 310, id: 1},
			{type: "touch_end", x: 150, y: 310, id: 1}]}).isError, "touch events");
		var touches:Array<String> = RunTests.extra(entry).touches;
		check(touches.join("; ") == "start 1 100,300; move 1 150,310; end 1 150,310", "the page's touch handlers saw each finger event: " + touches.join("; "));
		var logs = mcp.tool("logs", app).text;
		check(logs.indexOf("[trace] clicked 1") >= 0 && logs.indexOf("dialing the relay") >= 0, "logs: " + logs);
		var reset = mcp.tool("app_command", {app: entry.id, name: "reset"});
		check(!reset.isError && Json.parse(reset.text).clicks == 0, "app_command: " + reset.text);
		check(mcp.tool("audio", app).text.indexOf("Nothing is playing") >= 0, "audio");
		RunTests.ok("list_apps, screenshot, ui_tree, click, type, key, scroll, drag, touch, logs, app_command and audio drive the page through MCP");

		mcp.tool("key", {app: entry.id, key: "f3"}); // sensitive for 1.5 s
		var blocked = mcp.tool("screenshot", app);
		check(blocked.isError && blocked.text.indexOf("sensitive") >= 0, "sensitive: " + blocked.text);
		Sys.sleep(1.7);
		mcp.tool("key", {app: entry.id, key: "f4"});
		mcp.tool("key", {app: entry.id, key: "f12"}); // throws in the page's key handler
		var errors = mcp.tool("errors", app).text;
		check(errors.indexOf("sample reported error") >= 0 && errors.indexOf("sample crash") >= 0, "errors: " + errors);
		check(RunTests.call(entry, "info").app.name == "Lime Agent Sample", "a page that threw answers on");
		RunTests.ok("sensitive views block the page's screenshot; reported and thrown errors reach errors, and the page lives on");
	}

	static function graphaxePage(mcp:Mcp, registry:String):Void {
		var entry = waitEntry(registry, "Lime Agent Graphaxe Sample");
		var app = {app: entry.id};
		var text = mcp.tool("ui_tree", app).text;
		check(~/Card \(card AS\) \[60,60 80x110\] click at [0-9]+,[0-9]+/.match(text) && ~/Quad #shine \[[0-9, x]+\] no-pointer/.match(text), "ui_tree: " + text);
		var shot = RunTests.png(mcp.tool("screenshot", app).image);
		RunTests.checkColor(shot, 80 + 60, 90 + 60, 0xCC2222, "the king where the tree puts it");
		var at = ~/Card \(card AS\) \[60,60 80x110\] click at ([0-9]+),([0-9]+)/;
		at.match(text);
		var aceX = Std.parseInt(at.matched(1)), aceY = Std.parseInt(at.matched(2));
		var pileX = 530, pileY = 105;
		check(!mcp.tool("drag", {app: entry.id, fromX: aceX, fromY: aceY, toX: pileX + aceX - 100, toY: pileY + aceY - 115}).isError, "drag the ace with the mouse");
		mcp.tool("wait_idle", app);
		check(!mcp.tool("drag", {app: entry.id, fromX: 120, fromY: 145, toX: pileX, toY: pileY, touch: true}).isError, "drag the king with a finger");
		mcp.tool("wait_idle", app);
		var logs = mcp.tool("logs", app).text;
		check(logs.indexOf("card AS on the pile") >= 0 && logs.indexOf("card KH on the pile") >= 0, "the page saw both drops: " + logs);
		RunTests.checkColor(RunTests.png(mcp.tool("screenshot", app).image), pileX + 30, pileY + 40, 0xCC2222, "the king on top of the pile");
		var cards:Array<Dynamic> = RunTests.call(entry, "info").extra.cards;
		check(cards.filter(c -> c.label != null && c.x == 490 && c.y == 50).length == 2, "both cards on the pile: " + Json.stringify(cards));
		RunTests.ok("a Graphaxe web build: its scene tree, a screenshot that matches it, and cards dragged by mouse and by touch");
	}

	/** Registered pages, newest last. */
	static function entries(registry:String):Array<Dynamic> {
		var result = [];
		for (name in FileSystem.readDirectory(registry)) if (~/^web-.*\.json$/.match(name)) {
			var entry:Dynamic = try Json.parse(File.getContent(Path.join([registry, name]))) catch (_:Dynamic) null;
			if (entry == null) continue;
			entry.path = Path.join([registry, name]);
			result.push(entry);
		}
		return result;
	}

	static function waitEntry(registry:String, name:String):Dynamic {
		var found:Dynamic = null;
		RunTests.waitFor(() -> {
			for (entry in entries(registry)) if (entry.name == name) found = entry;
			found != null;
		}, 30, 'the page "$name" to register through the relay');
		return found;
	}

	static function listening(port:Int):Bool {
		var socket = new Socket();
		return try {
			socket.connect(new Host("127.0.0.1"), port);
			socket.close();
			true;
		} catch (_:Dynamic) {
			socket.close();
			false;
		}
	}

	static inline function check(condition:Bool, what:String):Void {
		RunTests.check(condition, what);
	}
}

/** A headless Chromium-family browser on one page, with a profile of its own. */
class Browser {
	var process:Process;
	var profile:String;

	public static function find():Null<String> {
		var given = Sys.getEnv("LIME_AGENT_TEST_BROWSER");
		if (given != null && given != "") return given;
		var candidates = switch Sys.systemName() {
			case "Windows":
				var program = Sys.getEnv("ProgramFiles"), x86 = Sys.getEnv("ProgramFiles(x86)"), local = Sys.getEnv("LOCALAPPDATA");
				[
					Path.join([program, "Google", "Chrome", "Application", "chrome.exe"]),
					Path.join([x86, "Google", "Chrome", "Application", "chrome.exe"]),
					Path.join([local, "Google", "Chrome", "Application", "chrome.exe"]),
					Path.join([x86, "Microsoft", "Edge", "Application", "msedge.exe"]),
					Path.join([program, "Microsoft", "Edge", "Application", "msedge.exe"])
				];
			case "Mac": ["/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", "/Applications/Chromium.app/Contents/MacOS/Chromium"];
			default: ["/usr/bin/google-chrome", "/usr/bin/chromium", "/usr/bin/chromium-browser"];
		}
		for (candidate in candidates) if (candidate != null && FileSystem.exists(candidate)) return candidate;
		return null;
	}

	public function new(path:String, url:String) {
		profile = Path.join([Sys.getEnv(Sys.systemName() == "Windows" ? "TEMP" : "TMPDIR") ?? "/tmp", "lime-agent-browser-" + Std.random(0x7FFFFFFF)]);
		FileSystem.createDirectory(profile);
		// SwiftShader gives the headless browser WebGL without a GPU.
		process = new Process(path, ["--headless=new", "--no-first-run", "--no-default-browser-check", '--user-data-dir=$profile', "--use-angle=swiftshader",
			"--enable-unsafe-swiftshader", "--remote-debugging-port=0", url]);
	}

	/** Ends the browser and every process it started. The profile folder is left in the temp directory. */
	public function close():Void {
		if (process == null) return;
		if (Sys.systemName() == "Windows") {
			var kill = new Process("taskkill", ["/F", "/T", "/PID", Std.string(process.getPid())]);
			kill.exitCode();
			kill.close();
		} else try process.kill() catch (_:Dynamic) {}
		try process.close() catch (_:Dynamic) {}
		process = null;
	}
}

/** Serves one folder over loopback HTTP, as a dev server serves a web build. */
class StaticServer {
	public var port(default, null):Int;

	var socket:Socket;
	var root:String;

	public function new(root:String) {
		this.root = root;
		socket = new Socket();
		socket.bind(new Host("127.0.0.1"), 0);
		socket.listen(32);
		port = socket.host().port;
		sys.thread.Thread.create(() -> while (true) {
			var client = try socket.accept() catch (_:Dynamic) break;
			sys.thread.Thread.create(() -> serve(client));
		});
	}

	public function close():Void {
		try socket.close() catch (_:Dynamic) {}
	}

	function serve(client:Socket):Void {
		try {
			client.setTimeout(10);
			var first = client.input.readLine();
			while (StringTools.trim(client.input.readLine()) != "") {}
			var path = StringTools.urlDecode(first.split(" ")[1].split("?")[0]);
			if (path == "/") path = "/index.html";
			var file = Path.join([root, path.substr(1)]);
			if (path.indexOf("..") >= 0 || !FileSystem.exists(file) || FileSystem.isDirectory(file)) {
				client.output.writeString("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
			} else {
				var body = File.getBytes(file);
				var type = switch Path.extension(file).toLowerCase() {
					case "html": "text/html";
					case "js": "text/javascript";
					case "json": "application/json";
					case "png": "image/png";
					case "wav": "audio/wav";
					case "ogg": "audio/ogg";
					case "mp3": "audio/mpeg";
					case "ttf", "otf": "font/ttf";
					default: "application/octet-stream";
				};
				client.output.writeString('HTTP/1.1 200 OK\r\nContent-Type: $type\r\nContent-Length: ${body.length}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n');
				client.output.write(body);
			}
			client.output.flush();
		} catch (_:Dynamic) {}
		try client.close() catch (_:Dynamic) {}
	}
}
