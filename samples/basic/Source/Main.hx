package;

import lime.app.Application;
import lime.graphics.RenderContext;
import lime.media.AudioBuffer;
import lime.media.AudioSource;
import lime.utils.UInt8Array;
import lime.ui.KeyCode;
import lime.ui.KeyModifier;
import lime.ui.MouseButton;
import lime.ui.MouseWheelMode;
import lime.ui.Touch;
#if lime_agent
import limeagent.Adapter;
import limeagent.LimeAgent;
#end

/**
	A plain Lime app, no framework, that exercises every lime-agent endpoint: a button that counts clicks, a chip
	to drag, a bar that grows with typed text, keys for busy, sensitive, errors and a crash.
**/
class Main extends Application {
	public static inline var BUTTON_X = 40;
	public static inline var BUTTON_Y = 40;
	public static inline var BUTTON_W = 200;
	public static inline var BUTTON_H = 80;
	public static inline var BAR_Y = 160;
	public static inline var CHIP_SIZE = 40;

	public var clicks = 0;
	public var typed = "";
	public var lastKey = "";
	public var wheel = 0.0;
	public var chipX = 300.0;
	public var chipY = 240.0;
	/** The pointer events of the last drag of the chip, in order: "down x,y", "move x,y"..., "up x,y". */
	public var drag:Array<String> = [];
	/** Each finger event, in window coordinates: "start 0 x,y", "move 0 x,y", "end 0 x,y". */
	public var touches:Array<String> = [];

	var dragging = false;
	var grabX = 0.0;
	var grabY = 0.0;

	/** A 441 Hz sine at half scale, played at gain 0.2, and a buffer of silence: known levels for `audio`. */
	var tone:Null<AudioSource>;
	var silence:Null<AudioSource>;

	var busyUntil = 0.0;
	var sensitiveUntil = 0.0;

	public function new() {
		super();
		#if lime_agent
		LimeAgent.busy = () -> haxe.Timer.stamp() < busyUntil;
		LimeAgent.sensitive = () -> haxe.Timer.stamp() < sensitiveUntil;
		LimeAgent.addInfo("clicks", () -> clicks);
		LimeAgent.addInfo("typed", () -> typed);
		LimeAgent.addInfo("lastKey", () -> lastKey);
		LimeAgent.addInfo("wheel", () -> wheel);
		LimeAgent.addInfo("chip", () -> {x: chipX, y: chipY});
		LimeAgent.addInfo("drag", () -> drag);
		LimeAgent.addInfo("touches", () -> touches);
		LimeAgent.addCommand("reset", _ -> {
			clicks = 0;
			typed = "";
			return {clicks: clicks};
		});
		LimeAgent.addCommand("audio", args -> {
			switch args == null ? null : args.action {
				case "play":
					if (tone == null) {
						tone = new AudioSource(pcm16(44100, i -> 0.5 * Math.sin(2 * Math.PI * 441 * i / 44100)), 0, null, 1000);
						tone.gain = 0.2;
						silence = new AudioSource(pcm16(44100, _ -> 0), 0, null, 1000);
					}
					tone.play();
					silence.play();
				case "pause": silence.pause();
				case "stop":
					if (tone != null) tone.stop();
					if (silence != null) silence.stop();
				default: throw "action must be play, pause or stop.";
			}
			return {action: args.action};
		});
		LimeAgent.addAdapter(new SampleAdapter(this));
		#end
	}

	/** One second of mono 16-bit sound at 44.1 kHz from a function of the frame index. */
	static function pcm16(frames:Int, wave:Int->Float):AudioBuffer {
		var data = new UInt8Array(frames * 2);
		for (i in 0...frames) {
			var value = Math.round(wave(i) * 32767) & 0xFFFF;
			data[i * 2] = value & 0xFF;
			data[i * 2 + 1] = value >> 8;
		}
		var buffer = new AudioBuffer();
		buffer.bitsPerSample = 16;
		buffer.channels = 1;
		buffer.sampleRate = 44100;
		buffer.data = data;
		return buffer;
	}

	override public function onMouseDown(x:Float, y:Float, button:MouseButton):Void {
		if (button == LEFT && x >= BUTTON_X && x < BUTTON_X + BUTTON_W && y >= BUTTON_Y && y < BUTTON_Y + BUTTON_H) {
			clicks++;
			trace("clicked " + clicks);
		}
		if (button == LEFT && x >= chipX && x < chipX + CHIP_SIZE && y >= chipY && y < chipY + CHIP_SIZE) {
			dragging = true;
			grabX = x - chipX;
			grabY = y - chipY;
			drag = ['down ${Math.round(x)},${Math.round(y)}'];
		}
	}

	override public function onMouseMove(x:Float, y:Float):Void {
		if (!dragging) return;
		chipX = x - grabX;
		chipY = y - grabY;
		drag.push('move ${Math.round(x)},${Math.round(y)}');
	}

	override public function onMouseUp(x:Float, y:Float, button:MouseButton):Void {
		if (!dragging || button != LEFT) return;
		dragging = false;
		chipX = x - grabX;
		chipY = y - grabY;
		drag.push('up ${Math.round(x)},${Math.round(y)}');
	}

	override public function onTouchStart(touch:Touch):Void {
		touches.push(describeTouch("start", touch));
	}

	override public function onTouchMove(touch:Touch):Void {
		touches.push(describeTouch("move", touch));
	}

	override public function onTouchEnd(touch:Touch):Void {
		touches.push(describeTouch("end", touch));
	}

	/** Lime gives a finger's position as a fraction of the window. */
	function describeTouch(kind:String, touch:Touch):String {
		return '$kind ${touch.id} ${Math.round(touch.x * window.width)},${Math.round(touch.y * window.height)}';
	}

	override public function onMouseWheel(deltaX:Float, deltaY:Float, deltaMode:MouseWheelMode):Void {
		wheel += deltaY;
	}

	override public function onTextInput(text:String):Void {
		typed += text;
	}

	override public function onKeyDown(key:KeyCode, modifier:KeyModifier):Void {
		lastKey = (modifier.ctrlKey ? "ctrl+" : "") + (modifier.shiftKey ? "shift+" : "") + Std.string(key);
		switch key {
			case BACKSPACE: typed = typed.substr(0, typed.length - 1);
			case F2: busyUntil = haxe.Timer.stamp() + 0.5;
			case F3: sensitiveUntil = haxe.Timer.stamp() + 1.5;
			case F4:
				#if lime_agent
				LimeAgent.reportError("sample reported error");
				#end
			case F5: lime.utils.Log.warn("sample warning");
			case F12: throw "sample crash";
			default:
		}
	}

	override public function render(context:RenderContext):Void {
		switch context.type {
			case OPENGL, OPENGLES, WEBGL:
				var gl = context.webgl;
				var scale = window.scale, height = Math.round(window.height * scale);
				gl.clearColor(0.15, 0.15, 0.18, 1);
				gl.clear(gl.COLOR_BUFFER_BIT);
				gl.enable(gl.SCISSOR_TEST);
				function rect(x:Float, y:Float, w:Float, h:Float, r:Float, g:Float, b:Float) {
					if (w <= 0) return;
					gl.scissor(Math.round(x * scale), height - Math.round((y + h) * scale), Math.round(w * scale), Math.round(h * scale));
					gl.clearColor(r, g, b, 1);
					gl.clear(gl.COLOR_BUFFER_BIT);
				}
				// Blue for an even number of clicks, orange for odd.
				if (clicks % 2 == 0) rect(BUTTON_X, BUTTON_Y, BUTTON_W, BUTTON_H, 0, 0.4, 1) else rect(BUTTON_X, BUTTON_Y, BUTTON_W, BUTTON_H, 1, 0.5, 0);
				rect(BUTTON_X, BAR_Y, Math.min(typed.length * 10, 500), 20, 0, 0.8, 0.2);
				rect(chipX, chipY, CHIP_SIZE, CHIP_SIZE, 0.6, 0.2, 0.8);
				gl.disable(gl.SCISSOR_TEST);
			default:
		}
	}
}

#if lime_agent
/** A plain Lime app has no display list, so it describes its own controls. */
class SampleAdapter extends Adapter {
	var main:Main;

	public function new(main:Main) {
		super("sample");
		this.main = main;
	}

	override public function tree(options:TreeOptions):Null<Array<TreeNode>> {
		var s = main.window.scale;
		function px(v:Float) return Math.round(v * s);
		options.count += 3;
		return [
			{kind: "Button", name: "counter", text: 'Clicked ${main.clicks}', x: px(Main.BUTTON_X), y: px(Main.BUTTON_Y), width: px(Main.BUTTON_W),
				height: px(Main.BUTTON_H), enabled: true},
			{kind: "TextInput", name: "typed", text: main.typed, x: px(Main.BUTTON_X), y: px(Main.BAR_Y), width: px(500), height: px(20), focused: true},
			{kind: "Chip", name: "chip", x: px(main.chipX), y: px(main.chipY), width: px(Main.CHIP_SIZE), height: px(Main.CHIP_SIZE)}
		];
	}
}
#end
