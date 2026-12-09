package limeagent.cli;

import haxe.Json;
import haxe.io.Path;
import sys.FileSystem;
import sys.io.File;
import sys.io.Process;
import sys.net.Host;
import sys.net.Socket;

/**
	Apps on Android devices and emulators. An app there writes its registry entry in its own storage; the MCP server
	reads it with `adb shell run-as` (a debuggable build), forwards both ports with `adb forward`, and lists it as an
	app whose `port` and `wsPort` are the forwarded ones on this machine. Nothing is written into this machine's
	registry. See docs/design.md, section 9.
**/
class Android {
	static inline var CACHE_SECONDS = 5.0;

	static var cache:Array<Dynamic> = [];
	static var cachedAt = -1.0;
	static var adbPath:Null<String>;
	static var looked = false;

	/** Apps on every online device (only `$ANDROID_SERIAL` when set), looked for again when `fresh` or the last look is old. */
	public static function apps(fresh:Bool):Array<Dynamic> {
		if (Sys.getEnv("LIME_AGENT_ANDROID") == "0") return [];
		if (!fresh && cachedAt >= 0 && Sys.time() - cachedAt < CACHE_SECONDS) return cache;
		var adb = adb();
		if (adb == null) return [];
		var result = [];
		for (serial in devices(adb)) result = result.concat(deviceApps(adb, serial));
		cache = result;
		cachedAt = Sys.time();
		return result;
	}

	/** `adb`: from `$ANDROID_HOME`, `$ANDROID_SDK_ROOT`, Lime's `ANDROID_SDK` in `~/.lime/config.xml`, then `PATH`. */
	public static function adb():Null<String> {
		if (looked) return adbPath;
		looked = true;
		var name = Sys.systemName() == "Windows" ? "adb.exe" : "adb";
		var roots = [Sys.getEnv("ANDROID_HOME"), Sys.getEnv("ANDROID_SDK_ROOT"), limeSdk()];
		for (root in roots) if (root != null && root != "") {
			var candidate = Path.join([root, "platform-tools", name]);
			if (FileSystem.exists(candidate)) return adbPath = candidate;
		}
		var path = Sys.getEnv("PATH");
		if (path != null) for (dir in path.split(Sys.systemName() == "Windows" ? ";" : ":")) {
			if (dir == "") continue;
			var candidate = Path.join([dir, name]);
			if (FileSystem.exists(candidate)) return adbPath = candidate;
		}
		return null;
	}

	static function limeSdk():Null<String> {
		var home = Sys.getEnv(Sys.systemName() == "Windows" ? "USERPROFILE" : "HOME");
		if (home == null) return null;
		var config = Path.join([home, ".lime", "config.xml"]);
		if (!FileSystem.exists(config)) return null;
		// Lime writes `<define name="ANDROID_SDK" value="..." />`; `<set>` is accepted too.
		var pattern = ~/<(?:define|set)\s+name="ANDROID_SDK"\s+value="([^"]+)"/;
		return pattern.match(File.getContent(config)) ? pattern.matched(1) : null;
	}

	static function devices(adb:String):Array<String> {
		var only = Sys.getEnv("ANDROID_SERIAL");
		var result = [];
		var output = run(adb, ["devices"]);
		if (output == null) return result;
		for (line in output.split("\n")) {
			var parts = ~/\s+/g.split(StringTools.trim(line));
			if (parts.length == 2 && parts[1] == "device" && (only == null || only == "" || parts[0] == only)) result.push(parts[0]);
		}
		return result;
	}

	/**
		One `adb shell` per device: for each third-party package, the entries in its own storage, read as the app with
		`run-as`, which only debuggable builds allow. Each is printed after a line naming its package and file.
	**/
	static var SCRIPT = "for p in $(pm list packages -3 2>/dev/null | cut -d: -f2); do "
		+ "run-as $p sh -c 'for f in files/lime-agent/apps/*.json; do case $f in *.crash.json) ;; *) [ -f \"$f\" ] && echo \"@@lime-agent $0 $f\" && cat \"$f\" && echo;; esac; done' $p 2>/dev/null; "
		// run-as fails for every package that is not debuggable; the last one's status is not the script's.
		+ "done; true";

	static function deviceApps(adb:String, serial:String):Array<Dynamic> {
		var output = run(adb, ["-s", serial, "shell", SCRIPT]);
		if (output == null) return [];
		var result = [];
		var lines = output.split("\n");
		var i = 0;
		while (i < lines.length) {
			var line = StringTools.trim(lines[i++]);
			if (!StringTools.startsWith(line, "@@lime-agent ")) continue;
			var parts = line.split(" ");
			if (parts.length < 3 || i >= lines.length) continue;
			var entry:Dynamic = try Json.parse(lines[i++]) catch (_:Dynamic) null;
			if (entry == null || entry.port == null) continue;
			var forwarded = forward(adb, serial, entry.port);
			var forwardedWs = entry.wsPort == null ? null : forward(adb, serial, entry.wsPort);
			if (forwarded == null) continue;
			entry.platform = "android";
			entry.device = serial;
			entry.packageName = parts[1];
			entry.id = 'android-$serial-${entry.pid}';
			entry.devicePort = entry.port;
			entry.port = forwarded;
			if (entry.wsPort != null) {
				entry.deviceWsPort = entry.wsPort;
				entry.wsPort = forwardedWs;
			}
			result.push(entry);
		}
		return result;
	}

	/** This machine's port forwarded to `remote` on the device: an existing forward, else the same number when free, else any. */
	static function forward(adb:String, serial:String, remote:Int):Null<Int> {
		var list = run(adb, ["forward", "--list"]);
		if (list != null) for (line in list.split("\n")) {
			var parts = ~/\s+/g.split(StringTools.trim(line));
			if (parts.length == 3 && parts[0] == serial && parts[2] == 'tcp:$remote' && StringTools.startsWith(parts[1], "tcp:"))
				return Std.parseInt(parts[1].substr(4));
		}
		if (free(remote) && run(adb, ["-s", serial, "forward", 'tcp:$remote', 'tcp:$remote']) != null) return remote;
		var output = run(adb, ["-s", serial, "forward", "tcp:0", 'tcp:$remote']);
		if (output == null) return null;
		var port = Std.parseInt(StringTools.trim(output));
		return port == null || port <= 0 ? null : port;
	}

	/** Drops this machine's forward to an app that has gone. */
	public static function unforward(entry:Dynamic):Void {
		var adb = adb();
		if (adb == null) return;
		run(adb, ["-s", entry.device, "forward", "--remove", 'tcp:${entry.port}']);
		if (entry.wsPort != null) run(adb, ["-s", entry.device, "forward", "--remove", 'tcp:${entry.wsPort}']);
		cache = cache.filter(other -> other.id != entry.id);
	}

	static function free(port:Int):Bool {
		var socket = new Socket();
		var ok = try {
			socket.bind(new Host("127.0.0.1"), port);
			true;
		} catch (_:Dynamic) false;
		socket.close();
		return ok;
	}

	/** Standard output, or null when the command failed. */
	static function run(command:String, args:Array<String>):Null<String> {
		return try {
			var process = new Process(command, args);
			var output = process.stdout.readAll().toString();
			process.stderr.readAll();
			var code = process.exitCode();
			process.close();
			code == 0 ? StringTools.replace(output, "\r", "") : null;
		} catch (_:Dynamic) null;
	}
}
