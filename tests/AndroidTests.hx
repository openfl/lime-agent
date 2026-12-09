package;

import haxe.Json;
import haxe.io.Path;
import sys.FileSystem;
import sys.io.Process;
import RunTests.Mcp;

/**
	The basic sample on an Android device or emulator, found and driven through the MCP server over `adb`.
	Runs only when `LIME_AGENT_TEST_ANDROID` names the device's serial (the test installs and starts the sample there,
	and touches nothing else), and the sample is built:
	`haxelib run lime build samples/basic android -emulator -debug -D lime-agent-autostart -D lime-agent-input`.
**/
@:access(RunTests)
class AndroidTests {
	static inline var PACKAGE = "org.limeagent.sample";

	public static function run(root:String):Void {
		var serial = Sys.getEnv("LIME_AGENT_TEST_ANDROID");
		if (serial == null || serial == "") {
			Sys.println("skip Android (set LIME_AGENT_TEST_ANDROID to a device's serial)");
			return;
		}
		var apk = findApk(Path.join([root, "samples", "basic", "Export", "android", "bin", "app", "build", "outputs", "apk"]));
		if (apk == null) {
			Sys.println("skip Android (not built: haxelib run lime build samples/basic android -emulator -debug -D lime-agent-autostart -D lime-agent-input)");
			return;
		}
		Sys.putEnv("LIME_AGENT_ANDROID", "1");
		Sys.putEnv("ANDROID_SERIAL", serial);
		var adb = limeagent.cli.Android.adb();
		RunTests.check(adb != null, "adb is found");
		adbRun(adb, ["-s", serial, "install", "-r", apk]);
		adbRun(adb, ["-s", serial, "shell", "am", "force-stop", PACKAGE]);
		adbRun(adb, ["-s", serial, "shell", "am", "start", "-n", '$PACKAGE/.MainActivity']);
		var mcp = new Mcp(root);
		Sys.putEnv("LIME_AGENT_ANDROID", "0");
		try {
			var list = "";
			RunTests.waitFor(() -> (list = mcp.tool("list_apps").text).indexOf('android $serial pid') >= 0, 40, "the sample to be found on " + serial);
			var line = list.split("\n").filter(l -> l.indexOf('android $serial pid') >= 0)[0];
			check(line.indexOf('"Lime Agent Sample"') > 0 && line.indexOf("input on") > 0 && line.indexOf('package $PACKAGE') > 0, "list_apps: " + line);
			var id = ~/android \S+ pid ([0-9]+)/;
			id.match(line);
			var app = {app: 'android-$serial-${id.matched(1)}'};
			RunTests.ok("list_apps finds the app on the device through adb and forwards its ports");

			var info = Json.parse(mcp.tool("app_info", app).text);
			check(info.app.name == "Lime Agent Sample" && info.input == true, "app_info: " + Json.stringify(info));
			var tree = mcp.tool("ui_tree", app).text;
			var counter = ~/Button #counter "Clicked 0" \[([0-9]+),([0-9]+) ([0-9]+)x([0-9]+)\]/;
			check(counter.match(tree), "ui_tree: " + tree);
			var cx = Std.parseInt(counter.matched(1)) + Std.parseInt(counter.matched(3)) / 2, cy = Std.parseInt(counter.matched(2)) + Std.parseInt(counter.matched(4)) / 2;
			RunTests.ok("app_info and the tree from the device");

			check(!mcp.tool("click", {app: app.app, x: cx, y: cy}).isError, "click");
			check(mcp.tool("wait_idle", app).text.indexOf("Idle") == 0, "wait_idle");
			check(mcp.tool("ui_tree", app).text.indexOf('"Clicked 1"') >= 0, "the click reached the button");
			check(!mcp.tool("click", {app: app.app, x: cx, y: cy, touch: true}).isError, "tap");
			var touches:Array<String> = Json.parse(mcp.tool("app_info", app).text).extra.touches;
			check(touches.length == 2 && StringTools.startsWith(touches[0], "start 0 ") && StringTools.startsWith(touches[1], "end 0 "), "the tap reached the app's touch handlers: " + touches.join("; "));
			mcp.tool("type", {app: app.app, text: "abc"});
			check(mcp.tool("ui_tree", app).text.indexOf('#typed "abc"') >= 0, "type");
			check(mcp.tool("logs", app).text.indexOf("[trace] clicked 1") >= 0, "logs");
			mcp.tool("key", {app: app.app, key: "f4"});
			check(mcp.tool("errors", app).text.indexOf("sample reported error") >= 0, "errors");
			RunTests.ok("click, tap, type, key, wait_idle, logs and errors on the device through MCP");

			// Last: with Lime's debug libraries from before openfl/lime#2799, encoding the PNG crashed the app on the x86_64 emulator.
			var shot = mcp.tool("screenshot", app);
			check(shot.image != null, "screenshot: " + shot.text);
			var image = RunTests.png(shot.image);
			check(image.width == info.window.viewWidth && image.height == info.window.viewHeight, "screenshot at view size");
			RunTests.checkColor(image, Math.round(cx), Math.round(cy), 0xFF8000, "the orange button where the tree puts it");
			RunTests.ok("a screenshot of the GLES framebuffer");

			adbRun(adb, ["-s", serial, "shell", "am", "force-stop", PACKAGE]);
			RunTests.waitFor(() -> mcp.tool("list_apps").text.indexOf('android $serial pid') < 0, 20, "the stopped app to leave list_apps");
			RunTests.ok("an app that was stopped leaves list_apps, and its forwards go");
		} catch (error:Dynamic) {
			mcp.close();
			throw error;
		}
		mcp.close();
	}

	static function findApk(dir:String):Null<String> {
		if (!FileSystem.exists(dir)) return null;
		for (name in FileSystem.readDirectory(dir)) {
			var path = Path.join([dir, name]);
			if (FileSystem.isDirectory(path)) {
				var found = findApk(path);
				if (found != null) return found;
			} else if (StringTools.endsWith(name, ".apk")) return path;
		}
		return null;
	}

	static function adbRun(adb:String, args:Array<String>):Void {
		var process = new Process(adb, args);
		var output = process.stdout.readAll().toString() + process.stderr.readAll().toString();
		var code = process.exitCode();
		process.close();
		if (code != 0) throw 'adb ${args.join(" ")} failed: $output';
	}

	static inline function check(condition:Bool, what:String):Void {
		RunTests.check(condition, what);
	}
}
