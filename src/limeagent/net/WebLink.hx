package limeagent.net;

#if (lime_agent_active && js)
import haxe.Json;
import js.html.WebSocket;

/**
	A web build's link to the relay: a page cannot listen, so it dials `ws://127.0.0.1:<port>/lime-agent/v1/page`,
	says hello with the web token, then answers the calls the relay sends it, as a native app answers over its own
	WebSocket. Redials every 2 seconds while it is not connected.
**/
class WebLink {
	public static inline var DEFAULT_PORT = 47811;
	static inline var RETRY_SECONDS = 2.0;

	public var port(default, null):Int;
	/** Set once the relay has registered the page: its registry id. */
	public var id(default, null):Null<String>;

	var hello:Dynamic;
	var handle:Request->Void;
	var socket:Null<WebSocket>;
	var retryAt = 0.0;
	var closed = false;
	var announced = false;

	public function new(port:Int, hello:Dynamic, handle:Request->Void) {
		this.port = port;
		this.hello = hello;
		this.handle = handle;
		connect();
	}

	/** Once per frame: redials when the link is down. */
	public function pump():Void {
		if (!closed && socket == null && haxe.Timer.stamp() >= retryAt) connect();
	}

	/** Pushed events stay in the page: the relay does not pass them on. */
	public function publish(event:String, entry:Dynamic):Void {}

	public function close():Void {
		closed = true;
		if (socket != null) try socket.close(1001, "The page is exiting.") catch (_:Dynamic) {}
		socket = null;
	}

	function connect():Void {
		retryAt = haxe.Timer.stamp() + RETRY_SECONDS;
		var link = try new WebSocket('ws://127.0.0.1:$port/lime-agent/v1/page') catch (_:Dynamic) null;
		if (link == null) return;
		socket = link;
		var open = () -> socket == link && link.readyState == WebSocket.OPEN;
		link.onopen = () -> {
			hello.token = limeagent.macro.Token.web();
			link.send(Json.stringify(hello));
			hello.token = null;
		};
		link.onmessage = (event:js.html.MessageEvent) -> {
			if (!Std.isOfType(event.data, String)) return;
			var message:Dynamic = try Request.parse(event.data) catch (_:Dynamic) return;
			if (message.op == "registered") {
				id = message.id;
				if (!announced) {
					announced = true;
					limeagent.Agent.announce('lime-agent registered as ${message.id} through the relay on 127.0.0.1:$port');
				}
				return;
			}
			var callId:Dynamic = message.id;
			if (!Std.isOfType(message.op, String)) {
				link.send(Request.message(callId, 400, Request.error("bad_request", "op must be a string.")));
				return;
			}
			var args:Dynamic = message.args == null ? {} : message.args;
			handle(new Request(message.op, args, (status, json) -> if (open()) link.send(Request.message(callId, status, json)), open));
		};
		link.onclose = () -> if (socket == link) {
			socket = null;
			id = null;
			retryAt = haxe.Timer.stamp() + RETRY_SECONDS;
		};
		link.onerror = () -> {};
	}
}
#end
