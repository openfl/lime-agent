package limeagent;

import lime.app.Application;
import lime.graphics.Image;
import lime.ui.Window;

typedef TreeNode = {
	kind:String,
	?name:String,
	/** The app's own name for the object, from `LimeAgent.label`. */
	?label:String,
	?text:String,
	x:Int,
	y:Int,
	width:Int,
	height:Int,
	?enabled:Bool,
	?focused:Bool,
	/** Listed only with `includeHidden`. */
	?hidden:Bool,
	/** False when a click there would not reach it: it, or something above it, takes no pointer input. */
	?pointer:Bool,
	/** True when it takes pointer input but other objects cover every point of it. */
	?covered:Bool,
	/** A point that reaches it, given when its centre is covered. */
	?at:{x:Int, y:Int},
	?children:Array<TreeNode>,
	/** Children left out by `maxNodes` or `maxDepth`. */
	?more:Int
}

/**
	A sound a framework is playing, by the Lime source it plays through, with what the framework knows of it. The agent
	measures the source itself; these fields only name it.
**/
typedef AudioTrack = {
	source:lime.media.AudioSource,
	/** An asset path or id. */
	?name:String,
	/** The mixer group it plays in, such as "music" or "sfx". */
	?group:String,
	/** The framework's own volume for it, before groups; the source's gain is what reaches the mixer. */
	?volume:Float
}

/** Limits for one `tree` request; adapters stop adding nodes once `full()`. */
class TreeOptions {
	public var maxNodes(default, null):Int;
	public var maxDepth(default, null):Int;
	public var includeHidden(default, null):Bool;
	public var count = 0;
	public var truncated = false;

	public function new(maxNodes:Int, includeHidden:Bool, maxDepth = 30) {
		this.maxNodes = maxNodes;
		this.maxDepth = maxDepth;
		this.includeHidden = includeHidden;
	}

	public function full():Bool {
		if (count >= maxNodes) truncated = true;
		return truncated;
	}

	/** True when a child at `depth` (0 for the top level) is past `maxDepth`; it is then left out and counted in `more`. */
	public function tooDeep(depth:Int):Bool {
		if (depth >= maxDepth) truncated = true;
		return depth >= maxDepth;
	}
}

/**
	What a UI framework adds on top of Lime. Every method is optional; null means "not mine, ask the next adapter".
	All coordinates an adapter reports are in its `viewSize()` space, which is also the size of its `capture()`.
**/
class Adapter {
	public var name(default, null):String;

	/** The window the current call is about, set by the agent before each call; the main window unless a request names another. */
	@:allow(limeagent.Agent)
	public var window(default, null):Null<Window>;

	public function new(name:String) {
		this.name = name;
	}

	/**
		Whether this adapter can describe `target`. By default only the app's main window, which is all an adapter
		written before multi-window support (0.4.0) knows about; override it to describe other windows too.
	**/
	public function handles(target:Window):Bool {
		return target == Application.current.window;
	}

	/** False while the framework has nothing on screen yet. */
	public function active():Bool {
		return true;
	}

	/** Called once when the agent starts, for hooks such as uncaught error events. */
	public function install():Void {}

	public function viewSize():Null<{width:Int, height:Int}> {
		return null;
	}

	/** Maps a screenshot point into Lime's logical window coordinates, if the view is fitted inside it. */
	public function inputPosition(x:Float, y:Float):Null<{x:Float, y:Float}> {
		return null;
	}

	/** An image of exactly `viewSize()`, taken immediately; null to use the window framebuffer at the end of the next render. */
	public function capture():Null<Image> {
		return null;
	}

	/** Frameworks that skip unchanged frames render one more so the framebuffer can be read. */
	public function requestRender():Void {}

	public function tree(options:TreeOptions):Null<Array<TreeNode>> {
		return null;
	}

	/** The sounds the framework is playing or holding paused; null when it has none to describe. Sources not listed are still reported, as plain Lime sources. */
	public function audio():Null<Array<AudioTrack>> {
		return null;
	}

	static var defaultName = ~/^instance[0-9]+$/;

	public static function meaningfulName(name:Null<String>):Null<String> {
		return name == null || name == "" || defaultName.match(name) ? null : name;
	}

	/** The app's `LimeAgent.label` for `object`, or null. */
	public static function labelOf(object:Dynamic):Null<String> {
		if (LimeAgent.label == null) return null;
		var label:Null<String> = try LimeAgent.label(object) catch (_:Dynamic) null;
		return label == null || label == "" ? null : label.length > 200 ? label.substr(0, 200) + "..." : label;
	}

	public static function clip(text:Null<String>):Null<String> {
		return text == null || text == "" ? null : text.length > 2000 ? text.substr(0, 2000) + "..." : text;
	}

	public static function shortKind(value:Dynamic):String {
		var name = Type.getClassName(Type.getClass(value));
		return name == null ? "Object" : name.substr(name.lastIndexOf(".") + 1);
	}
}
