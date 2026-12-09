package limeagent.cli;

/** `haxelib run lime-agent <command>`. */
class Run {
	static function main():Void {
		var args = Sys.args();
		// haxelib run appends the caller's working directory.
		if (Sys.getEnv("HAXELIB_RUN") == "1" && args.length > 0) args.pop();
		switch args.length == 0 ? "help" : args[0] {
			case "mcp":
				McpServer.run();
			case "relay":
				var port = Relay.configuredPort();
				var relay = new Relay(port);
				Sys.println('[lime-agent relay listening on 127.0.0.1:$port for web builds]');
				relay.run();
			case "list":
				Sys.println(Tools.call("list_apps", {}).text);
			case "registry":
				Sys.println(limeagent.Registry.directory());
			case "version":
				Sys.println(McpServer.VERSION);
			default:
				Sys.println("lime-agent " + McpServer.VERSION + "\n\n"
					+ "  haxelib run lime-agent mcp        MCP server on stdin and stdout, for Claude Code, Codex, Cursor\n"
					+ "  haxelib run lime-agent list       Running apps with lime-agent enabled, and recent crashes\n"
					+ "  haxelib run lime-agent registry   Where running apps register\n"
					+ "  haxelib run lime-agent relay      Only the relay web builds dial (the MCP server runs one too)\n\n"
					+ "Enable an app: add <haxelib name=\"lime-agent\" /> and launch with LIME_AGENT=1 (LIME_AGENT_INPUT=1 for input).\n"
					+ "Web builds: -D lime-agent-autostart, or open the page with ?lime-agent=1 (&lime-agent-input=1).");
		}
	}
}
