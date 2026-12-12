package limeagent.adapters;

#if graphaxe
import gx.display.DisplayObject;
import gx.display.DisplayObjectContainer;
import gx.display.Stage;
import gx.events.UncaughtErrorEvent;
import gx.runtime.GraphaxeRuntime;
import haxe.CallStack;
import lime.app.Application;
import lime.graphics.Image;
import limeagent.Adapter;

// lime.ui.Window is written in full: importing it brings its module's own `Stage`, which hides Graphaxe's.

/** Graphaxe's display tree, controls and game objects alike. Captures through Graphaxe's own render target, so any backend works. */
class GraphaxeAdapter extends Adapter {
	public function new() {
		super("graphaxe");
	}

	/** Runtimes whose uncaught errors are forwarded, each listened to once. */
	var listened:Array<GraphaxeRuntime> = [];

	/**
		Graphaxe catches the errors its runtime's callbacks throw, so they never reach the agent as uncaught. Each
		runtime's `UNCAUGHT_ERROR` is forwarded to the agent instead, the main window's and any a window opens later.
	**/
	override public function install():Void {
		listen();
		Application.current.onUpdate.add(_ -> listen(), false, -100000);
	}

	function listen():Void {
		listenTo(GraphaxeRuntime.current);
		for (window in gx.runtime.Window.windows) listenTo(window.runtime);
	}

	function listenTo(runtime:Null<GraphaxeRuntime>):Void {
		if (runtime == null || listened.indexOf(runtime) >= 0) return;
		// Forget runtimes whose windows are gone, so a closed one is not kept alive.
		listened = listened.filter(old -> old == GraphaxeRuntime.current || gx.runtime.Window.windows.filter(window -> window.runtime == old).length > 0);
		listened.push(runtime);
		// Last, after the app's own listeners, so `handled` says whether one of them handled it.
		runtime.addEventListener(UncaughtErrorEvent.UNCAUGHT_ERROR, forward, -1000000);
	}

	/**
		Records the error without handling it. One no listener handled faults the runtime, shows Graphaxe's error box
		and ends the app, so it is recorded as the crash before the box can hold the app up.
	**/
	function forward(event:UncaughtErrorEvent):Void {
		var error = event.error;
		// Dispatched from the catch, so the exception stack is the throw site; a thrown string has no other.
		var stack = CallStack.exceptionStack();
		if (stack.length == 0 && error != null) stack = (cast error.stack : Array<haxe.CallStack.StackItem>);
		var message = 'Uncaught Graphaxe runtime error during `${event.phase}`: ${error == null ? "unknown error" : describeError(error)}';
		#if graphaxe_nonblocking_uncaught_errors
		Agent.recordError(error, stack, false, message);
		#else
		if (event.handled) Agent.recordError(error, stack, false, message);
		else Agent.fatal(error, stack, message);
		#end
	}

	static function describeError(error:haxe.Exception):String {
		var kind = Type.getClassName(Type.getClass(error));
		// GraphaxeError wraps whatever was thrown; its message is that value.
		return kind == null || kind == "gx.errors.GraphaxeError" || kind == "haxe.Exception" ? error.message : '$kind: ${error.message}';
	}

	/** The main window, and any the app opens with `new gx.runtime.Window`. */
	override public function handles(target:lime.ui.Window):Bool {
		return hostOf(target) != null || super.handles(target);
	}

	/** Graphaxe's own window for `target`, or null: the window of an OpenFL app with a `GraphaxeView` in it has none. */
	static function hostOf(target:Null<lime.ui.Window>):Null<gx.runtime.Window> {
		for (host in gx.runtime.Window.windows) if (host.nativeWindow == target) return host;
		return null;
	}

	/**
		The runtime drawing in the window asked about; a window has none until its first frame. `GraphaxeRuntime.current`
		may be another window's, as it is that of the last one updated or drawn, so it only answers for one in no window
		of Graphaxe's own.
	**/
	function runtime():Null<GraphaxeRuntime> {
		var host = hostOf(window);
		if (host != null) return host.runtime;
		var current = GraphaxeRuntime.current;
		return current == null || current.window == null ? current : null;
	}

	/**
		Calls `read` with the window asked about made Graphaxe's current one, so that drawing goes to its context and text
		is measured for it. Afterwards the window that was current before is current again: an app's timers act on the
		current window, and an agent looking at the app should not change which one that is.
	**/
	function inWindow<T>(read:GraphaxeRuntime->T):T {
		var host = hostOf(window), previous = gx.runtime.Window.current;
		function restore():Void if (previous != null && previous != host) previous.activate();
		if (host != null) host.activate();
		var result = try read(runtime()) catch (error:Dynamic) {
			restore();
			throw error;
		}
		restore();
		return result;
	}

	override public function active():Bool {
		var runtime = runtime();
		return runtime != null && runtime.stage != null;
	}

	override public function viewSize():Null<{width:Int, height:Int}> {
		if (!active()) return null;
		var stage = runtime().stage;
		return {width: stage.stageWidth, height: stage.stageHeight};
	}

	override public function inputPosition(x:Float, y:Float):Null<{x:Float, y:Float}> {
		var host = hostOf(window);
		if (host == null || !active()) return null;
		var stage = runtime().stage, bounds = host.getStageViewBounds();
		return {
			x: bounds.x + x * bounds.width / stage.stageWidth,
			y: bounds.y + y * bounds.height / stage.stageHeight
		};
	}

	override public function capture():Null<Image> {
		if (!active()) return null;
		return inWindow(runtime -> {
			var pixels = runtime.capture(1);
			if (pixels == null) return null;
			try {
				var image = pixels.image.clone();
				pixels.dispose();
				return image;
			} catch (error:Dynamic) {
				pixels.dispose();
				throw error;
			}
		});
	}

	/**
		Each engine's voices, by the Lime source each plays through, with the sound's path, its group and its own
		volume. The source is a private detail of Graphaxe's Lime backend, so it is found by name; a voice on another
		backend is left out and its sound is listed as a plain Lime source, if it is one.
	**/
	override public function audio():Null<Array<AudioTrack>> {
		var tracks:Array<AudioTrack> = [];
		for (engine in gx.audio.AudioEngine.getEngines()) for (voice in engine.getVoices()) {
			var handle:Dynamic = Reflect.field(voice, "handle");
			var source:Dynamic = handle == null ? null : Reflect.field(handle, "source");
			if (!Std.isOfType(source, lime.media.AudioSource)) continue;
			tracks.push({
				source: source,
				name: voice.sound == null ? null : voice.sound.path,
				group: voice.group == null ? null : voice.group.name,
				volume: voice.volume
			});
		}
		return tracks;
	}

	/**
		Every visible object, not only controls: a game draws its cards and pieces with sprites, quads and images, so
		each is listed with its class, name, label and text, its bounds on the stage, and whether a click reaches it.
	**/
	override public function tree(options:TreeOptions):Null<Array<TreeNode>> {
		if (!active()) return null;
		return inWindow(runtime -> {
			var stage = runtime.stage;
			var nodes = [];
			children(stage, stage, nodes, options, 0, stage.visible && stage.interactive && stage.interactiveChildren);
			return nodes;
		});
	}

	/** Lists a container's children into `out`, and returns how many the limits left out. */
	function children(container:DisplayObjectContainer, stage:Stage, out:Array<TreeNode>, options:TreeOptions, depth:Int, pointer:Bool):Int {
		var more = 0;
		for (i in 0...container.numChildren) {
			var child = container.getChildAt(i);
			if (!child.visible && !options.includeHidden) continue;
			if (options.full() || options.tooDeep(depth)) {
				more++;
				continue;
			}
			out.push(describe(child, stage, options, depth, pointer));
		}
		return more;
	}

	function describe(object:DisplayObject, stage:Stage, options:TreeOptions, depth:Int, pointer:Bool):TreeNode {
		options.count++;
		var bounds = object.getBounds(stage);
		var node:TreeNode = {kind: Adapter.shortKind(object), x: Math.round(bounds.x), y: Math.round(bounds.y),
			width: Math.round(bounds.width), height: Math.round(bounds.height)};
		var name = Adapter.meaningfulName(object.name), label = Adapter.labelOf(object), text = textOf(object);
		if (name != null) node.name = name;
		if (label != null) node.label = label;
		if (text != null) node.text = text;
		if (Std.isOfType(object, gx.ui.Control)) node.enabled = (cast object : gx.ui.Control).enabled;
		if (stage.focus == object) node.focused = true;
		// The same rules as Graphaxe's own hit test: visible and interactive all the way down from the stage.
		pointer = pointer && object.visible && object.interactive;
		if (!object.visible) node.hidden = true;
		else if (!pointer) node.pointer = false;
		else {
			var at = reach(object, stage, bounds);
			if (at == null) node.covered = true;
			else if (at.x != Math.round(bounds.x + bounds.width / 2) || at.y != Math.round(bounds.y + bounds.height / 2)) node.at = at;
		}
		// A control with its own text draws it with inner fields; listing those would repeat it.
		if (text == null && Std.isOfType(object, DisplayObjectContainer)) {
			var container:DisplayObjectContainer = cast object;
			var list = [];
			var more = children(container, stage, list, options, depth + 1, pointer && container.interactiveChildren);
			if (list.length > 0) node.children = list;
			if (more > 0) node.more = more;
		}
		return node;
	}

	/** A point on the stage where a click reaches `object`: its centre if nothing covers it, else the first of a 5 by 5 grid. */
	function reach(object:DisplayObject, stage:Stage, bounds:gx.math.Rectangle):Null<{x:Int, y:Int}> {
		var left = Math.max(0, bounds.x), top = Math.max(0, bounds.y);
		var right = Math.min(stage.stageWidth, bounds.x + bounds.width), bottom = Math.min(stage.stageHeight, bounds.y + bounds.height);
		if (right <= left || bottom <= top) return null;
		var points = [{x: Math.round(bounds.x + bounds.width / 2), y: Math.round(bounds.y + bounds.height / 2)}];
		for (row in 0...5) for (column in 0...5)
			points.push({x: Math.round(left + (right - left) * (column + 0.5) / 5), y: Math.round(top + (bottom - top) * (row + 0.5) / 5)});
		for (point in points) {
			var hit = stage.hitTest(point.x, point.y);
			while (hit != null && hit != object) hit = hit.parent;
			if (hit != null) return point;
		}
		return null;
	}

	function textOf(object:DisplayObject):Null<String> {
		if (Std.isOfType(object, gx.ui.TextInput)) {
			var input:gx.ui.TextInput = cast object;
			return input.displayAsPassword ? "[masked]" : Adapter.clip(input.text);
		}
		if (Std.isOfType(object, gx.text.TextField)) {
			var field:gx.text.TextField = cast object;
			return field.displayAsPassword ? "[masked]" : Adapter.clip(field.text);
		}
		if (Std.isOfType(object, gx.ui.Button)) return Adapter.clip((cast object : gx.ui.Button).text);
		if (Std.isOfType(object, gx.ui.Label)) return Adapter.clip((cast object : gx.ui.Label).text);
		if (Std.isOfType(object, gx.ui.BaseTextEditorControl)) return Adapter.clip((cast object : gx.ui.BaseTextEditorControl).text);
		return null;
	}
}
#end
