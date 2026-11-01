package;

import feathers.controls.Application;
import feathers.controls.Button;
import feathers.controls.Label;
import feathers.controls.LayoutGroup;
import feathers.controls.TextInput;
import feathers.events.TriggerEvent;
import feathers.layout.VerticalLayout;
import openfl.Lib;

/**
	A Feathers UI form, to check the OpenFL and Feathers adapters: tree, masking, clicks, typing, an uncaught error,
	and a dialog in a window of its own.
**/
class Main extends Application {
	public function new() {
		super();
		var layout = new VerticalLayout();
		layout.gap = 12;
		layout.setPadding(24);
		this.layout = layout;

		var title = new Label("Feathers sample");
		var name = new TextInput();
		name.name = "name";
		name.prompt = "Your name";
		var password = new TextInput();
		password.name = "password";
		password.displayAsPassword = true;
		password.text = "hunter2";
		var status = new Label("Not saved");
		status.name = "status";
		var save = new Button("Save");
		save.name = "save";
		save.addEventListener(TriggerEvent.TRIGGER, _ -> {
			status.text = 'Saved ${name.text}';
			trace(status.text);
		});
		var rename = new Button("Rename...");
		rename.name = "rename";
		rename.addEventListener(TriggerEvent.TRIGGER, _ -> openRename(status));
		var crash = new Button("Crash");
		crash.name = "crash";
		crash.addEventListener(TriggerEvent.TRIGGER, _ -> throw "feathers crash");
		for (control in [title, name, password, save, status, rename, crash]) addChild(control);
	}

	/** A native window with its own OpenFL stage, as an app opens a dialog on the desktop. OK renames and closes it. */
	static function openRename(status:Label):Void {
		var window = Lib.application.createWindow({title: "Rename", width: 320, height: 180, resizable: false});
		var root = new LayoutGroup();
		var layout = new VerticalLayout();
		layout.gap = 12;
		layout.setPadding(16);
		root.layout = layout;
		var field = new TextInput();
		field.name = "new-name";
		var ok = new Button("OK");
		ok.name = "ok";
		ok.addEventListener(TriggerEvent.TRIGGER, _ -> {
			status.text = 'Renamed to ${field.text}';
			trace(status.text);
			// Closed after this event, not while the window is still delivering it.
			Lib.application.onUpdate.add(_ -> window.close(), true);
		});
		for (control in [new Label("New name"), field, ok]) root.addChild(control);
		window.stage.addChild(root);
	}
}
