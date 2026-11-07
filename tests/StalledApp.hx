package;

import haxe.Json;
import sys.net.Host;
import sys.net.Socket;

/**
	A fake app for RunTests: it answers `info`, but starts every other answer and then sends a byte a second without
	finishing, as a stalling frame loop writing a large answer can. Prints its port, then serves one connection at a time.
**/
class StalledApp {
	static function main():Void {
		var server = new Socket();
		server.bind(new Host("127.0.0.1"), 0);
		server.listen(4);
		Sys.println(server.host().port);
		while (true) {
			var client = server.accept();
			try {
				var head = "";
				while (head.indexOf("\r\n\r\n") < 0) head += String.fromCharCode(client.input.readByte());
				// Read the body too: closing with unread data resets the connection on Windows, losing the answer.
				var length = ~/Content-Length: *([0-9]+)/i;
				if (length.match(head)) client.input.read(Std.parseInt(length.matched(1)));
				if (head.indexOf("/info ") >= 0) {
					var body = Json.stringify({app: {pid: 999999, title: "Stalled", name: "Stalled"}, protocol: {min: 1, version: 1}, frame: 1,
						capabilities: ["info", "logs"], lime: "8.4.0", input: false, windows: 1,
						window: {id: 1, width: 10, height: 10, viewWidth: 10, viewHeight: 10, scale: 1}});
					client.output.writeString('HTTP/1.1 200 OK\r\nContent-Length: ${body.length}\r\nConnection: close\r\n\r\n$body');
				} else {
					client.output.writeString("HTTP/1.1 200 OK\r\n");
					while (true) {
						Sys.sleep(1);
						client.output.writeString("X");
					}
				}
			} catch (_:Dynamic) {}
			client.close();
		}
	}
}
