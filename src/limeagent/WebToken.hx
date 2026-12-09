package limeagent;

#if (sys || macro)
import haxe.io.Bytes;
import haxe.io.Path;
import sys.FileSystem;
import sys.io.File;

/**
	The per-user secret web builds prove themselves with to the relay. Read into web builds by the init macro and by
	the relay for every page; made by whichever needs it first. Beside the registry, but not moved by
	`LIME_AGENT_REGISTRY`, so a test registry still meets the builds the developer made.
**/
class WebToken {
	public static function path():String {
		var windows = Sys.systemName() == "Windows";
		var home = Sys.getEnv(windows ? "USERPROFILE" : "HOME");
		return switch Sys.systemName() {
			case "Windows":
				var local = Sys.getEnv("LOCALAPPDATA");
				Path.join([local != null && local != "" ? local : Path.join([home, "AppData", "Local"]), "lime-agent", "web-token"]);
			case "Mac": Path.join([home, "Library", "Application Support", "lime-agent", "web-token"]);
			default:
				var state = Sys.getEnv("XDG_STATE_HOME");
				Path.join([state != null && state != "" ? state : Path.join([home, ".local", "state"]), "lime-agent", "web-token"]);
		}
	}

	/** The token, made first when there is none. */
	public static function read():String {
		var file = path();
		if (FileSystem.exists(file)) {
			var text = StringTools.trim(File.getContent(file));
			if (~/^[0-9a-f]{64}$/.match(text)) return text;
		}
		var dir = Path.directory(file);
		if (!FileSystem.exists(dir)) FileSystem.createDirectory(dir);
		var token = Entropy.bytes(32).toHex();
		var temporary = file + ".tmp";
		File.saveContent(temporary, token);
		Entropy.restrict(dir, "700");
		Entropy.restrict(temporary, "600");
		if (FileSystem.exists(file)) FileSystem.deleteFile(file);
		FileSystem.rename(temporary, file);
		return token;
	}
}

/**
	The system's random source for code that has none of its own: Neko and the Haxe macro interpreter.
	`/dev/urandom` on macOS and Linux; on Windows, .NET's `RandomNumberGenerator` through PowerShell.
**/
class Entropy {
	public static function bytes(count:Int):Bytes {
		if (Sys.systemName() != "Windows") {
			var input = File.read("/dev/urandom", true);
			var result = input.read(count);
			input.close();
			return result;
		}
		var script = '$$b = New-Object byte[] $count; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($$b); [BitConverter]::ToString($$b)';
		var process = new sys.io.Process("powershell", ["-NoProfile", "-NonInteractive", "-Command", script]);
		var text = StringTools.trim(process.stdout.readAll().toString());
		process.close();
		var hex = StringTools.replace(text, "-", "");
		if (!~/^[0-9A-Fa-f]+$/.match(hex) || hex.length != count * 2) throw "No secure random source: PowerShell answered \"" + text + "\".";
		var result = Bytes.alloc(count);
		for (i in 0...count) result.set(i, Std.parseInt("0x" + hex.substr(i * 2, 2)));
		return result;
	}

	/** `chmod` where there is one; the profile ACL protects these files on Windows. */
	public static function restrict(path:String, mode:String):Void {
		if (Sys.systemName() == "Windows") return;
		var process = new sys.io.Process("chmod", [mode, path]);
		var code = process.exitCode();
		process.close();
		if (code != 0) throw 'chmod $mode $path failed.';
	}
}
#end
