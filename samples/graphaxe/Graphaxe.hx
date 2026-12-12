package;

import gx.build.Define;
import gx.build.Project;
import gx.build.ProjectSpec;
import gx.build.ProjectSpec.AssetRule;
import gx.build.ProjectSpec.LibrarySpec;
import gx.utils.ScaleMode;
import gx.utils.StageAlign;

/** Built with `haxelib run graphaxe build windows`. lime-agent comes from its haxelib: `haxelib dev lime-agent` this checkout first. */
class Graphaxe {
	public static final project:ProjectSpec = Project
		.named("Main")
		.source("src")
		.library(LibrarySpec.haxelib("lime-agent"))
		// For the second window
		.define(Define.multiwindow())
		.identity("LimeAgentGraphaxe", "Lime Agent Graphaxe Sample")
		// Android needs a dotted application id.
		.packageName("org.limeagent.graphaxe")
		// A 450 Hz sine at half scale, 0.2 s long, for the audio tests
		.asset(AssetRule.copy("assets", "assets"))
		.window(function(window) {
			window.size(640, 400);
			window.background(0x26262E);
		})
		.graphaxe(function(runtime) {
			runtime.size(640, 400);
			runtime.scaleMode(ScaleMode.SHOW_ALL);
			runtime.stageAlign(StageAlign.TOP_LEFT);
		})
		.assetCatalog(function(catalog) {
			catalog.packageName("limeagentgraphaxe.assets");
		})
		.done();
}
