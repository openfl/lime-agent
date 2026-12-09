package limeagent;

#if lime_agent_active
import haxe.ds.ObjectMap;
import haxe.ds.Vector;
import lime.media.AudioBuffer;
import lime.media.AudioSource;
import limeagent.Adapter.AudioTrack;
import limeagent.net.Request;

private class Entry {
	public var source:AudioSource;
	public var id:Int;
	public var paused = false;

	public function new(source:AudioSource, id:Int) {
		this.source = source;
		this.id = id;
	}
}

/** One voice's readings over a sampling window, one slot per sample. */
private class Series {
	public var last:Dynamic;
	public var rms:Array<Null<Float>> = [];
	public var peak:Array<Null<Float>> = [];

	public function new() {}
}

private class Sampler {
	public var request:Request;
	public var windowMs:Int;
	public var durationMs:Int;
	public var rateHz:Int;
	public var started:Float;
	public var next:Float;
	public var times:Array<Int> = [];
	public var totalRms:Array<Float> = [];
	public var totalPeak:Array<Float> = [];
	public var voices:Map<Int, Series> = new Map();
	public var order:Array<Int> = [];

	public function new(request:Request, windowMs:Int, durationMs:Int, rateHz:Int) {
		this.request = request;
		this.windowMs = windowMs;
		this.durationMs = durationMs;
		this.rateHz = rateHz;
		started = next = Agent.now();
	}
}

/**
	What an app is playing, for the `audio` op. Every Lime `AudioSource` is noted when it starts playing and dropped
	when it stops, completes or is disposed (the setup macro adds the calls), so OpenFL, Flixel and Graphaxe sound is
	covered through the sources they play. Levels are measured from the source's decoded samples just behind its play
	cursor, times its gain: what it is sending to the mixer now, not what the device outputs after the system volume.
**/
@:access(limeagent.Agent)
class Audio {
	/** -60 dBFS: below this a reading counts as silent. */
	public static inline var SILENT = 0.001;
	static inline var MAX_TRACKED = 256;
	/** The rate voices are mixed at for the total. */
	static inline var MIX_RATE = 24000;

	static var entries:Array<Entry> = [];
	static var nextId = 1;
	static var samplers:Array<Sampler> = [];

	/** Called first thing in `AudioSource.play`, `pause`, `stop` and `dispose`. */
	public static function notify(source:AudioSource, call:String):Void {
		if (!Agent.watching()) return;
		var entry = find(source);
		switch call {
			case "play":
				if (entry != null) entry.paused = false;
				else {
					entries.push(new Entry(source, nextId++));
					// A source the app dropped while paused, without disposing it, would otherwise be kept forever.
					if (entries.length > MAX_TRACKED) {
						var idle = entries.filter(e -> e.paused);
						entries.remove(idle.length > 0 ? idle[0] : entries[0]);
					}
				}
			case "pause":
				if (entry != null) entry.paused = true;
			default:
				if (entry != null) entries.remove(entry);
		}
	}

	/** The voices now, each with its level over the last `windowMs`, and their mix. */
	public static function snapshot(windowMs:Int):Dynamic {
		prune();
		var tracks = annotations();
		var names:Null<ObjectMap<AudioBuffer, String>> = null;
		var size = Std.int(windowMs * MIX_RATE / 1000);
		var left = new Vector<Float>(size), right = new Vector<Float>(size);
		for (i in 0...size) left[i] = right[i] = 0;
		var voices:Array<Dynamic> = [], playing = 0, measured = 0, unmeasured = 0;
		for (entry in entries) {
			var source = entry.source, buffer = source.buffer;
			var track = tracks.get(source);
			var sounding = !entry.paused && isPlaying(source);
			var gain = read(() -> source.gain, 1.0), pitch = read(() -> source.pitch, 1.0);
			var voice:Dynamic = {
				id: entry.id,
				kind: track != null ? track.adapter : "lime",
				playing: sounding,
				paused: entry.paused,
				positionMs: read(() -> source.currentTime, 0),
				lengthMs: read(() -> source.length, 0),
				loops: read(() -> source.loops, 0),
				gain: round(gain),
				pitch: round(pitch)
			};
			if (track != null && track.track.name != null) voice.name = track.track.name;
			else {
				if (names == null) names = cachedNames();
				if (buffer != null && names.exists(buffer)) voice.name = names.get(buffer);
			}
			if (track != null && track.track.group != null) voice.group = track.track.group;
			if (track != null && track.track.volume != null) voice.volume = round(track.track.volume);
			if (buffer != null) {
				voice.sampleRate = buffer.sampleRate;
				voice.channels = buffer.channels;
			}
			if (!sounding) voice.level = level(0, 0);
			else {
				playing++;
				var range = window(source, windowMs);
				if (range == null) {
					voice.level = null;
					voice.unmeasured = buffer == null ? "no buffer" : buffer.data == null ? "streamed: no decoded samples to read" : "unsupported sample format";
					unmeasured++;
				} else {
					voice.level = measure(buffer, range.start, range.count, gain, range.step, left, right);
					measured++;
				}
			}
			voices.push(voice);
		}
		var sum = 0.0, peak = 0.0;
		for (i in 0...size) {
			sum += left[i] * left[i] + right[i] * right[i];
			peak = Math.max(peak, Math.max(Math.abs(left[i]), Math.abs(right[i])));
		}
		var total:Dynamic = level(measured == 0 ? 0 : Math.sqrt(sum / (size * 2)), peak);
		total.playing = playing;
		total.unmeasured = unmeasured;
		return {windowMs: windowMs, voices: voices, total: total};
	}

	/** Answers `request` after `durationMs`, with a reading every 1/`rateHz` s; the app keeps running meanwhile. */
	public static function sample(request:Request, windowMs:Int, durationMs:Int, rateHz:Int):Void {
		var sampler = new Sampler(request, windowMs, durationMs, rateHz);
		samplers.push(sampler);
		take(sampler);
	}

	/** Once per frame. */
	public static function pump():Void {
		if (samplers.length == 0) return;
		var now = Agent.now();
		for (sampler in samplers.copy()) {
			// The caller gave up: stop reading for it.
			if (!sampler.request.waiting()) {
				samplers.remove(sampler);
				continue;
			}
			if (Agent.isSensitive()) {
				samplers.remove(sampler);
				Agent.refuse(sampler.request, 423, "sensitive", "The app became sensitive; sampling stopped.");
				continue;
			}
			var done = now - sampler.started >= sampler.durationMs / 1000;
			if (now >= sampler.next || done) take(sampler);
			if (done) {
				samplers.remove(sampler);
				Agent.ok(sampler.request, finish(sampler));
			}
		}
	}

	static function take(sampler:Sampler):Void {
		var now = Agent.now();
		var reading = snapshot(sampler.windowMs);
		var slot = sampler.times.length;
		sampler.times.push(Math.round((now - sampler.started) * 1000));
		sampler.totalRms.push(reading.total.rms);
		sampler.totalPeak.push(reading.total.peak);
		for (voice in (reading.voices : Array<Dynamic>)) {
			var series = sampler.voices.get(voice.id);
			if (series == null) {
				series = new Series();
				sampler.voices.set(voice.id, series);
				sampler.order.push(voice.id);
			}
			while (series.rms.length < slot) {
				series.rms.push(null);
				series.peak.push(null);
			}
			series.last = voice;
			series.rms.push(voice.level == null ? null : voice.level.rms);
			series.peak.push(voice.level == null ? null : voice.level.peak);
		}
		// Steady spacing from the start, so a slow frame does not shift every later reading.
		sampler.next = sampler.started + sampler.times.length / sampler.rateHz;
	}

	static function finish(sampler:Sampler):Dynamic {
		var count = sampler.times.length;
		var voices:Array<Dynamic> = [];
		var current = [for (entry in entries) entry.id];
		for (id in sampler.order) {
			var series = sampler.voices.get(id);
			while (series.rms.length < count) {
				series.rms.push(null);
				series.peak.push(null);
			}
			var voice:Dynamic = series.last;
			if (current.indexOf(id) < 0) voice.ended = true;
			voice.series = {rms: series.rms, peak: series.peak};
			voice.over = summary(series.rms, series.peak);
			voices.push(voice);
		}
		var total:Dynamic = summary([for (value in sampler.totalRms) (value : Null<Float>)], [for (value in sampler.totalPeak) (value : Null<Float>)]);
		total.rms = sampler.totalRms;
		total.peak = sampler.totalPeak;
		return {
			windowMs: sampler.windowMs,
			durationMs: sampler.durationMs,
			rateHz: sampler.rateHz,
			samples: count,
			times: sampler.times,
			voices: voices,
			total: total
		};
	}

	/** Mean and highest RMS, highest peak and the share of readings below -60 dBFS, over the readings taken. */
	static function summary(rms:Array<Null<Float>>, peak:Array<Null<Float>>):Dynamic {
		var sum = 0.0, high = 0.0, top = 0.0, silent = 0, count = 0;
		for (i in 0...rms.length) {
			var value = rms[i];
			if (value == null) continue;
			count++;
			sum += value;
			high = Math.max(high, value);
			if (peak[i] != null) top = Math.max(top, peak[i]);
			if (value < SILENT) silent++;
		}
		if (count == 0) return {readings: 0};
		return {readings: count, meanRms: round(sum / count), maxRms: round(high), maxPeak: round(top), silent: round(silent / count)};
	}

	// Sources

	static function find(source:AudioSource):Null<Entry> {
		for (entry in entries) if (entry.source == source) return entry;
		return null;
	}

	/** Drops sources that stopped or completed without a call the macro sees (a natural end, a lost device). */
	static function prune():Void {
		entries = entries.filter(entry -> entry.paused || isPlaying(entry.source));
	}

	/** Lime's own flag on native targets; a backend without one counts as playing until it is paused or stopped. */
	static function isPlaying(source:AudioSource):Bool {
		var backend = Reflect.field(source, "__backend");
		var playing:Dynamic = backend == null ? null : Reflect.field(backend, "playing");
		return Std.isOfType(playing, Bool) ? playing : true;
	}

	/** What the adapters know about the sources they play through, with the adapter's name. */
	static function annotations():ObjectMap<AudioSource, {adapter:String, track:AudioTrack}> {
		var map = new ObjectMap<AudioSource, {adapter:String, track:AudioTrack}>();
		for (adapter in Agent.adapters) {
			var tracks = try adapter.audio() catch (_:Dynamic) null;
			if (tracks != null) for (track in tracks) if (track.source != null) map.set(track.source, {adapter: adapter.name, track: track});
		}
		return map;
	}

	/** Asset ids of the buffers in Lime's and OpenFL's asset caches, for sources no adapter names. */
	static function cachedNames():ObjectMap<AudioBuffer, String> {
		var names = new ObjectMap<AudioBuffer, String>();
		try {
			var audio = lime.utils.Assets.cache.audio;
			if (audio != null) for (id => buffer in audio) if (buffer != null) names.set(buffer, id);
		} catch (_:Dynamic) {}
		// OpenFL, when the app has it: found by name, so lime-agent needs no OpenFL to compile.
		try {
			var assets = Type.resolveClass("openfl.utils.Assets");
			var cache = assets == null ? null : Reflect.field(assets, "cache");
			var sounds:haxe.Constraints.IMap<String, Dynamic> = cache == null ? null : Reflect.field(cache, "sound");
			if (sounds != null) for (id in sounds.keys()) {
				var buffer:Dynamic = Reflect.field(sounds.get(id), "__buffer");
				if (Std.isOfType(buffer, AudioBuffer) && !names.exists(buffer)) names.set(buffer, id);
			}
		} catch (_:Dynamic) {}
		return names;
	}

	// Levels

	/** The frames to read: `windowMs` of playback ending at the cursor, or starting at the beginning when it is nearer. */
	static function window(source:AudioSource, windowMs:Int):Null<{start:Int, count:Int, step:Float}> {
		var buffer = source.buffer;
		if (buffer == null || buffer.data == null || buffer.channels <= 0 || buffer.sampleRate <= 0) return null;
		var bytes = sampleBytes(buffer);
		if (bytes == 0) return null;
		var frames = Std.int(buffer.data.length / (bytes * buffer.channels));
		var pitch = read(() -> source.pitch, 1.0);
		if (!(pitch > 0)) pitch = 1;
		// Lime's offset and current time are both milliseconds.
		var cursor = Math.round((source.offset + read(() -> source.currentTime, 0)) * buffer.sampleRate / 1000);
		var count = Std.int(Math.max(1, Math.round(windowMs * buffer.sampleRate * pitch / 1000)));
		var start = Std.int(Math.max(0, Math.min(cursor, frames) - count));
		if (start + count > frames) count = frames - start;
		if (count <= 0) return null;
		return {start: start, count: count, step: buffer.sampleRate * pitch / MIX_RATE};
	}

	/** RMS and peak over every channel of `count` frames from `start`, times `gain`; also adds the frames into the mix. */
	static function measure(buffer:AudioBuffer, start:Int, count:Int, gain:Float, step:Float, left:Vector<Float>, right:Vector<Float>):Dynamic {
		var channels = buffer.channels, sum = 0.0, peak = 0.0;
		for (frame in start...start + count) for (channel in 0...channels) {
			var value = sampleAt(buffer, frame, channel);
			sum += value * value;
			var magnitude = Math.abs(value);
			if (magnitude > peak) peak = magnitude;
		}
		// The mix reads the same frames on the mix's grid; it ends where the window ends, as every voice's does.
		var size = left.length, last = start + count - 1;
		for (i in 0...size) {
			var frame = last - Std.int((size - 1 - i) * step);
			if (frame < start) continue;
			var l = sampleAt(buffer, frame, 0) * gain;
			var r = channels > 1 ? sampleAt(buffer, frame, 1) * gain : l;
			left[i] += l;
			right[i] += r;
		}
		return level(Math.sqrt(sum / (count * channels)) * gain, peak * gain);
	}

	static function sampleAt(buffer:AudioBuffer, frame:Int, channel:Int):Float {
		var bytes = sampleBytes(buffer);
		var o = (frame * buffer.channels + channel) * bytes;
		return switch bytes {
			// 8-bit PCM is unsigned; 16 and 24-bit are signed little-endian; 32-bit is float, as Lime hands it to OpenAL
			case 1: (byte(buffer, o) - 128) / 128.0;
			case 2:
				var v = byte(buffer, o) | (byte(buffer, o + 1) << 8);
				(v >= 32768 ? v - 65536 : v) / 32768.0;
			case 3:
				var v = byte(buffer, o) | (byte(buffer, o + 1) << 8) | (byte(buffer, o + 2) << 16);
				(v >= 0x800000 ? v - 0x1000000 : v) / 8388608.0;
			default: haxe.io.FPHelper.i32ToFloat(byte(buffer, o) | (byte(buffer, o + 1) << 8) | (byte(buffer, o + 2) << 16) | (byte(buffer, o + 3) << 24));
		}
	}

	/** As an `Int`: `UInt8Array` reads `UInt`, whose arithmetic would make a negative sample a huge positive one. */
	static inline function byte(buffer:AudioBuffer, index:Int):Int {
		return buffer.data[index];
	}

	static function sampleBytes(buffer:AudioBuffer):Int {
		return switch buffer.bitsPerSample {
			case 8: 1;
			case 16: 2;
			case 24: 3;
			case 32: 4;
			default: 0;
		}
	}

	/** Linear RMS and peak (1 is full scale), with the same in dBFS; a silent reading has no dB value. */
	static function level(rms:Float, peak:Float):Dynamic {
		return {rms: round(rms), peak: round(peak), rmsDb: db(rms), peakDb: db(peak)};
	}

	static function db(value:Float):Null<Float> {
		return value <= 0.000001 ? null : Math.round(20 * Math.log(value) / Math.log(10) * 10) / 10;
	}

	static function round(value:Float):Float {
		return Math.round(value * 100000) / 100000;
	}

	static function read<T>(get:Void->T, fallback:T):T {
		return try get() catch (_:Dynamic) fallback;
	}
}
#end
