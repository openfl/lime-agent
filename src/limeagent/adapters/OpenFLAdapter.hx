package limeagent.adapters;

#if openfl
import limeagent.Adapter;
import openfl.Lib;
import openfl.display.DisplayObject;
import openfl.display.DisplayObjectContainer;
import openfl.display.SimpleButton;
import openfl.display.Sprite;
import openfl.display.Stage;
import openfl.events.UncaughtErrorEvent;
import openfl.text.TextField;

/**
	The OpenFL display list of a window's stage. Uninteresting containers are flattened away so the tree stays short.
	Every window the app opens with `Lib.application.createWindow` has its own stage, so each is described on its own.
**/
@:access(openfl.display.DisplayObject)
class OpenFLAdapter extends Adapter {
	public function new(name = "openfl") {
		super(name);
	}

	override public function handles(target:lime.ui.Window):Bool {
		return stageOf(target) != null;
	}

	function stage():Null<Stage> {
		return stageOf(window);
	}

	static function stageOf(target:Null<lime.ui.Window>):Null<Stage> {
		if (target != null && Std.isOfType(target, openfl.display.Window)) return (cast target : openfl.display.Window).stage;
		if (target != null && target != Lib.application.window) return null;
		return Lib.current == null ? null : Lib.current.stage;
	}

	override public function active():Bool {
		return stage() != null;
	}

	override public function install():Void {
		Lib.current.loaderInfo.uncaughtErrorEvents.addEventListener(UncaughtErrorEvent.UNCAUGHT_ERROR,
			(event:UncaughtErrorEvent) -> Agent.recordError(event.error, haxe.CallStack.exceptionStack(), false));
	}

	override public function viewSize():Null<{width:Int, height:Int}> {
		var stage = stage();
		return stage == null ? null : {width: stage.stageWidth, height: stage.stageHeight};
	}

	@:access(openfl.display.Stage)
	override public function requestRender():Void {
		var stage = stage();
		if (stage != null) stage.__renderDirty = true;
	}

	override public function tree(options:TreeOptions):Null<Array<TreeNode>> {
		var stage = stage();
		if (stage == null) return null;
		var nodes = [];
		visit(stage, stage, nodes, options, 0);
		return nodes;
	}

	/**
		Lists `object` into `out`, or only its children when it says nothing of its own. Returns the children the limits
		left out that belong to the nearest listed ancestor, since a flattened object has no line to count them on.
	**/
	function visit(object:DisplayObject, stage:Stage, out:Array<TreeNode>, options:TreeOptions, depth:Int):Int {
		var node = describe(object, stage);
		var children = [], more = 0;
		if (descend(object) && Std.isOfType(object, DisplayObjectContainer)) {
			var container:DisplayObjectContainer = cast object;
			for (i in 0...container.numChildren) {
				var child = container.getChildAt(i);
				if (!child.visible && !options.includeHidden) continue;
				if (options.full() || options.tooDeep(depth)) more++;
				else more += visit(child, stage, children, options, depth + 1);
			}
		}
		if (node == null) {
			for (child in children) out.push(child);
			return more;
		}
		if (!object.visible) node.hidden = true;
		if (children.length > 0) node.children = children;
		if (more > 0) node.more = more;
		options.count++;
		out.push(node);
		return 0;
	}

	/** Null for objects with no text, no name, no label and no sign of being clickable; their children are kept. */
	function describe(object:DisplayObject, stage:Stage):Null<TreeNode> {
		var text = textOf(object);
		var name = Adapter.meaningfulName(object.name);
		var label = Adapter.labelOf(object);
		var enabled = enabledOf(object);
		if (text == null && name == null && label == null && enabled == null && !interactive(object)) return null;
		var bounds = object.getBounds(stage);
		var node:TreeNode = {kind: Adapter.shortKind(object), x: Math.round(bounds.x), y: Math.round(bounds.y),
			width: Math.round(bounds.width), height: Math.round(bounds.height)};
		if (name != null) node.name = name;
		if (label != null) node.label = label;
		if (text != null) node.text = text;
		if (enabled != null) node.enabled = enabled;
		if (stage.focus == object) node.focused = true;
		// Whether a click reaches it, for what can be clicked and for text, which is what an agent finds a control by.
		if (object.visible && (text != null || interactive(object))) {
			var at = reach(object, stage, node);
			if (at == null) node.covered = true;
			else if (at.x != node.x + Math.round(node.width / 2) || at.y != node.y + Math.round(node.height / 2)) node.at = at;
		}
		return node;
	}

	/**
		A point on the stage where a click reaches `object`: its centre if nothing covers it, else the first of a 5 by 5
		grid. Each point goes through the hit test OpenFL routes a real click with, which honours scrollRect and masks,
		so a row scrolled out of its list is covered. A click taken by a container with `mouseChildren` off reaches the
		children it is taken for: a button's label is clicked by clicking the button.
	**/
	function reach(object:DisplayObject, stage:Stage, node:TreeNode):Null<{x:Int, y:Int}> {
		var left = Math.max(0, node.x), top = Math.max(0, node.y);
		var right = Math.min(stage.stageWidth, node.x + node.width), bottom = Math.min(stage.stageHeight, node.y + node.height);
		if (right <= left || bottom <= top) return null;
		var points = [{x: node.x + Math.round(node.width / 2), y: node.y + Math.round(node.height / 2)}];
		for (row in 0...5) for (column in 0...5)
			points.push({x: Math.round(left + (right - left) * (column + 0.5) / 5), y: Math.round(top + (bottom - top) * (row + 0.5) / 5)});
		for (point in points) {
			var stack:Array<DisplayObject> = [];
			if (!stage.__hitTest(point.x, point.y, true, stack, true, stage) || stack.length == 0) continue;
			var target = stack[stack.length - 1];
			var hit = target;
			while (hit != null && hit != object) hit = hit.parent;
			if (hit != null) return point;
			if (Std.isOfType(target, DisplayObjectContainer)) {
				var container:DisplayObjectContainer = cast target;
				if (!container.mouseChildren && container.contains(object)) return point;
			}
		}
		return null;
	}

	function textOf(object:DisplayObject):Null<String> {
		if (!Std.isOfType(object, TextField)) return null;
		var field:TextField = cast object;
		return field.displayAsPassword ? "[masked]" : Adapter.clip(field.text);
	}

	function enabledOf(object:DisplayObject):Null<Bool> {
		return Std.isOfType(object, SimpleButton) ? (cast object : SimpleButton).enabled : null;
	}

	function interactive(object:DisplayObject):Bool {
		return Std.isOfType(object, SimpleButton) || (Std.isOfType(object, Sprite) && (cast object : Sprite).buttonMode);
	}

	function descend(object:DisplayObject):Bool {
		return true;
	}
}
#end
