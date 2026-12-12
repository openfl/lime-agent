package;

import gx.GraphaxeConfig;
import gx.audio.PlaybackOptions;
import gx.display.Quad;
import gx.display.Sprite;
import gx.events.Event;
import gx.events.PointerEvent;
import gx.events.PointerPhase;
import gx.events.UncaughtErrorEvent;
import gx.runtime.GraphaxeRuntime;
import gx.runtime.Window;
import gx.text.TextField;
import gx.text.TextFormat;
import gx.ui.Button;
import gx.utils.Align;
import gx.utils.ScaleMode;
#if lime_agent
import limeagent.LimeAgent;
#end

/**
	A Graphaxe scene drawn the way a game draws one: cards made of quads and text, a pile to drop them on,
	one card partly under another, a decoration that lets clicks through, a hidden object and a button.
	Cards can be dragged; one dropped over the pile snaps onto it. A second window can be opened beside it.
**/
class Main extends Sprite {
	public static inline var PILE_X = 480;
	public static inline var PILE_Y = 40;

	var cards:Array<Card> = [];
	var pile:Quad;
	/** Thrown on the next frame, inside Graphaxe, which catches it. */
	var pendingError:Null<String>;
	var side:Null<Side>;
	#if lime_agent
	/** Frames in which the agent left another window as Graphaxe's current one than it found. */
	var windowSwaps = 0;
	#end

	public function new() {
		super();
		addEventListener(Event.ADDED_TO_STAGE, onAddedToStage);
		#if lime_agent
		LimeAgent.label = object -> Std.isOfType(object, Card) ? (cast object : Card).label : null;
		LimeAgent.addInfo("cards", () -> [for (card in cards) {name: card.name, label: card.label, x: card.x, y: card.y}]);
		LimeAgent.addCommand("throw_handled", _ -> pendingError = "sample handled error");
		LimeAgent.addCommand("crash", _ -> pendingError = "sample graphaxe crash");
		LimeAgent.addCommand("side", _ -> {
			side = new Side();
			return true;
		});
		LimeAgent.addInfo("side", () -> {presses: side == null ? 0 : side.presses, windowSwaps: windowSwaps});
		// The agent's turn each frame is an `onUpdate` listener at -100000; these run just before it and just after.
		var current:Window = null;
		lime.app.Application.current.onUpdate.add(_ -> current = Window.current, false, -99999);
		lime.app.Application.current.onUpdate.add(_ -> if (Window.current != current) windowSwaps++, false, -100001);
		// The tone as music at volume 0.5, looping; a known level for `audio`.
		LimeAgent.addCommand("tone", args -> {
			var audio = GraphaxeRuntime.current.audio;
			if (args != null && args.stop == true) audio.stopAll();
			else audio.load("assets/tone.wav", sound -> {
				var options = new PlaybackOptions();
				options.loops = -1;
				options.volume = 0.5;
				audio.playMusic(sound, options);
			}, error -> trace('tone: $error'));
			return true;
		});
		#end
	}

	function onAddedToStage(_):Void {
		removeEventListener(Event.ADDED_TO_STAGE, onAddedToStage);
		// The app handles one of the errors it throws; the other ends it.
		GraphaxeRuntime.current.addEventListener(UncaughtErrorEvent.UNCAUGHT_ERROR, event -> if (event.error.message == "sample handled error") event.handle());
		addEventListener(Event.ENTER_FRAME, _ -> if (pendingError != null) {
			var message = pendingError;
			pendingError = null;
			throw message;
		});
		addChild(new Quad(640, 400, 0x26262E));

		pile = new Quad(100, 130, 0x335533);
		pile.name = "pile";
		pile.x = PILE_X;
		pile.y = PILE_Y;
		addChild(pile);

		// The king lies over most of the ace, whose top edge stays visible.
		card("card AS", null, "A", 0xF0F0F0, 60, 60);
		card("card KH", null, "K", 0xCC2222, 80, 90);
		card(null, "queen", "Q", 0x2244CC, 240, 60);

		var shine = new Quad(24, 24, 0xFFFFFF);
		shine.name = "shine";
		shine.alpha = 0.3;
		shine.interactive = false;
		shine.x = 250;
		shine.y = 70;
		addChild(shine);

		var secret = new Quad(50, 50, 0xFF00FF);
		secret.name = "secret";
		secret.visible = false;
		addChild(secret);

		var reset = new Button("Reset");
		reset.name = "reset";
		reset.setSize(120, 36);
		reset.x = 480;
		reset.y = 320;
		reset.addEventListener(Event.TRIGGERED, _ -> {
			for (card in cards) card.home();
			trace("reset");
		});
		addChild(reset);
	}

	function card(label:Null<String>, name:Null<String>, rank:String, color:Int, x:Float, y:Float):Void {
		var card = new Card(label, rank, color, x, y);
		if (name != null) card.name = name;
		card.addEventListener(PointerEvent.POINTER, event -> drag(card, cast event));
		cards.push(card);
		addChild(card);
	}

	var grabX = 0.0;
	var grabY = 0.0;

	/**
		Every pointer on the card, not the first: a mouse left hovering over a card is one of them, and a finger that
		drags the card under it would otherwise go unheard.
	**/
	function drag(card:Card, event:PointerEvent):Void {
		for (pointer in event.getPointers(card)) dragWith(card, pointer);
	}

	function dragWith(card:Card, pointer:gx.events.Pointer):Void {
		switch pointer.phase {
			case PointerPhase.BEGAN:
				grabX = pointer.globalX - card.x;
				grabY = pointer.globalY - card.y;
			case PointerPhase.MOVED:
				card.x = pointer.globalX - grabX;
				card.y = pointer.globalY - grabY;
			case PointerPhase.ENDED:
				card.x = pointer.globalX - grabX;
				card.y = pointer.globalY - grabY;
				var cx = card.x + Card.WIDTH / 2, cy = card.y + Card.HEIGHT / 2;
				if (cx >= pile.x && cx < pile.x + pile.width && cy >= pile.y && cy < pile.y + pile.height) {
					card.x = PILE_X + 10;
					card.y = PILE_Y + 10;
					trace('${card.label != null ? card.label : card.name} on the pile');
				}
			default:
		}
	}
}

/** What the second window draws. Its stage is another size than the main one's, and the window is half as big again as its stage. */
class Side extends Sprite {
	public static inline var WIDTH = 300;
	public static inline var HEIGHT = 200;

	public var presses(default, null) = 0;

	public function new() {
		super();
		addChild(new Quad(WIDTH, HEIGHT, 0x553388));
		button("press", 20, () -> presses++);
		var config = new GraphaxeConfig(WIDTH, HEIGHT);
		config.scaleMode = ScaleMode.SHOW_ALL;
		var window = new Window(this, {title: "Side", width: 450, height: 300}, config);
		button("close", 160, window.close);
	}

	function button(name:String, x:Float, act:Void->Void):Void {
		var button = new Button(name);
		button.name = name;
		button.setSize(120, 36);
		button.x = x;
		button.y = 140;
		button.addEventListener(Event.TRIGGERED, _ -> act());
		addChild(button);
	}
}

/** A playing card: a coloured quad with its rank. The class name and label are what lime-agent's tree shows. */
class Card extends Sprite {
	public static inline var WIDTH = 80;
	public static inline var HEIGHT = 110;

	public var label(default, null):Null<String>;

	var startX:Float;
	var startY:Float;

	public function new(label:Null<String>, rank:String, color:Int, x:Float, y:Float) {
		super();
		this.label = label;
		startX = x;
		startY = y;
		addChild(new Quad(WIDTH, HEIGHT, color));
		var text = new TextField(30, 24, rank, new TextFormat("", 18, 0x101010, Align.LEFT, Align.TOP));
		text.x = 6;
		text.y = 4;
		addChild(text);
		home();
	}

	public function home():Void {
		x = startX;
		y = startY;
	}
}
