package limeagent.net;

/** One call to an op, over HTTP or a WebSocket, answered once. An answer for a client that has gone is dropped. */
class Request {
	public var op(default, null):String;
	public var args(default, null):Dynamic;
	public var responded(default, null) = false;

	var send:(Int, String) -> Void;
	var open:Void->Bool;

	public function new(op:String, args:Dynamic, send:(Int, String) -> Void, open:Void->Bool) {
		this.op = op;
		this.args = args;
		this.send = send;
		this.open = open;
	}

	/** `json` is the result for status 200, otherwise `{"code", "message"}`. */
	public function respond(status:Int, json:String):Void {
		if (responded) return;
		responded = true;
		send(status, json);
	}

	/** True while the client is still waiting; a deferred answer can be dropped when it is gone. */
	public function waiting():Bool {
		return !responded && open();
	}

	/** A request body or message: a JSON object, or `{}` when empty. */
	public static function parse(body:String):Dynamic {
		var args:Dynamic = body == "" ? {} : try haxe.Json.parse(body) catch (_:Dynamic) throw "The body must be JSON.";
		if (args == null || Type.typeof(args) != TObject) throw "The body must be a JSON object.";
		return args;
	}

	/** The error object of a failed call, `{"code", "message"}`. */
	public static function error(code:String, message:String):String {
		return haxe.Json.stringify({code: code, message: message});
	}

	/**
		The answer to a call made as a message, over the app's WebSocket or from the relay to a page:
		`{"id", "status", "result"}` or `{"id", "status", "error"}`, in that order, which the relay relies on to find the
		result in a screenshot's megabytes without parsing them.
	**/
	public static function message(id:Dynamic, status:Int, json:String):String {
		return '{"id":${haxe.Json.stringify(id)},"status":$status,${status == 200 ? '"result"' : '"error"'}:$json}';
	}
}
