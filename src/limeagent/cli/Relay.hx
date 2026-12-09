package limeagent.cli;

import haxe.Json;
import haxe.io.Bytes;
import haxe.io.Error;
import limeagent.Registry;
import limeagent.WebToken;
import sys.net.Host;
import sys.net.Socket;

/**
	The loopback listener web builds dial, since a page cannot listen. A page connects to
	`ws://127.0.0.1:<port>/lime-agent/v1/page` from a loopback origin and says hello with the web token; the relay then
	opens a loopback port just for it, registers it as an app, and turns each HTTP request on that port into a call
	message to the page and the page's answer into the response. So the MCP server talks to a page as to a native app.
	One thread, `select`, no other paths and no files served. See docs/design.md, section 8.
**/
class Relay {
	public static inline var DEFAULT_PORT = 47811;
	public static inline var MAX_PAGES = 8;
	static inline var MAX_HEAD = 8192;
	static inline var MAX_PAGE_MESSAGE = 64 * 1024 * 1024;
	static inline var MAX_BODY = 65536;
	static inline var MAX_APP_CONNECTIONS = 4;
	static inline var TIMEOUT = 5.0;
	static inline var PATH = "/lime-agent/v1/page";
	static inline var PREFIX = "/lime-agent/v1/";

	public var port(default, null):Int;

	var listener:Socket;
	var pending:Array<PageLink> = [];
	var pages:Array<PageLink> = [];
	var seed:Bytes;
	var counter = 0;
	var origins:Array<String>;
	var closed = false;

	/** Binds the relay's port; throws when another process holds it. */
	public function new(port:Int) {
		listener = new Socket();
		try {
			listener.bind(new Host("127.0.0.1"), port);
			listener.listen(16);
		} catch (error:Dynamic) {
			listener.close();
			throw 'Port $port is taken: $error';
		}
		listener.setBlocking(false);
		this.port = port;
		seed = Entropy.bytes(32);
		var extra = Sys.getEnv("LIME_AGENT_WEB_ORIGINS");
		origins = extra == null ? [] : [for (origin in ~/[\s,]+/g.split(extra)) if (origin != "") origin];
	}

	/** The relay's port from `LIME_AGENT_RELAY_PORT`, else the default. */
	public static function configuredPort():Int {
		var text = Sys.getEnv("LIME_AGENT_RELAY_PORT");
		if (text == null || text == "") return DEFAULT_PORT;
		var port = Std.parseInt(text);
		if (port == null || port < 1024 || port > 65535) throw "LIME_AGENT_RELAY_PORT must be between 1024 and 65535.";
		return port;
	}

	/**
		For the MCP server: holds the relay's port whenever no other process does, trying again every 2 seconds, on a
		thread of its own. `LIME_AGENT_RELAY=0` turns it off.
	**/
	public static function background():Void {
		if (Sys.getEnv("LIME_AGENT_RELAY") == "0") return;
		var port = try configuredPort() catch (_:Dynamic) return;
		sys.thread.Thread.create(() -> while (true) {
			var relay = try new Relay(port) catch (_:Dynamic) null;
			if (relay == null) {
				Sys.sleep(2);
				continue;
			}
			current = relay;
			try relay.run() catch (_:Dynamic) {}
			relay.close();
			current = null;
		});
	}

	/** The relay this process runs, if any: closed when the MCP server exits, so its pages leave the registry. */
	public static var current(default, null):Null<Relay>;

	public function run():Void {
		while (!closed) step(0.5);
	}

	/** Forgets every page and stops listening. */
	public function close():Void {
		if (closed) return;
		closed = true;
		for (page in pages.copy()) drop(page);
		for (page in pending.copy()) page.socket.close();
		pending = [];
		try listener.close() catch (_:Dynamic) {}
	}

	public function step(timeout:Float):Void {
		var reads = [listener], writes = [];
		for (page in pending.concat(pages)) {
			reads.push(page.socket);
			if (page.waitingOutput()) writes.push(page.socket);
			if (page.app != null) {
				reads.push(page.app.listener);
				for (conn in page.app.conns) {
					reads.push(conn.socket);
					if (conn.waitingOutput()) writes.push(conn.socket);
				}
			}
		}
		var ready = Socket.select(reads, writes, [], timeout);
		for (socket in ready.write) {
			var link = find(socket);
			if (link != null) link.flush();
		}
		for (socket in ready.read) {
			if (socket == listener) accept();
			else {
				var link = find(socket);
				if (link != null) link.receive();
				else for (page in pages) if (page.app != null && page.app.listener == socket) acceptApp(page);
			}
		}
		var now = Sys.time();
		for (page in pending.copy()) if (page.closed || (page.deadline > 0 && now > page.deadline)) {
			pending.remove(page);
			page.socket.close();
		}
		for (page in pages.copy()) {
			if (page.closed) drop(page);
			else if (page.app != null) for (conn in page.app.conns.copy()) if (conn.closed || (conn.deadline > 0 && now > conn.deadline)) {
				page.app.conns.remove(conn);
				page.forget(conn);
				conn.socket.close();
			}
		}
	}

	function find(socket:Socket):Null<Link> {
		for (page in pending) if (page.socket == socket) return page;
		for (page in pages) {
			if (page.socket == socket) return page;
			if (page.app != null) for (conn in page.app.conns) if (conn.socket == socket) return conn;
		}
		return null;
	}

	function accept():Void {
		var socket = try listener.accept() catch (_:Dynamic) return;
		socket.setBlocking(false);
		var page = new PageLink(socket, this);
		page.deadline = Sys.time() + TIMEOUT;
		pending.push(page);
	}

	function acceptApp(page:PageLink):Void {
		var socket = try page.app.listener.accept() catch (_:Dynamic) return;
		if (page.app.conns.length >= MAX_APP_CONNECTIONS) {
			socket.close();
			return;
		}
		socket.setBlocking(false);
		var conn = new AppConn(socket, page);
		conn.deadline = Sys.time() + TIMEOUT;
		page.app.conns.push(conn);
	}

	// The page's WebSocket

	/** The upgrade request: refused unless it is a page from this machine asking for the page path. */
	function upgrade(page:PageLink, head:String):Void {
		var request = parseHead(head);
		if (request == null) return page.refuse(400, "Bad Request");
		var host = request.headers.get("host"), origin = request.headers.get("origin");
		if (host != '127.0.0.1:$port' && host != 'localhost:$port') return page.refuse(403, "Forbidden");
		if (origin == null || !allowedOrigin(origin)) return page.refuse(403, "Forbidden");
		if (request.path != PATH) return page.refuse(404, "Not Found");
		var key = request.headers.get("sec-websocket-key");
		var upgrade = request.headers.get("upgrade");
		if (request.method != "GET" || key == null || upgrade == null || upgrade.toLowerCase() != "websocket"
			|| request.headers.get("sec-websocket-version") != "13")
			return page.refuse(400, "Bad Request");
		if (pages.length >= MAX_PAGES) return page.refuse(503, "Service Unavailable");
		var accept = haxe.crypto.Base64.encode(haxe.crypto.Sha1.make(Bytes.ofString(key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11")));
		page.write(Bytes.ofString('HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: $accept\r\n\r\n'));
		page.open = true;
		page.deadline = Sys.time() + TIMEOUT;
	}

	/** Loopback, any port, http or https; or one the developer listed in `LIME_AGENT_WEB_ORIGINS`. */
	public function allowedOrigin(origin:String):Bool {
		if (origins.indexOf(origin) >= 0) return true;
		return ~/^https?:\/\/(localhost|127\.0\.0\.1|\[::1\])(:[0-9]{1,5})?$/.match(origin);
	}

	/** The first message: the web token, then the page is registered. */
	function hello(page:PageLink, text:String):Void {
		var message:Dynamic = try Json.parse(text) catch (_:Dynamic) null;
		var token = message == null ? null : message.token;
		var expected = try WebToken.read() catch (_:Dynamic) null;
		if (message == null || message.op != "hello" || !Std.isOfType(token, String) || expected == null || !same(token, expected)
			|| message.app == null)
			return page.closeWith(1008, "Not a lime-agent page.");
		var app:Dynamic = message.app;
		var listener = new Socket();
		try {
			listener.bind(new Host("127.0.0.1"), 0);
			listener.listen(MAX_APP_CONNECTIONS);
			listener.setBlocking(false);
		} catch (error:Dynamic) {
			listener.close();
			return page.closeWith(1011, "No port for the page.");
		}
		counter++;
		var digest = haxe.crypto.Sha256.make(Bytes.ofString(seed.toHex() + ":" + counter + ":" + Sys.time())).toHex();
		var id = "web-" + digest.substr(0, 8);
		var registered = new PageApp(id, listener, listener.host().port, haxe.crypto.Sha256.make(Bytes.ofString(digest + seed.toHex())).toHex());
		var entry = {
			protocol: 1, id: id, platform: "html5", pid: 0, name: str(app.name, "web page"), title: str(app.title, ""), port: registered.port,
			token: registered.token, started: Date.now().getTime(), capabilities: Std.isOfType(app.capabilities, Array) ? app.capabilities : [],
			lime: str(app.lime, ""), frameworks: Std.isOfType(app.frameworks, Array) ? app.frameworks : [], url: str(app.url, ""), exe: str(app.url, "")
		};
		registered.path = try Registry.publish(id, entry) catch (_:Dynamic) null;
		page.app = registered;
		page.deadline = 0;
		pending.remove(page);
		pages.push(page);
		page.sendText(Json.stringify({op: "registered", id: id}));
		Sys.stderr().writeString('[lime-agent relay: ${entry.name} registered as $id on 127.0.0.1:${registered.port}]\n');
	}

	static function str(value:Dynamic, fallback:String):String {
		return Std.isOfType(value, String) ? value : fallback;
	}

	/** Constant time over the expected length. */
	static function same(given:String, expected:String):Bool {
		var a = Bytes.ofString(given), b = Bytes.ofString(expected);
		var difference = a.length ^ b.length;
		for (i in 0...b.length) difference |= (i < a.length ? a.get(i) : 0) ^ b.get(i);
		return difference == 0;
	}

	function drop(page:PageLink):Void {
		pages.remove(page);
		pending.remove(page);
		if (page.app != null) {
			for (conn in page.app.conns) conn.respond(503, '{"error":${Json.stringify({code: "unavailable", message: "The page closed."})}}', true);
			for (conn in page.app.conns) try conn.flush() catch (_:Dynamic) {}
			for (conn in page.app.conns) conn.socket.close();
			page.app.conns = [];
			try page.app.listener.close() catch (_:Dynamic) {}
			if (page.app.path != null) {
				Registry.remove(page.app.path);
				Registry.release(page.app.path);
			}
		}
		try page.socket.close() catch (_:Dynamic) {}
	}

	// The page's app port: the native endpoint's HTTP checks, then the call goes to the page.

	function request(conn:AppConn, head:String, body:Bytes):Void {
		var page = conn.page, app = page.app;
		var request = parseHead(head);
		if (request == null) return conn.respond(400, error("bad_request", "Malformed request."));
		var headers = request.headers;
		var type = headers.get("content-type");
		var host = headers.get("host");
		if (headers.exists("origin") || (host != '127.0.0.1:${app.port}' && host != 'localhost:${app.port}')
			|| headers.get("authorization") == null || !same(headers.get("authorization"), "Bearer " + app.token)
			|| type == null || !StringTools.startsWith(type.toLowerCase(), "application/json"))
			return conn.respond(403, error("unauthorized", "Authorization required."));
		if (request.method != "POST") return conn.respond(405, error("bad_request", "Use POST."));
		if (!StringTools.startsWith(request.path, PREFIX)) return conn.respond(404, error("unknown_op", 'Unknown endpoint; this app speaks its protocol at $PREFIX.'));
		var text = body.toString();
		try limeagent.net.Request.parse(text) catch (message:String) return conn.respond(400, error("bad_request", message));
		var id = ++counter;
		conn.call = id;
		conn.deadline = 0;
		page.calls.set(id, conn);
		page.sendText('{"id":$id,"op":${Json.stringify(request.path.substr(PREFIX.length))},"args":${StringTools.trim(text) == "" ? "{}" : text}}');
	}

	static function error(code:String, message:String):String {
		return '{"error":${limeagent.net.Request.error(code, message)}}';
	}

	static function parseHead(head:String):Null<{method:String, path:String, headers:Map<String, String>}> {
		var lines = head.split("\r\n");
		var first = lines[0].split(" ");
		if (first.length != 3 || !StringTools.startsWith(first[2], "HTTP/1.")) return null;
		var headers = new Map<String, String>();
		for (line in lines.slice(1)) {
			if (line == "") continue;
			var colon = line.indexOf(":");
			if (colon <= 0) return null;
			headers.set(StringTools.trim(line.substr(0, colon)).toLowerCase(), StringTools.trim(line.substr(colon + 1)));
		}
		var path = first[1];
		var query = path.indexOf("?");
		return {method: first[0], path: query < 0 ? path : path.substr(0, query), headers: headers};
	}

	static inline function maxPageMessage():Int {
		return MAX_PAGE_MESSAGE;
	}

	static inline function maxBody():Int {
		return MAX_BODY;
	}

	static inline function maxHead():Int {
		return MAX_HEAD;
	}
}

/** A page's registration: its app port, token and registry entry. */
private class PageApp {
	public var id:String;
	public var listener:Socket;
	public var port:Int;
	public var token:String;
	public var path:Null<String>;
	public var conns:Array<AppConn> = [];

	public function new(id:String, listener:Socket, port:Int, token:String) {
		this.id = id;
		this.listener = listener;
		this.port = port;
		this.token = token;
	}
}

/** A non-blocking socket with a read buffer and queued output. */
private class Link {
	public var socket:Socket;
	public var closed = false;
	public var deadline = 0.0;

	var input = Bytes.alloc(16384);
	var length = 0;
	var output:Array<Bytes> = [];
	var offset = 0;
	var closeAfterWrite = false;
	static var chunk = Bytes.alloc(65536);

	public function new(socket:Socket) {
		this.socket = socket;
	}

	public function waitingOutput():Bool {
		return output.length > 0;
	}

	public function write(bytes:Bytes):Void {
		if (!closed) output.push(bytes);
	}

	public function flush():Void {
		while (output.length > 0) {
			var next = output[0];
			var sent = try socket.output.writeBytes(next, offset, next.length - offset) catch (error:Error) {
				if (error == Blocked) return;
				closed = true;
				return;
			} catch (_:Dynamic) {
				closed = true;
				return;
			}
			offset += sent;
			if (offset < next.length) return;
			output.shift();
			offset = 0;
		}
		if (closeAfterWrite) closed = true;
	}

	/** Reads what has arrived, then lets the subclass parse it. */
	public function receive():Void {
		while (true) {
			var read = try socket.input.readBytes(chunk, 0, chunk.length) catch (error:Error) {
				if (error == Blocked) break;
				closed = true;
				return;
			} catch (_:Dynamic) {
				closed = true;
				return;
			}
			if (length + read > input.length) {
				var grown = Bytes.alloc(Std.int(Math.max(input.length * 2, length + read)));
				grown.blit(0, input, 0, length);
				input = grown;
			}
			input.blit(length, chunk, 0, read);
			length += read;
			if (read < chunk.length) break;
		}
		parse();
	}

	function parse():Void {}

	/** The end of an HTTP head in the buffer, or -1. */
	function headEnd():Int {
		for (i in 0...length - 3)
			if (input.get(i) == 13 && input.get(i + 1) == 10 && input.get(i + 2) == 13 && input.get(i + 3) == 10) return i;
		return -1;
	}

	function consume(count:Int):Void {
		input.blit(0, input, count, length - count);
		length -= count;
	}
}

/** A page: its upgrade, then WebSocket frames both ways. */
@:access(limeagent.cli.Relay)
private class PageLink extends Link {
	public var open = false;
	public var app:Null<PageApp>;
	public var calls = new Map<Int, AppConn>();

	public var relay(default, null):Relay;
	var fragments:Null<haxe.io.BytesBuffer>;

	public function new(socket:Socket, relay:Relay) {
		super(socket);
		this.relay = relay;
	}

	public function refuse(status:Int, reason:String):Void {
		write(Bytes.ofString('HTTP/1.1 $status $reason\r\nContent-Length: 0\r\nConnection: close\r\n\r\n'));
		closeAfterWrite = true;
		flush();
	}

	public function forget(conn:AppConn):Void {
		if (conn.call > 0) calls.remove(conn.call);
	}

	override function parse():Void {
		if (closed || closeAfterWrite) return;
		if (!open) {
			var end = headEnd();
			if (end < 0) {
				if (length > Relay.maxHead()) refuse(431, "Request Header Fields Too Large");
				return;
			}
			var head = input.getString(0, end);
			consume(end + 4);
			relay.upgrade(this, head);
			if (!open) return;
		}
		while (!closed && !closeAfterWrite && frame()) {}
	}

	/** One frame from the buffer, when it has arrived whole. */
	function frame():Bool {
		if (length < 2) return false;
		var first = input.get(0), second = input.get(1);
		var opcode = first & 0x0F, last = first & 0x80 != 0;
		if (second & 0x80 == 0) {
			closeWith(1002, "Frames from a page are masked.");
			return false;
		}
		var size = second & 0x7F, at = 2;
		if (size == 126) {
			if (length < 4) return false;
			size = (input.get(2) << 8) | input.get(3);
			at = 4;
		} else if (size == 127) {
			if (length < 10) return false;
			if (input.get(2) | input.get(3) | input.get(4) | input.get(5) != 0 || input.get(6) & 0x80 != 0) {
				closeWith(1009, "Too large.");
				return false;
			}
			size = (input.get(6) << 24) | (input.get(7) << 16) | (input.get(8) << 8) | input.get(9);
			at = 10;
		}
		if (size > Relay.maxPageMessage()) {
			closeWith(1009, "Too large.");
			return false;
		}
		if (length < at + 4 + size) return false;
		var mask = input.sub(at, 4);
		var payload = Bytes.alloc(size);
		for (i in 0...size) payload.set(i, input.get(at + 4 + i) ^ mask.get(i & 3));
		consume(at + 4 + size);
		switch opcode {
			case 0x8:
				closeWith(1000, "");
				return false;
			case 0x9:
				control(0xA, payload);
			case 0xA:
			case 0x0, 0x1:
				if (opcode == 0x1) fragments = new haxe.io.BytesBuffer();
				if (fragments == null) {
					closeWith(1002, "Continuation without a start.");
					return false;
				}
				fragments.add(payload);
				if (fragments.length > Relay.maxPageMessage()) {
					closeWith(1009, "Too large.");
					return false;
				}
				if (last) {
					var message = fragments.getBytes();
					fragments = null;
					deliver(message);
				}
			default:
				closeWith(1003, "Send text.");
				return false;
		}
		return true;
	}

	static var ANSWER = ~/^\{"id":([0-9]+),"status":([0-9]{3}),"(result|error)":/;

	function deliver(message:Bytes):Void {
		if (app == null) {
			relay.hello(this, message.toString());
			return;
		}
		var start = message.getString(0, Std.int(Math.min(message.length, 80)));
		if (!ANSWER.match(start) || message.get(message.length - 1) != "}".code) return;
		var conn = calls.get(Std.parseInt(ANSWER.matched(1)));
		if (conn == null) return;
		calls.remove(conn.call);
		var status = Std.parseInt(ANSWER.matched(2));
		var at = ANSWER.matched(0).length;
		var body = message.sub(at, message.length - at - 1);
		if (status == 200) conn.respondBytes(200, body);
		else conn.respond(status, '{"error":${body.toString()}}');
	}

	public function sendText(text:String):Void {
		var payload = Bytes.ofString(text);
		frameOut(0x1, payload);
	}

	function control(opcode:Int, payload:Bytes):Void {
		frameOut(opcode, payload);
	}

	function frameOut(opcode:Int, payload:Bytes):Void {
		var size = payload.length;
		var head:Bytes;
		if (size < 126) {
			head = Bytes.alloc(2);
			head.set(1, size);
		} else if (size < 65536) {
			head = Bytes.alloc(4);
			head.set(1, 126);
			head.set(2, size >> 8);
			head.set(3, size & 0xFF);
		} else {
			head = Bytes.alloc(10);
			head.set(1, 127);
			for (i in 0...4) head.set(2 + i, 0);
			head.set(6, (size >> 24) & 0xFF);
			head.set(7, (size >> 16) & 0xFF);
			head.set(8, (size >> 8) & 0xFF);
			head.set(9, size & 0xFF);
		}
		head.set(0, 0x80 | opcode);
		write(head);
		write(payload);
		flush();
	}

	public function closeWith(code:Int, reason:String):Void {
		if (closeAfterWrite || closed) return;
		var text = Bytes.ofString(reason);
		var payload = Bytes.alloc(2 + text.length);
		payload.set(0, code >> 8);
		payload.set(1, code & 0xFF);
		payload.blit(2, text, 0, text.length);
		if (open) frameOut(0x8, payload);
		closeAfterWrite = true;
		flush();
	}
}

/** One HTTP request on a page's app port, answered once by the page. */
@:access(limeagent.cli.Relay)
private class AppConn extends Link {
	public var page:PageLink;
	public var call = 0;

	var done = false;

	public function new(socket:Socket, page:PageLink) {
		super(socket);
		this.page = page;
	}

	override function parse():Void {
		if (done || call > 0) return;
		var end = headEnd();
		if (end < 0) {
			if (length > Relay.maxHead()) respond(431, '{"error":${limeagent.net.Request.error("too_large", "The request head is too large.")}}');
			return;
		}
		var head = input.getString(0, end);
		var lengthHeader = ~/\r\ncontent-length:\s*([0-9]+)/i;
		var size = lengthHeader.match(head) ? Std.parseInt(lengthHeader.matched(1)) : 0;
		if (~/\r\ntransfer-encoding:/i.match(head)) {
			respond(400, '{"error":${limeagent.net.Request.error("bad_request", "Send a Content-Length; the relay does not read chunked bodies.")}}');
			return;
		}
		if (size > Relay.maxBody()) {
			respond(413, '{"error":${limeagent.net.Request.error("too_large", "Bodies are at most 64 KB.")}}');
			return;
		}
		if (length < end + 4 + size) return;
		var body = input.sub(end + 4, size);
		consume(end + 4 + size);
		page.relay.request(this, head, body);
	}

	public function respond(status:Int, json:String, quiet = false):Void {
		respondBytes(status, Bytes.ofString(json));
	}

	public function respondBytes(status:Int, body:Bytes):Void {
		if (done) return;
		done = true;
		var reason = switch status {
			case 200: "OK";
			case 400: "Bad Request";
			case 403: "Forbidden";
			case 404: "Not Found";
			case 405: "Method Not Allowed";
			case 410: "Gone";
			case 413: "Payload Too Large";
			case 423: "Locked";
			case 431: "Request Header Fields Too Large";
			case 501: "Not Implemented";
			case 503: "Service Unavailable";
			default: "Error";
		}
		write(Bytes.ofString('HTTP/1.1 $status $reason\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: ${body.length}\r\n'
			+ 'Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n'));
		write(body);
		closeAfterWrite = true;
		flush();
	}
}
