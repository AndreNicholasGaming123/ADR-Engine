package notefixer;

// NoteFixer: single-module merge of the active Haxe implementation.
// All helper classes below are secondary types in the NoteFixer module.
import backend.ChartJsonStream;
import backend.ClientPrefs;
import backend.Song;
import flixel.FlxBasic;
import flixel.FlxG;
import flixel.graphics.FlxGraphic;
import flixel.graphics.frames.FlxFrame;
import flixel.graphics.tile.FlxDrawQuadsItem;
import flixel.math.FlxMatrix;
import flixel.math.FlxRect;
import haxe.io.Bytes;
import objects.Character;
import objects.Note;
import openfl.Vector;
import openfl.display.BitmapData;
import openfl.geom.ColorTransform;
import openfl.geom.Rectangle;
import openfl.utils.ByteArray;
import states.PlayState;


// -----------------------------------------------------------------------------
// Merged from: NoteFixer.hx
// -----------------------------------------------------------------------------

// no Note objects in here, they were too slow lmao
class NoteFixer
{
	static var SINGS:Array<String> = ['singLEFT', 'singDOWN', 'singUP', 'singRIGHT'];

	public static var cache:BinCache;

	// unsaved editor charts play straight from memory
	public static var memEntry:CacheEntry = null;
	public static var stash:Array<Array<Dynamic>> = null;
	static var pending:Dynamic = null;
	// the editor keeps its notes packed, this adds them to the builder
	static var pendingMore:NoteBuilder->Void = null;

	public var store:NoteStore;
	public var layer:NoteFixerLayer;

	public var chartNotesPassed:Float = 0;
	public var oppChartNotesPassed:Float = 0;
	public var chartNPS:Float = 0;
	public var oppChartNPS:Float = 0;
	public var chartMaxNPS:Float = 0;
	public var oppChartMaxNPS:Float = 0;

	var game:PlayState;
	var seen:Array<Float> = [];
	var statsTxt:FlxText;

	// first note nobody judged yet per lane (block, index)
	var curB:Array<Int> = [];
	var curI:Array<Int> = [];
	var holdEnd:Array<Float> = [];
	var skipBefore:Float = Math.NEGATIVE_INFINITY;
	var pl:LaneData;
	var wasBot:Bool;

	public static function threads():Int
	{
		if(ClientPrefs.data.noteLoadThreads > 0) return ClientPrefs.data.noteLoadThreads;
		var n:Null<Int> = Std.parseInt(Sys.getEnv('NUMBER_OF_PROCESSORS'));
		if (n == null || n < 1) n = 4;
		return n > 16 ? 16 : n;
	}

	// each song gets its own cache: data/<song>/<song>-cache.adrc
	public static function cacheFor(chart:String):BinCache
	{
		var dir:String = haxe.io.Path.directory(AdrChart.diskPath(chart).split('\\').join('/'));
		if(dir.length > 0 && !sys.FileSystem.exists(dir)) sys.FileSystem.createDirectory(dir);
		var file:String = (dir.length > 0 ? dir + '/' : '') + haxe.io.Path.withoutDirectory(dir) + '-cache.adrc';
		if(cache == null || cache.path != file) cache = new BinCache(file);
		return cache;
	}

	// builds the cache, fine to run off the main thread
	public static function prepare(path:String)
	{
		var file:String = path.split('\\').join('/');
		var files:Array<String> = ClientPrefs.data.runSplitCharts ? ChartLoader.splitFiles(file) : [file];
		// file name only, move the folder around all you want
		var key:String = haxe.io.Path.withoutDirectory(file).toLowerCase() + (files.length > 1 ? '|layered' : '');
		return ChartLoader.entryFor(cacheFor(file), key, files, threads());
	}

	// yoink the notes so playstate doesnt make a Note for every single one
	public static function fromEditor(song:Dynamic, ?more:NoteBuilder->Void)
	{
		pendingMore = more;
		var secs:Array<Dynamic> = song.notes;
		stash = [];
		for (sec in secs) {
			stash.push(sec.sectionNotes);
			sec.sectionNotes = [];
		}
		pending = song;
		memEntry = null;
	}

	public static inline function hasPending():Bool
		return pending != null;

	// loading screen thread goes brrr
	public static function buildPending()
	{
		var song:Dynamic = pending;
		pending = null;
		if(song == null) return;
		// no folder yet?? use the one it'll get
		var where:String = Song.chartPath;
		if(where == null) where = Paths.getSharedPath('data/' + Paths.formatToSongPath(Std.string(song.song)) + '/chart.json');
		var c:BinCache = cacheFor(where);
		var r = ChartLoader.fromSong(song, stash, pendingMore);
		if(r.meta.customTypes) throw 'custom note types require the standard Note renderer';
		pendingMore = null;
		ChartLoader.status = 'making cache';
		memEntry = c.store('editor-chart', Std.string(Date.now().getTime()), r.meta, r.builder, threads());
		ChartLoader.status = null;
	}

	// give the notes back, or pass null and forget about them
	public static function giveBack(song:Dynamic)
	{
		if(stash != null && song != null && song.notes != null) {
			var secs:Array<Dynamic> = song.notes;
			for (i in 0...secs.length) if(i < stash.length) secs[i].sectionNotes = stash[i];
		}
		stash = null;
		memEntry = null;
		pending = null;
		pendingMore = null;
	}

	public function new(game:PlayState, path:String)
	{
		this.game = game;
		var entry = path == null ? memEntry : prepare(path);
		if(entry == null) throw 'no chart to play';
		// songSpeed doesnt exist yet here, cool
		var spd:Float = PlayState.SONG.speed;
		switch (ClientPrefs.getGameplaySetting('scrolltype')) {
			case 'multiplicative': spd *= ClientPrefs.getGameplaySetting('scrollspeed');
			case 'constant': spd = ClientPrefs.getGameplaySetting('scrollspeed');
		}
		store = new NoteStore(cache, entry, mergeFor(spd));
		game.maxScore = store.chartNoteCount * 350;
		game.opponentScore = 0;
		var mode:String = ClientPrefs.data.noteStreamMode;
		// auto = only charts too fat for one block
		if (mode == 'On' || (mode == 'Auto' && entry.blocks.length > 1)) store.startStream(Math.max(0, Conductor.songPosition), ClientPrefs.data.noteStreamAhead * 1000);
		else store.loadAll();

		var down:Bool = ClientPrefs.data.downScroll;
		var middle:Bool = ClientPrefs.data.middleScroll;
		var splashes:Bool = ClientPrefs.data.splashAlpha > 0;
		var keys:Int = store.keys;
		layer = new NoteFixerLayer(store, new NoteSkin(keys, splashes));
		for (side in 0...2) for(k in 0...keys) layer.strumX.push(Lanes.strumX(keys, k, side, middle));
		layer.downscroll = down;
		layer.strumY = down ? FlxG.height - 150 : 50;
		layer.farY = down ? 0 : FlxG.height;
		layer.nearY = down ? FlxG.height : 0;
		layer.pxPerMs = 0.45 * game.songSpeed;
		layer.skipPx = ClientPrefs.data.noteDrawSkip;
		layer.smooth = ClientPrefs.data.antialiasing;
		layer.showOpponent = ClientPrefs.data.opponentStrums;
		layer.setOpponentAlpha(middle ? 0.35 : 1);
		layer.stepMs = Conductor.stepCrochet;
		layer.splashPlayer = splashes;
		layer.splashOpp = splashes;
		layer.cameras = [game.camHUD];
		game.noteGroup.add(layer);

		for (l in 0...store.laneCount) {
			seen.push(Math.NEGATIVE_INFINITY);
			curB.push(0);
			curI.push(0);
			holdEnd.push(Math.NEGATIVE_INFINITY);
		}
		wasBot = game.cpuControlled;

		if (ClientPrefs.data.showNoteStats) {
			statsTxt = new FlxText(10, 0, 460, '', 16);
			statsTxt.setFormat(Paths.font('vcr.ttf'), 16, FlxColor.WHITE, LEFT, OUTLINE, FlxColor.BLACK);
			statsTxt.borderSize = 1.25;
			statsTxt.cameras = [game.camHUD];
			game.add(statsTxt);
		}
	}

	static function mergeFor(speed:Float):Float
		return speed > 0 ? ClientPrefs.data.noteStackMerge / (0.45 * speed) : 0;

	public function update(elapsed:Float, time:Float):Void
	{
		store.songTime = time;

		var bot:Bool = game.cpuControlled;
		layer.manual = !bot;
		if(bot) skipTo(time);
		else if(!game.endingSong) play(elapsed, time);
		if(bot != wasBot) {
			wasBot = bot;
			if(!bot) game.updateScore(false, false);
		}

		layer.pxPerMs = 0.45 * game.songSpeed;
		store.mergeMs = mergeFor(game.songSpeed); // only blocks decoded after this, whatever
		layer.stepMs = Conductor.stepCrochet;
		layer.render(time);

		var opponentHeadHit:Bool = sing(time, bot);
		stats(time, bot);
		// Stats refresh the shared ScoreTxt counters after optimized note detection.
		// One popup per optimizer update avoids flooding the HUD on dense charts.
		// Draw one combined popup after stats() so its count matches ScoreTxt.
		if (opponentHeadHit || game.pendingCombinedCountPopup) game.popUpCombinedCountNumber();
	}

	function play(elapsed:Float, time:Float):Void
	{
		var keys:Int = store.keys;
		var late:Float = time - Conductor.safeZoneOffset;
		var binds:Array<String> = @:privateAccess game.keysArray;
		for(k in 0...keys) {
			var l:Int = keys + k;
			var down:Bool = k < binds.length && Controls.instance.pressed(binds[k]);
			layer.pressed[l] = down;

			if(holdEnd[l] > time) {
				if(down) {
					if(game.boyfriend != null) game.boyfriend.holdTimer = 0;
					game.health += 0.023 * game.healthGain * elapsed * 1000 * game.playbackRate / Conductor.stepCrochet;
				} else {
					// let go too early, we'll let it slide
					if(holdEnd[l] - time > Conductor.stepCrochet) miss(k, 1);
					holdEnd[l] = Math.NEGATIVE_INFINITY;
					layer.hitLen[l] = 0;
				}
			}

			var n:Int = 0;
			while(peek(l) < late) {
				var j:Int = pl.lowerBound(late);
				n += j - curI[l];
				curI[l] = j;
			}
			if(n > 0) miss(k, n);
		}
	}

	// next note nobody judged in this lane, lane data goes in pl
	function peek(l:Int):Float
	{
		var blocks:Array<NoteBlock> = store.blocks;
		while(curB[l] < blocks.length) {
			var b:NoteBlock = blocks[curB[l]];
			var lanes:Array<LaneData> = b.lanes;
			if (lanes == null) {
				// stream already threw it out, nothing to judge
				if(b.endMs < store.songTime - 2000) {
					curB[l]++;
					curI[l] = 0;
					continue;
				}
				return Math.POSITIVE_INFINITY;
			}
			pl = lanes[l];
			if (curI[l] == 0 && skipBefore > b.startMs) curI[l] = pl.lowerBound(skipBefore);
			if(curI[l] < pl.n) return pl.times[curI[l]];
			curB[l]++;
			curI[l] = 0;
		}
		return Math.POSITIVE_INFINITY;
	}

	public function skipTo(t:Float):Void
	{
		skipBefore = t;
		layer.skipBefore = t;
		var b:Int = store.blockAt(t);
		for(l in store.keys...store.laneCount) {
			curB[l] = b;
			curI[l] = 0;
		}
	}

	public function press(k:Int, pos:Float):Bool
	{
		var l:Int = store.keys + k;
		if(l >= store.laneCount || game.strumsBlocked[k] == true) return false;
		layer.pressT[l] = pos;
		var t:Float = peek(l);
		if(Math.abs(t - pos) > Conductor.safeZoneOffset) return false;

		var len:Float = pl.lens != null ? pl.lens[curI[l]] : 0;
		curI[l]++;
		layer.hits[l].push(t);
		layer.hitT[l] = pos;
		layer.hitLen[l] = len > 0 ? t + len - pos : 0;
		holdEnd[l] = len > 0 ? t + len : Math.NEGATIVE_INFINITY;

if(game.combo < 1.79e+308) {
    // Once past 2^53 (9 quadrillion), +1 stops working due to float precision, so scale it up
    if(game.combo >= 9007199254740992) game.combo *= 1.000001;
    else game.combo++;
}
var r:backend.Rating = @:privateAccess game.popUpScore(null, Math.abs(t - pos + ClientPrefs.data.ratingOffset));
if(r.noteSplash) layer.splashT[l] = pos;
game.health += 0.023 * game.healthGain;


		var ch:Character = game.boyfriend;
		if(ch != null) {
			ch.playAnim(SINGS[k % 4], true);
			ch.holdTimer = 0;
		}
		game.callOnScripts('goodNoteHit', [-1, k, '', false]);
		return true;
	}

	// a bunch of notes flew by this frame, count em all at once
	function miss(k:Int, n:Int):Void
	{
		if(game.instakillOnMiss) {
			game.vocals.volume = 0;
			game.opponentVocals.volume = 0;
			@:privateAccess game.doDeathCheck(true);
		}
		var last:Float = game.combo;
		game.combo = 0;
		game.health -= 0.1 * n * game.healthLoss;
		game.songScore -= 10 * n;
		game.songMisses += n;
		game.totalPlayed += n;
		game.RecalculateRating(true);

		var ch:Character = game.boyfriend;
		if(ch != null && ch.hasMissAnimations) {
			ch.playAnim(SINGS[k % 4] + 'miss', true);
			if(last > 5 && game.gf != null && game.gf.hasAnimation('sad')) {
				game.gf.playAnim('sad');
				game.gf.specialAnim = true;
			}
		}
		game.vocals.volume = 0;
		game.callOnScripts('noteMiss', [-1, k, '', false]);
	}

	function sing(t:Float, bot:Bool):Bool
	{
		var opponentHeadHit:Bool = false;
		var keys:Int = store.keys;
		for (l in 0...(bot ? store.laneCount : keys)) {
			var hit:Float = store.lastBefore(l, t);
			var len:Float = store.lastLen;
			var holding:Bool = len > 0 && hit + len > t;
			if (hit <= seen[l] && !holding) continue;
			var fresh:Bool = hit > seen[l];
			seen[l] = hit;
			// Optimized opponent notes bypass PlayState.opponentNoteHit(), so track their heads here.
			if (fresh && l < keys)
			{
				opponentHeadHit = true;
				if (game.popupNoteCount < 9007199254740991.0) game.popupNoteCount++;
			}
			var ch:Character = l < keys ? game.dad : game.boyfriend;
			if(ch == null) continue;
			if (fresh) {
				ch.playAnim(SINGS[(l % keys) % 4], true);
				// Botplay skips the manual press() path, so create the player's
				// judgement popup here when an optimized player note is reached.
				// Opponent notes must not produce player rating/combo popups.
				if (bot && l >= keys) {
					if (game.combo < 2147483647) game.combo++;
					var popupRating:backend.Rating = @:privateAccess game.popUpScore(null,
						Math.abs(hit - t + ClientPrefs.data.ratingOffset));
					if (popupRating.noteSplash) layer.splashT[l] = hit;
				}
				// Keep the original animated StrumNote receptors in sync with
				// botplay/opponent hits while the optimizer renders scrolling notes.
				@:privateAccess game.strumPlayAnim(l < keys, l % keys, Conductor.stepCrochet * 1.25 / 1000 / game.playbackRate);
				game.callOnScripts(l < keys ? 'opponentNoteHit' : 'goodNoteHit', [-1, l % keys, '', false]);
			}
			ch.holdTimer = 0;
		}
		return opponentHeadHit;
	}

	function stats(t:Float, bot:Bool):Void
	{
		game.maxScore = store.chartNoteCount * 350;
		chartNotesPassed = store.passed(t, NoteStore.PLAYER);
		oppChartNotesPassed = store.passed(t, NoteStore.OPP);
		game.opponentScore = oppChartNotesPassed * 350;
		chartNPS = chartNotesPassed - store.passed(t - 1000, NoteStore.PLAYER);
		oppChartNPS = oppChartNotesPassed - store.passed(t - 1000, NoteStore.OPP);
		if(chartNPS > chartMaxNPS) chartMaxNPS = chartNPS;
		if(oppChartNPS > oppChartMaxNPS) oppChartMaxNPS = oppChartNPS;

		if(!ClientPrefs.data.disableScriptVariableSync)
		{
			game.setOnScripts('chartNotesPassed', chartNotesPassed);
			game.setOnScripts('oppChartNotesPassed', oppChartNotesPassed);
			game.setOnScripts('chartNPS', chartNPS);
			game.setOnScripts('oppChartNPS', oppChartNPS);
			game.setOnScripts('chartMaxNPS', chartMaxNPS);
			game.setOnScripts('oppChartMaxNPS', oppChartMaxNPS);
			game.setOnScripts('chartNotesLoaded', store.chartNotesLoaded);
			luaVars();
		}

		game.setChartNoteStats(chartNotesPassed, oppChartNotesPassed, chartNPS, oppChartNPS);

		if(statsTxt != null) {
			var s:String = 'Rendered Notes: ' + num(layer.drawnNotes) + ' (Max ' + num(layer.maxDrawn) + ')'
				+ '\nSkipped: ' + num(layer.skippedNotes)
				+ '\nIn Memory: ' + num(store.chartNotesLoaded)
				+ '\nCache Load: ' + Math.round(store.cacheLoadSeconds * 1000) + ' ms';
			if(store.streaming)
				s += '\nStream: ' + (store.streamError != null ? 'stopped: ' + store.streamError : store.streamFinished ? 'all ahead ready' : 'ready until ' + Math.round(store.streamMadeUntil / 1000) + 's');
			if(statsTxt.text != s) statsTxt.text = s;
			// Keep diagnostics bottom-anchored for both upscroll and downscroll.
			statsTxt.y = Math.max(0, FlxG.height - statsTxt.height - 50);
		}
	}

	// old engine names so old lua scripts dont cry
	var luaNotes:Dynamic = {first: 0, written: 0, length: 0, capacity: 0};
	var luaStream:Dynamic = {madeUntil: 0, finished: false};

	function luaVars():Void
	{
		var vars = game.variables;
		luaNotes.written = luaNotes.length = store.chartNotesLoaded;
		luaNotes.capacity = store.chartNoteCount;
		luaStream.madeUntil = store.streamMadeUntil;
		luaStream.finished = store.streamFinished;
		vars.set('amountOfRenderedNotes', layer.drawnNotes);
		vars.set('skippedCount', layer.skippedNotes);
		vars.set('maxRenderedNotes', layer.maxDrawn);
		vars.set('maxSkipped', layer.maxSkipped);
		vars.set('mergedCount', layer.mergedNotes);
		vars.set('maxMerged', layer.maxMerged);
	}

	public function setupVars():Void
	{
		var vars = game.variables;
		vars.set('chartNotes', luaNotes);
		vars.set('chartStream', luaStream);
		vars.set('ffmpegMode', false);
		luaVars();
		game.setOnScripts('chartTotalNotes', store.totals[NoteStore.PLAYER]);
		game.setOnScripts('oppChartTotalNotes', store.totals[NoteStore.OPP]);
		game.setOnScripts('chartNoteCount', store.chartNoteCount);
		game.setOnScripts('chartStreaming', store.streaming);
		game.setOnScripts('keyCount', store.keys);
	}

	static function num(v:Float):String
	{
		var s:String = Std.string(Math.ffloor(v));
		var out:String = '';
		var n:Int = 0;
		var i:Int = s.length;
		while (i > 0) {
			i--;
			out = s.charAt(i) + out;
			if(++n % 3 == 0 && i > 0 && s.charAt(i - 1) != '-') out = ',' + out;
		}
		return out;
	}

	public function destroy():Void
	{
		if(statsTxt != null) {
			game.remove(statsTxt, true);
			statsTxt.destroy();
			statsTxt = null;
		}
		if (layer != null) {
			if(game.noteGroup != null) game.noteGroup.remove(layer, true);
			layer.destroy();
			layer = null;
		}
		if(store != null) store.dispose();
		store = null;
	}
}

// -----------------------------------------------------------------------------
// Merged from: cache/BinCache.hx
// -----------------------------------------------------------------------------

class BinCache
{
	public static inline var MAGIC:String = 'ADRNOTE2';
	public static inline var VERSION:Int = 2;
	inline static var HEADER:Int = 64;

	inline public static var BLOCK_ENTRIES = 1 << 19;

	public var path(default, null):String;

	var entries:Map<String, CacheEntry> = new Map();
	var lock:sys.thread.Mutex = new sys.thread.Mutex();
	var fileEnd:Float = HEADER;

	public static var status:String = null;
	public static var progress:Float = -1;

	public function new(path:String)
	{
		this.path = path;
		try load() catch(e:Dynamic) {
			trace('cache $path is incompatible or damaged, rebuilding: $e');
			entries = new Map();
			fileEnd = HEADER;
			// Old version-1 caches used LZMA. Delete them rather than appending
			// a version-2 Deflate index onto an obsolete file.
			try {
				if (sys.FileSystem.exists(path)) sys.FileSystem.deleteFile(path);
			} catch (_:Dynamic) {}
		}
	}

	public function find(key:String, stamp:String):CacheEntry
	{
		lock.acquire();
		var e:CacheEntry = entries.get(key);
		lock.release();
		return e != null && e.stamp == stamp ? e : null;
	}

	public function anyEntry(key:String):CacheEntry
	{
		lock.acquire();
		var e:CacheEntry = entries.get(key);
		lock.release();
		return e;
	}

	public function fileBytes():Float
		return fileEnd;

	function load():Void
	{
		if(!sys.FileSystem.exists(path)) return;
		var f:Int = NoteFixerIO.open(path, NoteFixerIO.READ);
		if (f < 0) throw 'cannot open';
		try {
			var size:Float = NoteFixerIO.seekEnd(f);
			if(size < HEADER) throw 'too small';
			var head:Bytes = Bytes.alloc(HEADER);
			NoteFixerIO.readAt(f, 0, head, 0, HEADER);
			if (head.getString(0, 8) != MAGIC) throw 'not a note cache';
			if (head.getInt32(8) > VERSION) throw 'made by a newer version';
			var at:Float = head.getDouble(16);
			var comp:Int = Std.int(head.getDouble(24));
			var rawLen:Int = Std.int(head.getDouble(32));
			if(comp <= 0 || at + comp > size) throw 'index missing';
			var data:Bytes = Bytes.alloc(comp + 5);
			data.blit(0, head, 40, 5);
			NoteFixerIO.readAt(f, at, data, 5, comp);
			var raw:Bytes = NoteCodec.decompress(data, comp + 5, rawLen);
			var index:Dynamic = haxe.Json.parse(raw.toString());
			var list:Array<Dynamic> = index.entries;
			for (o in list) {
				var e:CacheEntry = CacheEntry.fromObject(o);
				entries.set(e.key, e);
			}
			fileEnd = at + comp;
		} catch(e:Dynamic) {
			NoteFixerIO.close(f);
			throw e;
		}
		NoteFixerIO.close(f);
	}

	public function reader():CacheReader
		return new CacheReader(path);

	public function store(key:String, stamp:String, meta:ChartMeta, b:NoteBuilder, threads:Int):CacheEntry
	{
		status = 'cutting into blocks';
		progress = 0;
		var cuts:Array<Float> = cutTimes(b);
		var firstUs:Float = Math.POSITIVE_INFINITY, lastUs:Float = 0;
		for (l in b.lanes) if(l.length > 0) {
			if(l.times[0] < firstUs) firstUs = l.times[0];
			if (l.times[l.length - 1] > lastUs) lastUs = l.times[l.length - 1];
		}
		if(firstUs == Math.POSITIVE_INFINITY) firstUs = 0;
		var blockCount:Int = cuts.length + 1;
		var from:Array<Array<Int>> = [];
		var to:Array<Array<Int>> = [];
		var pos:Array<Int> = [for (l in 0...b.laneCount) 0];
		for (k in 0...blockCount) {
			var cut:Float = k < cuts.length ? cuts[k] : Math.POSITIVE_INFINITY;
			var f:Array<Int> = [];
			var t:Array<Int> = [];
			for (l in 0...b.laneCount) {
				var lane:BuilderLane = b.lanes[l];
				f.push(pos[l]);
				var e:Int = cut == Math.POSITIVE_INFINITY ? lane.length : lowerBound(lane.times, lane.length, cut, pos[l]);
				t.push(e);
				pos[l] = e;
			}
			from.push(f);
			to.push(t);
		}

		var entry:CacheEntry = new CacheEntry();
		entry.key = key;
		entry.stamp = stamp;
		entry.meta = meta;
		entry.keys = b.keys;
		var results:Array<Bytes> = [for (k in 0...blockCount) null];
		var raws:Array<Int> = [for (k in 0...blockCount) 0];
		var errors:Array<String> = [];
		var nextJob:Int = 0;
		var finished:Int = 0;
		var jobLock:sys.thread.Mutex = new sys.thread.Mutex();
		var done:sys.thread.Lock = new sys.thread.Lock();
		var workers:Int = threads < 1 ? 1 : threads > blockCount ? blockCount : threads;
		status = 'compressing';
		for(w in 0...workers) {
			sys.thread.Thread.create(function() {
				while (true) {
					jobLock.acquire();
					var k:Int = nextJob++;
					jobLock.release();
					if (k >= blockCount || errors.length > 0) break;
					try {
						var base:Float = k == 0 ? firstUs : cuts[k - 1];
						var raw:Bytes = NoteCodec.encode(b, from[k], to[k], base);
						var comp:Bytes = NoteCodec.compress(raw);
						jobLock.acquire();
						results[k] = comp;
						raws[k] = raw.length;
						finished++;
						progress = finished / blockCount;
						jobLock.release();
					} catch (e:Dynamic) {
						jobLock.acquire();
						errors.push(Std.string(e));
						jobLock.release();
					}
				}
				done.release();
			});
		}
		for(w in 0...workers) done.wait();
		if (errors.length > 0) throw 'couldnt make the cache: ' + errors[0];

		status = 'writing cache';
		lock.acquire();
		try {
			var f:Int = openForWrite();
			try {
				var at:Float = fileEnd;
				NoteFixerIO.seek(f, at);
				for (k in 0...blockCount) {
					var comp:Bytes = results[k];
					NoteFixerIO.write(f, comp, 0, comp.length);
					var info:BlockInfo = new BlockInfo();
					info.offset = at;
					info.comp = comp.length;
					info.raw = raws[k];
					info.startUs = k == 0 ? firstUs : cuts[k - 1];
					info.endUs = k < cuts.length ? cuts[k] : lastUs + 1;
					var opp:Float = 0, pl:Float = 0, n:Float = 0;
					for (l in 0...b.laneCount) {
						var lane:BuilderLane = b.lanes[l];
						var c:Float = 0;
						for (i in from[k][l]...to[k][l]) c += lane.counts[i];
						if(l < b.keys) opp += c;
						else pl += c;
						n += to[k][l] - from[k][l];
					}
					info.entries = n;
					info.opp = opp;
					info.player = pl;
					entry.blocks.push(info);
					at += comp.length;
					results[k] = null;
				}
				entries.set(key, entry);
				writeIndex(f, at);
				NoteFixerIO.close(f);
			} catch(e:Dynamic) {
				NoteFixerIO.close(f);
				throw e;
			}
		} catch(e:Dynamic) {
			lock.release();
			status = null;
			throw e;
		}
		lock.release();
		maybeCompact();
		status = null;
		progress = -1;
		return entry;
	}

	function openForWrite():Int
	{
		var f:Int = -1;
		if(sys.FileSystem.exists(path)) f = NoteFixerIO.open(path, NoteFixerIO.UPDATE);
		if(f < 0) {
			f = NoteFixerIO.open(path, NoteFixerIO.WRITE);
			if(f < 0) throw 'cant write $path';
			var head:Bytes = Bytes.alloc(HEADER);
			head.blit(0, Bytes.ofString(MAGIC), 0, 8);
			head.setInt32(8, VERSION);
			NoteFixerIO.write(f, head, 0, HEADER);
			fileEnd = HEADER;
		}
		return f;
	}

	function writeIndex(f:Int, at:Float):Void
	{
		var list:Array<Dynamic> = [for (e in entries) e.toObject()];
		var raw:Bytes = Bytes.ofString(haxe.Json.stringify({entries: list}));
		var comp:Bytes = NoteCodec.compress(raw);
		NoteFixerIO.seek(f, at);
		NoteFixerIO.write(f, comp, 5, comp.length - 5);
		NoteFixerIO.flush(f);
		var head:Bytes = Bytes.alloc(HEADER);
		head.blit(0, Bytes.ofString(MAGIC), 0, 8);
		head.setInt32(8, VERSION);
		head.setDouble(16, at);
		head.setDouble(24, comp.length - 5);
		head.setDouble(32, raw.length);
		head.blit(40, comp, 0, 5);
		NoteFixerIO.seek(f, 0);
		NoteFixerIO.write(f, head, 0, HEADER);
		NoteFixerIO.flush(f);
		fileEnd = at + comp.length - 5;
	}

	function liveBytes():Float
	{
		var n:Float = HEADER;
		for (e in entries) for(b in e.blocks) n += b.comp;
		return n;
	}

	public function maybeCompact(force:Bool = false):Void
	{
		lock.acquire();
		try {
			var live:Float = liveBytes();
			var dead:Float = fileEnd - live;
			if (force || (dead > live && dead > 8 * 1048576.0)) compact();
		} catch(e:Dynamic) {
			trace('cache cleanup failed: $e');
		}
		lock.release();
	}

	function compact():Void
	{
		status = 'tidying cache';
		var temp:String = path + '.tmp';
		var src:Int = NoteFixerIO.open(path, NoteFixerIO.READ);
		if (src < 0) return;
		var dst:Int = NoteFixerIO.open(temp, NoteFixerIO.WRITE);
		if (dst < 0) {
			NoteFixerIO.close(src);
			return;
		}
		try {
			var head:Bytes = Bytes.alloc(HEADER);
			head.blit(0, Bytes.ofString(MAGIC), 0, 8);
			head.setInt32(8, VERSION);
			NoteFixerIO.write(dst, head, 0, HEADER);
			var at:Float = HEADER;
			var buf:Bytes = Bytes.alloc(1 << 20);
			var moved:Map<String, Array<Float>> = new Map();
			for (e in entries) {
				var offsets:Array<Float> = [];
				for(b in e.blocks) {
					if (buf.length < b.comp) buf = Bytes.alloc(b.comp);
					NoteFixerIO.readAt(src, b.offset, buf, 0, b.comp);
					NoteFixerIO.write(dst, buf, 0, b.comp);
					offsets.push(at);
					at += b.comp;
				}
				moved.set(e.key, offsets);
			}
			for (e in entries) {
				var offsets:Array<Float> = moved.get(e.key);
				for(i in 0...e.blocks.length) e.blocks[i].offset = offsets[i];
			}
			writeIndex(dst, at);
			NoteFixerIO.close(dst);
			NoteFixerIO.close(src);
			sys.FileSystem.deleteFile(path);
			sys.FileSystem.rename(temp, path);
		} catch(e:Dynamic) {
			NoteFixerIO.close(dst);
			NoteFixerIO.close(src);
			try sys.FileSystem.deleteFile(temp) catch(x:Dynamic) {}

			entries = new Map();
			try load() catch (x:Dynamic) {}
			throw e;
		}
	}

	public function remove(key:String):Void
	{
		lock.acquire();
		try {
			if(entries.exists(key)) {
				entries.remove(key);
				var f:Int = openForWrite();
				writeIndex(f, fileEnd);
				NoteFixerIO.close(f);
			}
		} catch(e:Dynamic) {
			trace('couldnt update cache: $e');
		}
		lock.release();
	}

	static function cutTimes(b:NoteBuilder):Array<Float>
	{
		var total:Float = b.totalEntries();
		if (total <= BLOCK_ENTRIES) return [];
		var step:Int = 64;
		var sample:Array<Float> = [];
		for(l in b.lanes) {
			var i:Int = 0;
			while(i < l.length) {
				sample.push(l.times[i]);
				i += step;
			}
		}
		sample.sort((x, y) -> x < y ? -1 : x > y ? 1 : 0);
		var per:Int = Std.int(BLOCK_ENTRIES / step);
		var cuts:Array<Float> = [];
		var k:Int = per;
		while(k < sample.length) {
			var t:Float = sample[k];
			if(cuts.length == 0 || t > cuts[cuts.length - 1]) cuts.push(t);
			k += per;
		}
		return cuts;
	}

	static function lowerBound(a:Array<Float>, n:Int, t:Float, from:Int):Int
	{
		var lo:Int = from, hi:Int = n;
		while(lo < hi) {
			var mid:Int = (lo + hi) >>> 1;
			if (a[mid] < t) lo = mid + 1;
			else hi = mid;
		}
		return lo;
	}
}

class CacheReader
{
	var file:Int;
	var buf:Bytes = Bytes.alloc(1 << 16);

	public function new(path:String)
	{
		file = NoteFixerIO.open(path, NoteFixerIO.READ);
		if (file < 0) throw 'cant open $path';
	}

	public function readBlock(info:BlockInfo):Bytes
	{
		if(buf.length < info.comp) buf = Bytes.alloc(info.comp);
		NoteFixerIO.readAt(file, info.offset, buf, 0, info.comp);
		return NoteCodec.decompress(buf, info.comp, info.raw);
	}

	public function close():Void
	{
		if(file >= 0) NoteFixerIO.close(file);
		file = -1;
	}
}

class BlockInfo
{
	public var offset:Float = 0;
	public var comp:Int = 0;
	public var raw:Int = 0;
	public var startUs:Float = 0;
	public var endUs:Float = 0;
	public var entries:Float = 0;
	public var opp:Float = 0;
	public var player:Float = 0;

	public function new() {}
}

class CacheEntry
{
	public var key:String;
	public var stamp:String;
	public var meta:ChartMeta;
	public var keys:Int = 4;
	public var blocks:Array<BlockInfo> = [];

	public function new() {}

	public function compBytes():Float
	{
		var n:Float = 0;
		for (b in blocks) n += b.comp;
		return n;
	}

	public function toObject():Dynamic
		return {
			key: key,
			stamp: stamp,
			keys: keys,
			meta: meta.toObject(),
			blocks: [for (b in blocks) [b.offset, b.comp, b.raw, b.startUs, b.endUs, b.entries, b.opp, b.player]]
		};

	public static function fromObject(o:Dynamic):CacheEntry
	{
		var e:CacheEntry = new CacheEntry();
		e.key = o.key;
		e.stamp = o.stamp;
		e.keys = o.keys != null ? Std.int(o.keys) : 4;
		e.meta = ChartMeta.fromObject(o.meta);
		var list:Array<Dynamic> = o.blocks;
		for (a in list) {
			var b:BlockInfo = new BlockInfo();
			b.offset = a[0];
			b.comp = Std.int(a[1]);
			b.raw = Std.int(a[2]);
			b.startUs = a[3];
			b.endUs = a[4];
			b.entries = a[5];
			b.opp = a[6];
			b.player = a[7];
			e.blocks.push(b);
		}
		return e;
	}
}

// -----------------------------------------------------------------------------
// Merged from: cache/NoteCodec.hx
// -----------------------------------------------------------------------------

class NoteCodec
{
	static inline var HAS_COUNTS:Int = 1;
	inline static var HAS_LENS = 2;

	public static inline var DEFLATE_LEVEL = 9;

	public static function encode(b:NoteBuilder, from:Array<Int>, to:Array<Int>, baseUs:Float):Bytes
	{
		var out:VarintWriter = new VarintWriter(1024);
		var flags:Int = 0;
		for(l in 0...b.laneCount) {
			var lane:BuilderLane = b.lanes[l];
			for (i in from[l]...to[l]) {
				if(lane.counts[i] != 1) flags |= HAS_COUNTS;
				if (lane.lens[i] != 0) flags |= HAS_LENS;
			}
		}
		out.byte(flags);
		out.int(b.laneCount);
		for (l in 0...b.laneCount) out.int(to[l] - from[l]);
		for(l in 0...b.laneCount) {
			var lane:BuilderLane = b.lanes[l];
			var prev:Float = baseUs;
			for (i in from[l]...to[l]) {
				var t:Float = lane.times[i];
				out.num(t - prev);
				prev = t;
			}
		}
		if(flags & HAS_COUNTS != 0) for (l in 0...b.laneCount) {
			var lane:BuilderLane = b.lanes[l];
			for(i in from[l]...to[l]) out.int(lane.counts[i] - 1);
		}
		if(flags & HAS_LENS != 0) for (l in 0...b.laneCount) {
			var lane:BuilderLane = b.lanes[l];
			for (i in from[l]...to[l]) out.num(lane.lens[i]);
		}
		return out.done();
	}

	// Cache block layout: five-byte codec marker followed by a zlib-wrapped Deflate stream.
	// The marker is kept separate because BinCache stores it in its fixed-size index header.
	public static function compress(raw:Bytes):Bytes
	{
		var packed:Bytes = haxe.zip.Compress.run(raw, DEFLATE_LEVEL);
		var out:Bytes = Bytes.alloc(packed.length + 5);
		out.blit(0, Bytes.ofString('DFL01'), 0, 5);
		out.blit(5, packed, 0, packed.length);
		return out;
	}

	public static function decompress(comp:Bytes, compLen:Int, rawLen:Int):Bytes
	{
		if (compLen < 7 || comp.getString(0, 5) != 'DFL01')
			throw 'cache block uses an obsolete or unknown codec; rebuild the NoteFixer cache';
		var packed:Bytes = comp.sub(5, compLen - 5);
		var raw:Bytes = haxe.zip.Uncompress.run(packed);
		if (raw.length != rawLen) throw 'cache block size mismatch';
		return raw;
	}

	public static function decode(raw:Bytes, baseUs:Float, mergeMs:Float, into:NoteBlock):Void
	{
		var r:VarintReader = new VarintReader(raw);
		var flags:Int = r.byte();
		var laneCount:Int = r.int();
		var sizes:Array<Int> = [for (l in 0...laneCount) r.int()];
		var timesUs:Array<Array<Float>> = [];
		for (l in 0...laneCount) {
			var n:Int = sizes[l];
			var t:Array<Float> = [];
			if (n > 0) t[n - 1] = 0;
			var prev:Float = baseUs;
			for(i in 0...n) {
				prev += r.num();
				t[i] = prev;
			}
			timesUs.push(t);
		}
		var counts:Array<Array<Int>> = [];
		if (flags & HAS_COUNTS != 0) for (l in 0...laneCount) {
			var n:Int = sizes[l];
			var c:Array<Int> = [];
			if(n > 0) c[n - 1] = 0;
			for (i in 0...n) c[i] = r.int() + 1;
			counts.push(c);
		}
		var lens:Array<Array<Float>> = [];
		if(flags & HAS_LENS != 0) for(l in 0...laneCount) {
			var n:Int = sizes[l];
			var c:Array<Float> = [];
			if(n > 0) c[n - 1] = 0;
			for (i in 0...n) c[i] = r.num();
			lens.push(c);
		}

		var mergeUs:Float = mergeMs > 0 ? mergeMs * 1000 : 0;
		var outLanes:Array<LaneData> = [];
		var total:Float = 0;
		var shown:Float = 0;
		for (l in 0...laneCount) {
			var src:Array<Float> = timesUs[l];
			var cnt:Array<Int> = counts.length > 0 ? counts[l] : null;
			var ln:Array<Float> = lens.length > 0 ? lens[l] : null;
			var n:Int = sizes[l];
			var lane:LaneData = new LaneData();
			var times:Array<Float> = [];
			var cum:Array<Float> = [];
			var outLens:Array<Float> = ln != null ? [] : null;
			var w:Int = 0;
			var run:Float = 0;
			var i:Int = 0;
			while (i < n) {
				var start:Float = src[i];
				var c:Float = cnt != null ? cnt[i] : 1;
				var hold:Float = ln != null ? ln[i] : 0;
				var j:Int = i + 1;
				if(mergeUs > 0) {
					while (j < n && src[j] - start < mergeUs) {
						c += cnt != null ? cnt[j] : 1;
						if(ln != null && ln[j] > hold) hold = ln[j];
						j++;
					}
				}
				run += c;
				times[w] = start / 1000;
				cum[w] = run;
				if(outLens != null) outLens[w] = hold / 1000;
				w++;
				i = j;
			}
			lane.n = w;
			lane.times = times;
			lane.cum = cum;
			lane.lens = outLens;
			total += run;
			shown += w;
			outLanes.push(lane);
		}
		into.notes = total;
		into.drawn = shown;

		into.lanes = outLanes;
	}
}

class VarintWriter
{
	var buf:Bytes;
	var pos:Int = 0;

	public function new(cap:Int)
		buf = Bytes.alloc(cap);

	inline function room(n:Int):Void
	{
		if(pos + n > buf.length) {
			var cap:Int = buf.length * 2;
			while(cap < pos + n) cap *= 2;
			var b:Bytes = Bytes.alloc(cap);
			b.blit(0, buf, 0, pos);
			buf = b;
		}
	}

	public inline function byte(v:Int):Void
	{
		room(1);
		buf.set(pos++, v);
	}

	public inline function int(v:Int):Void
	{
		room(5);
		var x:Int = v;
		while (x >>> 7 != 0) {
			buf.set(pos++, (x & 0x7F) | 0x80);
			x = x >>> 7;
		}
		buf.set(pos++, x);
	}

	public inline function num(v:Float):Void
	{
		if(v >= 0 && v < 2147483648.0) int(Std.int(v));
		else {
			room(10);
			var x:Float = v < 0 ? 0 : v;
			while(x >= 128) {
				var low:Float = x - Math.ffloor(x / 128) * 128;
				buf.set(pos++, Std.int(low) | 0x80);
				x = Math.ffloor(x / 128);
			}
			buf.set(pos++, Std.int(x));
		}
	}

	public function done():Bytes
		return buf.sub(0, pos);
}

class VarintReader
{
	var buf:Bytes;
	var pos:Int = 0;

	public function new(b:Bytes)
		buf = b;

	public inline function byte():Int
		return buf.get(pos++);

	public inline function int():Int
	{
		var v:Int = 0, shift:Int = 0;
		while (true) {
			var b:Int = buf.get(pos++);
			v |= (b & 0x7F) << shift;
			if (b < 0x80) break;
			shift += 7;
		}
		return v;
	}

	public inline function num():Float
	{
		var b:Int = buf.get(pos++);
		if(b < 0x80) return b;
		var v:Float = b & 0x7F;
		var mul:Float = 128;
		while (true) {
			b = buf.get(pos++);
			v += (b & 0x7F) * mul;
			if (b < 0x80) break;
			mul *= 128;
		}
		return v;
	}
}

// -----------------------------------------------------------------------------
// Merged from: chart/AdrChart.hx
// -----------------------------------------------------------------------------

class AdrChart
{
	static inline var HEADER:Int = 32;
	inline static var REC = 16;
	inline static var SEC_REC:Int = 40;
	inline static var FLAG_FILTERED = 1;
	inline static var FILTER_BLOCK:Int = 65536;
	public static inline var MAGIC_NOTES:Int = 0x4E524441; // ADRN
	public static inline var MAGIC_SECTIONS:Int = 0x53524441; // ADRS
	public static inline var MAGIC_LENGTHS:Int = 0x4C524441; // ADRL
	public static inline var LEGACY_MAGIC_NOTES:Int = 0x4E4C4254;
	public static inline var LEGACY_MAGIC_SECTIONS:Int = 0x534C4254;
	public static inline var LEGACY_MAGIC_LENGTHS:Int = 0x4C4C4254;

	inline static var SEC_MUST = 1;
	static inline var SEC_CHANGE:Int = 2;
	static inline var SEC_ALT = 4;
	static inline var SEC_GF = 8;
	static inline var SEC_HAS_MUST = 16;
	static inline var SEC_HAS_CHANGE = 32;
	inline static var SEC_HAS_ALT = 64;
	inline static var SEC_HAS_GF = 128;
	inline static var SEC_HAS_BEATS = 256;
	static inline var SEC_HAS_BPM = 512;

	// ADR is the native bundle extension. Legacy .thr/.tbl files remain readable.
	public static function isAdr(path:String):Bool
	{
		var lower:String = path.toLowerCase();
		return StringTools.endsWith(lower, '.adr') || lower.indexOf('.adr#') != -1
			|| StringTools.endsWith(lower, '.thr') || lower.indexOf('.thr#') != -1
			|| StringTools.endsWith(lower, '.tbl') || lower.indexOf('.tbl#') != -1;
	}

	public static function diskPath(path:String):String
	{
		var lower:String = path.toLowerCase();
		var at:Int = -1;
		for(ext in ['.adr#', '.thr#', '.tbl#'])
		{
			var found:Int = lower.lastIndexOf(ext);
			if(found > at) at = found;
		}
		return at >= 0 ? path.substr(0, at + 4) : path;
	}

	// file.adr#2 = second chart of a split bundle (legacy extensions also supported)
	public static function partOf(path:String):Int
	{
		var lower:String = path.toLowerCase();
		var at:Int = -1;
		for(ext in ['.adr#', '.thr#', '.tbl#'])
		{
			var found:Int = lower.lastIndexOf(ext);
			if(found > at) at = found;
		}
		if(at < 0) return 0;
		var n:Null<Int> = Std.parseInt(path.substr(at + 5));
		return n == null || n < 2 ? 0 : n - 1;
	}

	public static function load(path:String, ?onProgress:Float->Void):JsonChart.ChartResult
	{
		var zip:ZipReader = new ZipReader(diskPath(path));
		try {
			var r = read(zip, path, onProgress);
			zip.close();
			return r;
		} catch(e:Dynamic) {
			zip.close();
			throw e;
		}
	}

	static function metaOf(zip:ZipReader, path:String):Dynamic
	{
		var metaEntry:ZipEntry = null;
		for (e in zip.entries) if(e.name.indexOf('/') == -1 && e.name.toLowerCase().indexOf('-metadata.json') != -1) metaEntry = e;
		if(metaEntry == null) throw 'no metadata.json in ' + path;
		var meta:Dynamic = haxe.Json.parse(zip.readEntry(metaEntry).toString());
		if (meta == null || chartMeta(meta) == null) throw 'busted metadata.json in $path';
		return meta;
	}

	static inline function chartMeta(meta:Dynamic):Dynamic
		return meta != null && meta.adr != null ? meta.adr : meta != null ? meta.tbl : null;

	static function partIn(meta:Dynamic, path:String):Dynamic
	{
		var parts:Array<Dynamic> = chartMeta(meta).parts;
		if(parts == null || parts.length == 0) throw path + ' has no charts in it??';
		var i:Int = partOf(path);
		if (i >= parts.length) throw '$path only has ${parts.length} charts';
		return parts[i];
	}

	// open, grab the metadata, close. null if it blows up anywhere
	static function peek(path:String):Dynamic
	{
		var zip:ZipReader = null;
		var meta:Dynamic = null;
		try {
			zip = new ZipReader(diskPath(path));
			meta = metaOf(zip, path);
		} catch(e:Dynamic) {}
		if(zip != null) zip.close();
		return meta;
	}

	public static function partCount(path:String):Int
	{
		var meta:Dynamic = peek(path);
		var data:Dynamic = chartMeta(meta);
		var parts:Array<Dynamic> = data != null ? data.parts : null;
		return parts != null && parts.length > 0 ? parts.length : 1;
	}

	// the loose jsons next to a bundle are the same damn charts
	public static function partNames(path:String):Array<String>
	{
		var out:Array<String> = [];
		var meta:Dynamic = peek(path);
		var data:Dynamic = chartMeta(meta);
		var parts:Array<Dynamic> = data != null ? data.parts : null;
		if(parts != null) for (p in parts) out.push(p.name != null ? Std.string(p.name).toLowerCase() : '');
		return out;
	}

	public static function noteCount(path:String):Float
	{
		var meta:Dynamic = peek(path);
		if(meta == null) return -1;
		var count:Float = -1;
		try {
			var part:Dynamic = partIn(meta, path);
			if(part.noteCount != null) count = part.noteCount;
		} catch(e:Dynamic) {}
		return count;
	}

	public static function player2Of(path:String):String
	{
		var meta:Dynamic = peek(path);
		if(meta == null) return null;
		var p2:Dynamic = null;
		try {
			var part:Dynamic = partIn(meta, path);
			var src:Dynamic = partOf(path) > 0 && part.song != null ? part.song : meta.song;
			if(src != null) p2 = src.player2;
		} catch(e:Dynamic) {}
		return Std.isOfType(p2, String) ? p2 : null;
	}

	// the song json psych wants, no notes tho
	public static function songJson(path:String):String
	{
		var zip:ZipReader = new ZipReader(diskPath(path));
		try {
			var meta:Dynamic = metaOf(zip, path);
			var idx:Int = partOf(path);
			var part:Dynamic = partIn(meta, path);
			var src:Dynamic = idx > 0 && part.song != null ? part.song : meta.song;
			var song:Dynamic = {};
			if(src != null) for (f in Reflect.fields(src)) Reflect.setField(song, f, Reflect.field(src, f));
			if(Reflect.field(song, 'keyCount') == null && part.keyCount != null) Reflect.setField(song, 'keyCount', part.keyCount);

			var notes:Array<Dynamic> = [];
			var prefix:String = part.prefix != null ? part.prefix : '';
			var secEntry:ZipEntry = zip.get('notes/' + prefix + 'sections.bin');
			if(secEntry != null) {
				var sec:Bytes = unfilterBin(zip.readEntry(secEntry), SEC_REC);
				var defaults:Dynamic = part.sectionDefaults;
				var extras:Dynamic = part.sectionExtras;
				for(k in 0...Std.int(sec.getDouble(8))) {
					var at:Int = HEADER + k * SEC_REC;
					var flags:Int = sec.getInt32(at + 12);
					var s:Dynamic = {};
					Reflect.setField(s, 'sectionNotes', []);
					if (flags & SEC_HAS_BEATS != 0) Reflect.setField(s, 'sectionBeats', sec.getDouble(at + 16));
					if (flags & SEC_HAS_MUST != 0) Reflect.setField(s, 'mustHitSection', flags & SEC_MUST != 0);
					if (flags & SEC_HAS_GF != 0) Reflect.setField(s, 'gfSection', flags & SEC_GF != 0);
					if (flags & SEC_HAS_BPM != 0) Reflect.setField(s, 'bpm', sec.getDouble(at + 24));
					if (flags & SEC_HAS_CHANGE != 0) Reflect.setField(s, 'changeBPM', flags & SEC_CHANGE != 0);
					if (flags & SEC_HAS_ALT != 0) Reflect.setField(s, 'altAnim', flags & SEC_ALT != 0);
					if(defaults != null) for(f in Reflect.fields(defaults)) Reflect.setField(s, f, Reflect.field(defaults, f));
					var x:Dynamic = extras != null ? Reflect.field(extras, Std.string(k)) : null;
					if (x != null) for (f in Reflect.fields(x)) {
						if(f == '~missing') {
							var gone:Array<Dynamic> = Reflect.field(x, f);
							if(gone != null) for (g in gone) Reflect.deleteField(s, Std.string(g));
						} else Reflect.setField(s, f, Reflect.field(x, f));
					}
					notes.push(s);
				}
			}
			Reflect.setField(song, 'notes', notes);

			var events:Dynamic = idx > 0 ? part.events : null;
			if (idx == 0) for (e in zip.entries) if(e.name.indexOf('/') == -1 && e.name.toLowerCase().indexOf('-events.json') != -1) {
				var root:Dynamic = haxe.Json.parse(zip.readEntry(e).toString());
				if(root != null) events = root.events != null ? root.events : root.song != null ? root.song.events : null;
			}
			Reflect.setField(song, 'events', Std.isOfType(events, Array) ? events : []);
			zip.close();
			return haxe.Json.stringify({song: song});
		} catch(e:Dynamic) {
			zip.close();
			throw e;
		}
	}

	// Compatibility fallback: expand an ADR bundle into ordinary Psych note arrays.
	// This is only used when the optimized NoteFixer cannot safely handle the chart.
	public static function fullSongJson(path:String):String
	{
		var song:Dynamic = haxe.Json.parse(songJson(path)).song;
		var sink:FullNoteSink = new FullNoteSink(song.notes);
		editorPack(path, sink);
		return haxe.Json.stringify({song: song});
	}

	// editor gets every note through the sink, no arrays
	public static function editorPack(path:String, sink:NoteSink, ?onProgress:Float->Void):Dynamic
	{
		var song:Dynamic = haxe.Json.parse(songJson(path)).song;
		var secs:Array<Dynamic> = song.notes;
		var zip = new ZipReader(diskPath(path));
		try {
			var part:Dynamic = partIn(metaOf(zip, path), path);
			var prefix:String = part.prefix != null ? part.prefix : '';
			var types:Array<Dynamic> = part.types != null ? part.types : [null];
			var total:Float = part.noteCount != null ? (part.noteCount : Float) : 0;
			var secEntry = zip.get('notes/' + prefix + 'sections.bin');
			if(secEntry == null || secs.length == 0) {
				zip.close();
				return song;
			}
			var sec = unfilterBin(zip.readEntry(secEntry), SEC_REC);
			var secCount:Int = Std.int(Math.min(sec.getDouble(8), secs.length));
			var exact = exactLengths(zip, prefix, part);
			var ex:Int = 0;
			var noteAt:Float = 0;

			var file = new NotesFile();
			var section:Int = -1;
			var left:Float = 0;
			var done:Float = 0;
			for (f in 0...(part.noteFiles != null ? Std.int(part.noteFiles) : 0)) {
				file.load(zip, notesName(prefix, f));
				var data:Bytes = file.data;
				for (i in 0...file.count) {
					while(left <= 0 && section + 1 < secCount) left = secNotes(sec, ++section);
					left--;
					var q:Int = file.at + i * REC;
					var len:Float = data.getFloat(q + 8);
					if(exact != null && ex < exact[0].length && exact[0][ex] == noteAt) len = exact[1][ex++];
					noteAt++;
					if(section < 0) continue;
					var type:Int = data.getUInt16(q + 14);
					sink.note(section, data.getDouble(q), data.getUInt16(q + 12), len, type > 0 && type < types.length ? types[type] : null);
				}
				done += file.count;
				if(onProgress != null && total > 0) onProgress(Math.min(1, done / total));
			}

			// notes that didnt fit a record go back home
			for (x in extrasOf(zip, prefix, part)) {
				var pair:Array<Dynamic> = x;
				if(pair == null || pair.length < 2) continue;
				var k:Int = Std.int(pair[0]);
				if(k >= 0 && k < secs.length && Std.isOfType(pair[1], Array)) sink.odd(k, pair[1]);
			}
			zip.close();
		} catch(e:Dynamic) {
			zip.close();
			throw e;
		}
		return song;
	}

	static function read(zip:ZipReader, path:String, onProgress:Float->Void):JsonChart.ChartResult
	{
		var meta:Dynamic = metaOf(zip, path);
		var part:Dynamic = partIn(meta, path);
		var prefix:String = part.prefix != null ? part.prefix : '';
		var keys:Int = part.keyCount != null ? Std.int(part.keyCount) : 4;
		if (keys < 1 || keys > 32) keys = 4;
		var types:Array<Dynamic> = part.types != null ? part.types : [null];
		var hurt:Array<Bool> = [for (t in types) isHurt(t)];
		var total:Float = part.noteCount != null ? (part.noteCount : Float) : 0;
		var src:Dynamic = partOf(path) > 0 && part.song != null ? part.song : meta.song;
		var song:Dynamic = src != null ? src : {};
		var v1:Bool = song.format != null && StringTools.startsWith(Std.string(song.format), 'psych_v1');

		var m = new ChartMeta();
		m.format = '.adr';
		m.song = song.song != null ? Std.string(song.song) : haxe.io.Path.withoutExtension(haxe.io.Path.withoutDirectory(diskPath(path)));
		m.bpm = song.bpm != null ? (song.bpm : Float) : 100;
		m.speed = song.speed != null ? (song.speed : Float) : 1;
		m.keys = keys;
		for(t in types) if(t != null && !isHurt(t)) m.customTypes = true;

		var secEntry = zip.get('notes/' + prefix + 'sections.bin');
		if(secEntry == null) throw 'no sections in ' + path;
		var sec:Bytes = unfilterBin(zip.readEntry(secEntry), SEC_REC);
		if (sec.getInt32(0) != MAGIC_SECTIONS && sec.getInt32(0) != LEGACY_MAGIC_SECTIONS) throw 'busted sections in $path';
		var secCount:Int = Std.int(sec.getDouble(8));
		var exact = exactLengths(zip, prefix, part);
		var ex:Int = 0;
		var noteAt:Float = 0;

		var b = new NoteBuilder(keys);
		var file = new NotesFile();
		var section:Int = -1;
		var left:Float = 0;
		var must:Bool = false;
		var done:Float = 0;
		for (f in 0...(part.noteFiles != null ? Std.int(part.noteFiles) : 0)) {
			file.load(zip, notesName(prefix, f));
			var data:Bytes = file.data;
			for (i in 0...file.count) {
				while(left <= 0 && section + 1 < secCount) {
					left = secNotes(sec, ++section);
					must = sec.getInt32(HEADER + section * SEC_REC + 12) & SEC_MUST != 0;
				}
				left--;
				var q:Int = file.at + i * REC;
				var len:Float = data.getFloat(q + 8);
				if (exact != null && ex < exact[0].length && exact[0][ex] == noteAt) len = exact[1][ex++];
				noteAt++;
				var type:Int = data.getUInt16(q + 14);
				if (type < hurt.length && hurt[type]) {
					b.dropped++;
					continue;
				}
				var lane:Int = data.getUInt16(q + 12);
				var first:Bool = lane % (keys * 2) < keys;
				b.add(data.getDouble(q), b.laneOf(lane, v1 ? first : first == must), len);
			}
			done += file.count;
			if(onProgress != null && total > 0) onProgress(Math.min(1, done / total));
		}

		// notes too fat for the 16 byte record, saved whole
		for(x in extrasOf(zip, prefix, part)) {
			var pair:Array<Dynamic> = x;
			if (pair == null || pair.length < 2) continue;
			var n:Array<Dynamic> = pair[1];
			if(n == null || n.length < 2) continue;
			if(n.length > 3 && isHurt(n[3])) {
				b.dropped++;
				continue;
			}
			if(n.length > 3 && n[3] != null) m.customTypes = true;
			var k:Int = Std.int(pair[0]);
			var secMust:Bool = k >= 0 && k < secCount && sec.getInt32(HEADER + k * SEC_REC + 12) & SEC_MUST != 0;
			var lane:Int = Std.int(n[1]);
			var first:Bool = lane % (keys * 2) < keys;
			b.add(n[0], b.laneOf(lane, v1 ? first : first == secMust), n.length > 2 && n[2] != null ? (n[2] : Float) : 0);
		}

		b.finish();
		m.measure(b);
		return {meta: m, builder: b};
	}

	static inline function notesName(prefix:String, f:Int):String
		return 'notes/' + prefix + 'notes-' + StringTools.lpad(Std.string(f), '0', 5) + '.bin';

	// note count of section k, split over two ints cause 4 billion wasnt enough apparently
	static function secNotes(sec:Bytes, k:Int):Float
	{
		var p:Int = HEADER + k * SEC_REC;
		var lo:Int = sec.getInt32(p + 8);
		return (lo < 0 ? lo + 4294967296.0 : lo * 1.0) + sec.getInt32(p + 32) * 4294967296.0;
	}

	// hold lengths a float32 cant do exactly: [note numbers, lengths]
	static function exactLengths(zip:ZipReader, prefix:String, part:Dynamic):Array<Array<Float>>
	{
		if(part.exactLengths == null || (part.exactLengths : Float) <= 0) return null;
		var e = zip.get('notes/' + prefix + 'lengths.bin');
		if(e == null) return null;
		var raw = zip.readEntry(e);
		if(raw.getInt32(0) != MAGIC_LENGTHS && raw.getInt32(0) != LEGACY_MAGIC_LENGTHS) return null;
		var at:Array<Float> = [], len:Array<Float> = [];
		for (i in 0...Std.int(raw.getDouble(8))) {
			var o = HEADER + i * 16;
			if(o + 16 > raw.length) break;
			at.push(raw.getDouble(o));
			len.push(raw.getDouble(o + 8));
		}
		return [at, len];
	}

	static function extrasOf(zip:ZipReader, prefix:String, part:Dynamic):Array<Dynamic>
	{
		if(part.extras == null || (part.extras : Float) <= 0) return [];
		var e = zip.get('notes/' + prefix + 'extras.bin');
		if(e == null) return [];
		var raw = zip.readEntry(e);
		var all:Array<Dynamic> = haxe.Unserializer.run(raw.getString(HEADER, raw.length - HEADER));
		return all != null ? all : [];
	}

	public static function isHurt(t:Dynamic):Bool
	{
		if(t == null) return false;
		if(Std.isOfType(t, String)) return (t : String).toLowerCase() == 'hurt note';
		// old psych type ids, 3 was hurt note
		return Std.isOfType(t, Int) && (t : Int) == 3;
	}

	static function unfilterBin(raw:Bytes, recSize:Int):Bytes
	{
		if(raw.getInt32(24) & FLAG_FILTERED == 0) return raw;
		var n:Int = Std.int(raw.getDouble(8));
		var out:Bytes = Bytes.alloc(raw.length);
		out.blit(0, raw, 0, HEADER);
		unfilter(raw, HEADER, out, HEADER, n, recSize);
		return out;
	}

	public static function unfilter(src:Bytes, srcPos:Int, dst:Bytes, dstPos:Int, records:Int, recSize:Int):Void
	{
		var done:Int = 0;
		while (done < records) {
			var n:Int = records - done < FILTER_BLOCK ? records - done : FILTER_BLOCK;
			var inBase:Int = srcPos + done * recSize;
			var outBase:Int = dstPos + done * recSize;
			var prevLo:Int = 0, prevHi:Int = 0;
			for(i in 0...n) {
				var dLo:Int = src.get(inBase + i) | (src.get(inBase + n + i) << 8) | (src.get(inBase + 2 * n + i) << 16) | (src.get(inBase + 3 * n + i) << 24);
				var dHi:Int = src.get(inBase + 4 * n + i) | (src.get(inBase + 5 * n + i) << 8) | (src.get(inBase + 6 * n + i) << 16)
					| (src.get(inBase + 7 * n + i) << 24);
				var lo:Int = dLo + prevLo;
				var carry:Int = ((lo ^ 0x80000000) < (prevLo ^ 0x80000000)) ? 1 : 0;
				var hi:Int = dHi + prevHi + carry;
				prevLo = lo;
				prevHi = hi;
				var p:Int = outBase + i * recSize;
				dst.setInt32(p, lo);
				dst.setInt32(p + 4, hi);
				for(k in 8...recSize) dst.set(p + k, src.get(inBase + k * n + i));
			}
			done += n;
		}
	}
}

// one notes-NNNNN.bin, unpacked, buffers get reused
class NotesFile
{
	public var data:Bytes;
	public var at:Int = 0;
	public var count:Int = 0;

	var raw:Bytes;
	var comp:Bytes;

	public function new() {}

	public function load(zip:ZipReader, name:String):Void
	{
		var e:ZipEntry = zip.get(name);
		if(e == null) throw zip.path + ' has no ' + name;
		var size:Int = Std.int(e.size);
		if(raw == null || raw.length < size) raw = Bytes.alloc(size);
		if(e.method == ZipReader.STORE) zip.readRaw(e, 0, raw, 0, size);
		else {
			var c:Int = Std.int(e.compSize);
			if(comp == null || comp.length < c) comp = Bytes.alloc(c);
			zip.readRaw(e, 0, comp, 0, c);
			ZipReader.decompress(e.method, comp, 0, c, raw, 0, size);
		}
		if (raw.getInt32(0) != AdrChart.MAGIC_NOTES && raw.getInt32(0) != AdrChart.LEGACY_MAGIC_NOTES) throw 'busted $name in ${zip.path}';
		count = Std.int(raw.getDouble(8));
		data = raw;
		at = 32;
		if (raw.getInt32(24) & 1 != 0) {
			data = Bytes.alloc(count * 16);
			AdrChart.unfilter(raw, 32, data, 0, count, 16);
			at = 0;
		}
	}
}

class ZipEntry
{
	public var name:String;
	public var method:Int = 0;
	public var compSize:Float = 0;
	public var size:Float = 0;
	public var headerOffset:Float = 0;
	public var dataOffset:Float = -1;

	public function new(name:String)
		this.name = name;
}

class ZipReader
{
	public static inline var STORE = 0;
	inline public static var DEFLATE = 8;
	inline public static var LZMA = 14;
	inline public static var ZSTD:Int = 93;

	public var path(default, null):String;
	public var entries(default, null):Array<ZipEntry> = [];

	var byName:Map<String, ZipEntry> = new Map();
	var file:Int = -1;
	var size:Float = 0;
	var small:Bytes = Bytes.alloc(64);

	public function new(path:String)
	{
		this.path = path;
		file = NoteFixerIO.open(path, NoteFixerIO.READ);
		if (file < 0) throw 'cant open $path';
		size = NoteFixerIO.seekEnd(file);
		try readDirectory() catch (e:Dynamic) {
			close();
			throw e;
		}
	}

	public function close():Void
	{
		if(file >= 0) NoteFixerIO.close(file);
		file = -1;
	}

	public inline function get(name:String):ZipEntry
		return byName.get(name);

	function readDirectory():Void
	{
		if (size < 22) throw path + ' isnt an ADR chart (too small)';
		var tailLen:Int = Std.int(Math.min(size, 65557));
		var tail:Bytes = Bytes.alloc(tailLen);
		NoteFixerIO.readAt(file, size - tailLen, tail, 0, tailLen);
		var at:Int = tailLen - 22;
		while (at >= 0 && tail.getInt32(at) != 0x06054b50) at--;
		if(at < 0) throw '$path isnt an ADR chart (no zip dir)';
		var count:Float = tail.getUInt16(at + 10);
		var cdSize:Float = u32(tail, at + 12);
		var cdStart:Float = u32(tail, at + 16);
		if (at >= 20 && tail.getInt32(at - 20) == 0x07064b50) {
			var rec:Bytes = Bytes.alloc(56);
			NoteFixerIO.readAt(file, u64(tail, at - 20 + 8), rec, 0, 56);
			if (rec.getInt32(0) != 0x06064b50) throw 'busted zip64 dir in $path';
			count = u64(rec, 32);
			cdSize = u64(rec, 40);
			cdStart = u64(rec, 48);
		}
		if(cdSize > 1073741824.0) throw 'zip dir too big in ' + path;
		var cd:Bytes = Bytes.alloc(Std.int(cdSize));
		NoteFixerIO.readAt(file, cdStart, cd, 0, cd.length);
		var p:Int = 0;
		var n:Float = 0;
		while (n < count && p + 46 <= cd.length) {
			if(cd.getInt32(p) != 0x02014b50) throw 'busted zip dir in $path';
			var nameLen:Int = cd.getUInt16(p + 28);
			var extraLen:Int = cd.getUInt16(p + 30);
			var commentLen:Int = cd.getUInt16(p + 32);
			var e:ZipEntry = new ZipEntry(cd.getString(p + 46, nameLen));
			e.method = cd.getUInt16(p + 10);
			e.compSize = u32(cd, p + 20);
			e.size = u32(cd, p + 24);
			e.headerOffset = u32(cd, p + 42);
			var x:Int = p + 46 + nameLen;
			var xEnd:Int = x + extraLen;
			while (x + 4 <= xEnd) {
				var id:Int = cd.getUInt16(x);
				var len:Int = cd.getUInt16(x + 2);
				if(id == 0x0001) {
					var q:Int = x + 4;
					if(e.size == 4294967295.0 && q + 8 <= x + 4 + len) {
						e.size = u64(cd, q);
						q += 8;
					}
					if(e.compSize == 4294967295.0 && q + 8 <= x + 4 + len) {
						e.compSize = u64(cd, q);
						q += 8;
					}
					if(e.headerOffset == 4294967295.0 && q + 8 <= x + 4 + len) e.headerOffset = u64(cd, q);
				}
				x += 4 + len;
			}
			entries.push(e);
			byName.set(e.name, e);
			p = xEnd + commentLen;
			n++;
		}
	}

	function dataOffset(e:ZipEntry):Float
	{
		if(e.dataOffset >= 0) return e.dataOffset;
		NoteFixerIO.readAt(file, e.headerOffset, small, 0, 30);
		if(small.getInt32(0) != 0x04034b50) throw 'busted entry ' + e.name + ' in ' + path;
		e.dataOffset = e.headerOffset + 30 + small.getUInt16(26) + small.getUInt16(28);
		return e.dataOffset;
	}

	public function readRaw(e:ZipEntry, offset:Float, bytes:Bytes, pos:Int, len:Int):Void
		NoteFixerIO.readAt(file, dataOffset(e) + offset, bytes, pos, len);

	public function readEntry(e:ZipEntry):Bytes
	{
		if(e.size > 2147483000.0) throw '${e.name} is too fat to read in one go';
		var n:Int = Std.int(e.size);
		var out:Bytes = Bytes.alloc(n);
		if(e.method == STORE) {
			readRaw(e, 0, out, 0, n);
			return out;
		}
		var comp:Bytes = Bytes.alloc(Std.int(e.compSize));
		readRaw(e, 0, comp, 0, comp.length);
		decompress(e.method, comp, 0, comp.length, out, 0, n);
		return out;
	}

	public static function decompress(method:Int, src:Bytes, pos:Int, len:Int, dst:Bytes, dstPos:Int, dstLen:Int):Void
	{
		switch(method)
		{
			case STORE:
				dst.blit(dstPos, src, pos, len);
			case DEFLATE:
				var u:haxe.zip.Uncompress = new haxe.zip.Uncompress(-15);
				u.setFlushMode(haxe.zip.FlushMode.SYNC);
				var input:Bytes = (pos == 0 && len == src.length) ? src : src.sub(pos, len);
				var output:Bytes = (dstPos == 0 && dstLen == dst.length) ? dst : Bytes.alloc(dstLen);
				var srcAt:Int = 0, dstAt:Int = 0, guard:Int = 0;
				while (dstAt < dstLen) {
					var r = u.execute(input, srcAt, output, dstAt);
					srcAt += r.read;
					dstAt += r.write;
					if (r.done) break;
					if (r.read == 0 && r.write == 0 && ++guard > 4) break;
				}
				u.close();
				if(dstAt != dstLen) throw 'deflate broke ($dstAt/$dstLen bytes)';
				if (output != dst) dst.blit(dstPos, output, 0, dstLen);
			case LZMA:
				throw 'This pure-Haxe NoteFixer build cannot decode legacy ZIP-LZMA entries. Re-export the chart using Deflate or Store.';
			case ZSTD:
				throw 'This pure-Haxe NoteFixer build cannot decode legacy Zstandard entries. Re-export the chart using Deflate or Store.';
			default:
				throw 'what compression is $method';
		}
	}

	static inline function u32(b:Bytes, p:Int):Float
	{
		var v:Int = b.getInt32(p);
		return v < 0 ? v + 4294967296.0 : v;
	}

	static inline function u64(b:Bytes, p:Int):Float
		return u32(b, p) + u32(b, p + 4) * 4294967296.0;
}


private class FullNoteSink implements NoteSink
{
	var sections:Array<Dynamic>;
	public function new(sections:Array<Dynamic>) this.sections = sections;
	public function note(sec:Int, time:Float, lane:Int, len:Float, type:Dynamic):Void
	{
		if(sec < 0 || sec >= sections.length) return;
		var row:Array<Dynamic> = [time, lane, len];
		if(type != null) row.push(type);
		sections[sec].sectionNotes.push(row);
	}
	public function odd(sec:Int, data:Array<Dynamic>):Void
		if(sec >= 0 && sec < sections.length) sections[sec].sectionNotes.push(data);
}

// -----------------------------------------------------------------------------
// Merged from: chart/AdrChartWriter.hx
// -----------------------------------------------------------------------------

// notes(k) hands over section k's notes when the song doesnt carry them (editor saves)
// raw(k) is the editor's packed arrays (d = lane | type id << 8, ids index rawTypes), notes(k) is just the leftovers then
typedef AdrRaw = {t:Array<Float>, d:Array<Int>, l:Array<Float>};
typedef AdrPart = {name:String, song:Dynamic, ?notes:Int->Array<Dynamic>, ?raw:Int->AdrRaw, ?rawTypes:Array<String>, ?count:Float};

// Writes ADR packed chart bundles (.adr).
class AdrChartWriter
{
	public static var LEVELS:Array<String> = ['Auto', 'Store', 'Fastest', 'Fast', 'Normal', 'Maximum', 'Ultra'];
	public static var METHODS:Array<String> = ['Deflate'];
	public static var NOTES_PER_FILE:Array<String> = ['1M', '2M', '4M', '8M', '16M'];

	static inline var STORE = 0;
	inline static var DEFLATE = 8;

	static inline var HEADER:Int = 32;
	inline static var REC = 16;
	inline static var SEC_REC:Int = 40;
	static inline var FILTER_BLOCK:Int = 65536;
	static inline var MAGIC_NOTES:Int = 0x4E524441; // ADRN
	static inline var MAGIC_SECTIONS = 0x53524441; // ADRS
	static inline var MAGIC_EXTRAS:Int = 0x58524441; // ADRX
	inline static var MAGIC_LENGTHS:Int = 0x4C524441; // ADRL
	inline static var FLAG_FILTERED = 1;
	inline static var FLAG_SORTED = 2;

	public var method:String = 'Deflate';
	public var level:String = 'Normal';
	public var perFile:String = '4M';
	public var filter:Bool = true;
	public var threads:Int = 4;

	public var status:String = null;
	public var levelUsed:String = null;
	public var bytesOut:Float = 0;

	var total:Float = 0;
	var built:Float = 0;
	var packed:Int = 0;
	var jobs:Array<Job> = [];
	var lvl:Int = 5;
	var how:Int = DEFLATE;
	var tmp4:Bytes = Bytes.alloc(4);

	public function new() {}

	public function progress():Float
	{
		if(total <= 0) return 0;
		var b:Float = Math.min(1, built / total);
		var p:Float = jobs.length > 0 ? packed / jobs.length : 0;
		return b * 0.3 + p * 0.7;
	}

	public function write(path:String, parts:Array<AdrPart>):Void
	{
		total = 0;
		for(p in parts) total += p.count != null ? p.count : countNotes(p.song);
		levelUsed = level == 'Auto' ? autoLevel(total) : level;
		lvl = levelNumber(levelUsed);
		how = lvl <= 0 ? STORE : DEFLATE;
		crcTable();

		var name:String = haxe.io.Path.withoutExtension(haxe.io.Path.withoutDirectory(path.split('\\').join('/')));
		var metaParts:Array<Dynamic> = [];
		var mainSong:Dynamic = null;
		var mainEvents:Array<Dynamic> = null;
		for(i in 0...parts.length) {
			var prefix:String = i == 0 ? '' : 'part' + (i + 1) + '-';
			status = 'Packing ' + parts[i].name + '...';
			var r = buildPart(parts[i], prefix);
			Reflect.setField(r.meta, 'prefix', prefix);
			if(i == 0) {
				mainSong = r.song;
				mainEvents = r.events;
			} else {
				Reflect.setField(r.meta, 'song', r.song);
				Reflect.setField(r.meta, 'events', r.events);
			}
			metaParts.push(r.meta);
		}

		var evText:String = haxe.Json.stringify({song: {events: mainEvents != null ? mainEvents : []}}, mainEvents != null && mainEvents.length > 100000 ? null : '\t');
		jobs.push(Job.text(name + '-events.json', evText));
		var meta:Dynamic = {
			song: mainSong,
			adr: {
				format: 1,
				minReader: 1,
				madeBy: 'ADR Engine: v0.0.1',
				compression: levelUsed,
				method: how == STORE ? 'Store' : 'Deflate',
				filter: filter && lvl > 0,
				parts: metaParts
			}
		};
		jobs.push(Job.text(name + '-metadata.json', haxe.Json.stringify(meta, null, '\t')));

		status = 'Compressing (' + levelUsed + ')...';
		packAll();

		status = 'Writing file...';
		var tmp:String = path + '.saving';
		var zip:ZipOut = new ZipOut(tmp);
		try {
			for(j in jobs) zip.add(j.name, j.method, j.crc, j.size, j.out, j.outPos, j.outLen);
			zip.finish();
		} catch(e:Dynamic) {
			zip.abort();
			try sys.FileSystem.deleteFile(tmp) catch(_:Dynamic) {}
			throw e;
		}
		bytesOut = zip.written;
		jobs = [];
		if (sys.FileSystem.exists(path)) sys.FileSystem.deleteFile(path);
		sys.FileSystem.rename(tmp, path);
		status = null;
	}

	static function countNotes(song:Dynamic):Float
	{
		var n:Float = 0;
		var secs:Array<Dynamic> = song != null ? song.notes : null;
		if(secs != null) for(s in secs) {
			var l:Array<Dynamic> = s != null ? s.sectionNotes : null;
			if(l != null) n += l.length;
		}
		return n;
	}

	function packAll():Void
	{
		packed = 0;
		var want:Int = threads < 1 ? 1 : threads;
		if(want > jobs.length) want = jobs.length;

		var next:Int = 0;
		var err:String = null;
		var lock:sys.thread.Mutex = new sys.thread.Mutex();
		var doneLock:sys.thread.Lock = new sys.thread.Lock();
		var f:Bool = filter && lvl > 0;
		for (t in 0...want) {
			sys.thread.Thread.create(() -> {
				while (true) {
					lock.acquire();
					var i:Int = next++;
					var stop:Bool = err != null;
					lock.release();
					if(stop || i >= jobs.length) break;
					try jobs[i].run(how, lvl, f) catch (e:Dynamic) {
						lock.acquire();
						if(err == null) err = Std.string(e);
						lock.release();
					}
					lock.acquire();
					packed++;
					lock.release();
				}
				doneLock.release();
			});
		}
		for(t in 0...want) doneLock.wait();
		if(err != null) {
			var low:String = err.toLowerCase();
			if(low.indexOf('memory') >= 0 || low.indexOf('alloc') >= 0) throw 'out of ram compressing, lower the level or notes per file';
			throw err;
		}
	}

	function buildPart(part:AdrPart, prefix:String):{meta:Dynamic, song:Dynamic, events:Array<Dynamic>}
	{
		var song:Dynamic = part.song;
		var sections:Array<Dynamic> = song.notes != null ? song.notes : [];
		var secCount:Int = sections.length;
		var keys:Int = song.keyCount != null ? Std.int(song.keyCount) : 4;
		var per:Int = notesPerFile(perFile);

		var types:Array<Dynamic> = [null];
		var typeIds:Map<String, Int> = new Map();
		function typeOf(t:Dynamic):Int {
			if(t == null) return 0;
			var key:String = (Std.isOfType(t, String) ? 's' : Std.isOfType(t, Bool) ? 'b' : 'i') + Std.string(t);
			var id:Null<Int> = typeIds.get(key);
			if (id == null) {
				if(types.length >= 65535) return -1;
				id = types.length;
				types.push(t);
				typeIds.set(key, id);
			}
			return id;
		}
		// pack type id -> our type id, -2 = not looked up yet
		var rawTypes:Array<String> = part.rawTypes != null ? part.rawTypes : [null];
		var remap:Array<Int> = [for (_ in rawTypes) -2];

		var first:Float = Math.POSITIVE_INFINITY, last:Float = Math.NEGATIVE_INFINITY, prev:Float = Math.NEGATIVE_INFINITY;
		var sorted:Bool = true;
		var global:Float = 0;
		var maxLane:Int = 0;

		var fileIndex:Int = 0;
		var buf:Bytes = null;
		var inFile:Int = 0;
		function flushFile():Void {
			if (buf == null) return;
			header(buf, MAGIC_NOTES, REC, inFile, fileIndex * 1.0 * per, sorted ? FLAG_SORTED : 0);
			jobs.push(Job.bin(notesName(prefix, fileIndex), buf, HEADER + inFile * REC, inFile, REC, true));
			fileIndex++;
			buf = null;
			inFile = 0;
		}

		var secBytes:Bytes = Bytes.alloc(HEADER + secCount * SEC_REC);
		header(secBytes, MAGIC_SECTIONS, SEC_REC, secCount, 0, 0);
		var extras:Array<Dynamic> = [];
		var exact:haxe.io.BytesBuffer = new haxe.io.BytesBuffer();
		var exactCount:Int = 0;
		var info:SectionFields = new SectionFields(sections);

		for (k in 0...secCount) {
			var at:Int = HEADER + k * SEC_REC;
			var sec:Dynamic = sections[k];
			var secFirst:Float = global;
			var inSec:Float = 0;
			var raw:AdrRaw = part.raw != null ? part.raw(k) : null;
			// pulled out once, going through the struct per note is a dynamic lookup on cpp
			var rt:Array<Float> = raw != null ? raw.t : null;
			var rd:Array<Int> = raw != null ? raw.d : null;
			var rl:Array<Float> = raw != null ? raw.l : null;
			var rn:Int = rt != null ? rt.length : 0;
			var list:Array<Dynamic> = part.notes != null ? part.notes(k) : sec != null && Std.isOfType(sec.sectionNotes, Array) ? sec.sectionNotes : null;
			var all:Int = rn + (list != null ? list.length : 0);
			for (i in 0...all) {
				built++;
				var time:Float = 0;
				var lane:Int = 0;
				var len:Float = 0;
				var type:Int = 0;
				if(i < rn) {
					// packed notes, no arrays per note
					var d:Int = rd[i];
					var id:Int = d >>> 8;
					time = rt[i];
					lane = d & 0xFF;
					len = rl[i];
					type = id < remap.length ? remap[id] : -1;
					if(type == -2) type = remap[id] = typeOf(rawTypes[id]);
					if(type < 0 || Math.isNaN(time) || !Math.isFinite(time)) {
						var n:Array<Dynamic> = [time, lane, len];
						if(id != 0) n.push(id < rawTypes.length ? rawTypes[id] : null);
						extras.push([k, n]);
						continue;
					}
				} else {
					var v:Dynamic = list[i - rn];
					if(v == null || !Std.isOfType(v, Array)) continue;
					var n:Array<Dynamic> = v;
					if(n.length < 2) continue;
					var t:Dynamic = n[0];
					var l:Dynamic = n[1];
					var s:Dynamic = n.length > 2 ? n[2] : 0;
					var ok:Bool = n.length <= 4 && Std.isOfType(t, Float) && Std.isOfType(l, Int) && (s == null || Std.isOfType(s, Float));
					lane = ok ? l : 0;
					time = ok ? t : 0;
					if(ok && (lane < 0 || lane > 65535 || Math.isNaN(time) || !Math.isFinite(time))) ok = false;
					type = ok ? typeOf(n.length > 3 ? n[3] : null) : -1;
					if (!ok || type < 0) {
						extras.push([k, n]);
						continue;
					}
					len = s != null ? s : 0;
				}
				if(buf == null) buf = Bytes.alloc(HEADER + per * REC);
				var o:Int = HEADER + inFile * REC;
				buf.setDouble(o, time);
				buf.setFloat(o + 8, len);
				tmp4.setFloat(0, len);
				if (tmp4.getFloat(0) != len) {
					exact.addDouble(global);
					exact.addDouble(len);
					exactCount++;
				}
				buf.setUInt16(o + 12, lane);
				buf.setUInt16(o + 14, type);
				if (lane > maxLane) maxLane = lane;
				if(time < first) first = time;
				if (time > last) last = time;
				if(time < prev) sorted = false;
				prev = time;
				inFile++;
				inSec++;
				global++;
				if (inFile >= per) flushFile();
			}
			secBytes.setDouble(at, secFirst);
			secBytes.setInt32(at + 12, info.flags(k));
			secBytes.setDouble(at + 16, info.beats(k));
			secBytes.setDouble(at + 24, info.bpm(k));
			secBytes.setInt32(at + 36, 0);
			var hi:Float = Math.ffloor(inSec / 4294967296.0);
			var lo:Float = inSec - hi * 4294967296.0;
			secBytes.setInt32(at + 8, lo >= 2147483648.0 ? Std.int(lo - 4294967296.0) : Std.int(lo));
			secBytes.setInt32(at + 32, Std.int(hi));
		}
		flushFile();
		jobs.push(Job.bin('notes/' + prefix + 'sections.bin', secBytes, secBytes.length, secCount, SEC_REC, false));

		if (extras.length > 0) {
			var text:Bytes = Bytes.ofString(haxe.Serializer.run(extras));
			var b:Bytes = Bytes.alloc(HEADER + text.length);
			header(b, MAGIC_EXTRAS, 1, extras.length, 0, 0);
			b.blit(HEADER, text, 0, text.length);
			jobs.push(Job.bin('notes/' + prefix + 'extras.bin', b, b.length, 0, 1, false));
		}
		if(exactCount > 0) {
			var raw:Bytes = exact.getBytes();
			var b:Bytes = Bytes.alloc(HEADER + raw.length);
			header(b, MAGIC_LENGTHS, 16, exactCount, 0, 0);
			b.blit(HEADER, raw, 0, raw.length);
			jobs.push(Job.bin('notes/' + prefix + 'lengths.bin', b, b.length, 0, 1, false));
		}
		if (global == 0) first = last = 0;

		var songMeta:Dynamic = {};
		for(f in Reflect.fields(song)) if(f != 'notes' && f != 'events') Reflect.setField(songMeta, f, Reflect.field(song, f));
		if(Reflect.field(songMeta, 'keyCount') == null) Reflect.setField(songMeta, 'keyCount', keys);

		var meta:Dynamic = {
			name: part.name,
			noteCount: global,
			sectionCount: secCount,
			notesPerFile: per,
			noteFiles: fileIndex,
			keyCount: keys,
			maxLane: maxLane,
			types: types,
			extras: extras.length,
			exactLengths: exactCount,
			playOrder: sorted,
			firstTime: first,
			lastTime: last
		};
		var defaults:Dynamic = info.defaults();
		if(defaults != null) Reflect.setField(meta, 'sectionDefaults', defaults);
		var over:Dynamic = info.overrides();
		if(over != null) Reflect.setField(meta, 'sectionExtras', over);
		var ev:Array<Dynamic> = Std.isOfType(song.events, Array) ? song.events : [];
		return {meta: meta, song: songMeta, events: ev};
	}

	static inline function notesName(prefix:String, file:Int):String
		return 'notes/' + prefix + 'notes-' + StringTools.lpad(Std.string(file), '0', 5) + '.bin';

	static function header(b:Bytes, magic:Int, recSize:Int, count:Float, first:Float, flags:Int):Void
	{
		b.setInt32(0, magic);
		b.setUInt16(4, 1);
		b.setUInt16(6, recSize);
		b.setDouble(8, count);
		b.setDouble(16, first);
		b.setInt32(24, flags);
		b.setInt32(28, 0);
	}

	public static function notesPerFile(v:String):Int
	{
		return switch (v)
		{
			case '1M': 1 << 20;
			case '2M': 1 << 21;
			case '8M': 1 << 23;
			case '16M': 1 << 24;
			default: 1 << 22;
		}
	}

	static function levelNumber(v:String):Int
	{
		return switch (v)
		{
			case 'Store': 0;
			case 'Fastest': 1;
			case 'Fast': 3;
			case 'Maximum': 7;
			case 'Ultra': 9;
			default: 5;
		}
	}

	static function autoLevel(notes:Float):String
	{
		if (notes <= 4000000) return 'Ultra';
		if(notes <= 64000000) return 'Normal';
		if(notes <= 512000000) return 'Fast';
		return 'Fastest';
	}

	static var crcs:haxe.ds.Vector<Int> = null;

	static function crcTable():Void
	{
		if(crcs != null) return;
		var t:haxe.ds.Vector<Int> = new haxe.ds.Vector(256);
		for (i in 0...256) {
			var c:Int = i;
			for(k in 0...8) c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
			t[i] = c;
		}
		crcs = t;
	}

	public static function crc32(b:Bytes, pos:Int, len:Int):Int
	{
		var t:haxe.ds.Vector<Int> = crcs;
		var c:Int = ~0;
		for (i in pos...pos + len) c = t[(c ^ b.get(i)) & 0xFF] ^ (c >>> 8);
		return ~c;
	}

	// AdrChart.unfilter but backwards
	public static function filterBin(src:Bytes, srcPos:Int, dst:Bytes, dstPos:Int, records:Int, recSize:Int):Void
	{
		var done:Int = 0;
		while (done < records) {
			var n:Int = records - done < FILTER_BLOCK ? records - done : FILTER_BLOCK;
			var inBase:Int = srcPos + done * recSize;
			var outBase:Int = dstPos + done * recSize;
			var prevLo:Int = 0, prevHi:Int = 0;
			for(i in 0...n) {
				var p:Int = inBase + i * recSize;
				var lo:Int = src.getInt32(p);
				var hi:Int = src.getInt32(p + 4);
				var borrow:Int = ((lo ^ 0x80000000) < (prevLo ^ 0x80000000)) ? 1 : 0;
				var dLo:Int = lo - prevLo;
				var dHi:Int = hi - prevHi - borrow;
				prevLo = lo;
				prevHi = hi;
				dst.set(outBase + i, dLo & 0xFF);
				dst.set(outBase + n + i, (dLo >>> 8) & 0xFF);
				dst.set(outBase + 2 * n + i, (dLo >>> 16) & 0xFF);
				dst.set(outBase + 3 * n + i, (dLo >>> 24) & 0xFF);
				dst.set(outBase + 4 * n + i, dHi & 0xFF);
				dst.set(outBase + 5 * n + i, (dHi >>> 8) & 0xFF);
				dst.set(outBase + 6 * n + i, (dHi >>> 16) & 0xFF);
				dst.set(outBase + 7 * n + i, (dHi >>> 24) & 0xFF);
				for(k in 8...recSize) dst.set(outBase + k * n + i, src.get(p + k));
			}
			done += n;
		}
	}

	public static function deflateLevel(level:Int):Int
	{
		return switch (level)
		{
			case 0: 0;
			case 1: 1;
			case 3: 3;
			case 7: 8;
			case 9: 9;
			default: 6;
		}
	}


}

private class Job
{
	public var name:String;
	public var data:Bytes;
	public var len:Int;
	public var records:Int;
	public var recSize:Int;
	public var canFilter:Bool;
	public var isText:Bool = false;

	public var method:Int = 0;
	public var crc:Int = 0;
	public var size:Int = 0;
	public var out:Bytes;
	public var outPos:Int = 0;
	public var outLen:Int = 0;

	public function new() {}

	public static function bin(name:String, data:Bytes, len:Int, records:Int, recSize:Int, canFilter:Bool):Job
	{
		var j:Job = new Job();
		j.name = name;
		j.data = data;
		j.len = len;
		j.records = records;
		j.recSize = recSize;
		j.canFilter = canFilter;
		return j;
	}

	public static function text(name:String, s:String):Job
	{
		var b:Bytes = Bytes.ofString(s);
		var j:Job = bin(name, b, b.length, 0, 1, false);
		j.isText = true;
		return j;
	}

	public function run(how:Int, level:Int, filter:Bool):Void
	{
		var body:Bytes = data;
		if (filter && canFilter && records > 0) {
			body = Bytes.alloc(len);
			body.blit(0, data, 0, 32);
			body.setInt32(24, body.getInt32(24) | 1);
			AdrChartWriter.filterBin(data, 32, body, 32, records, recSize);
		}
		data = null;
		size = len;
		crc = AdrChartWriter.crc32(body, 0, len);
		// text is tiny, deflate is fine
		pack(isText && how != 0 ? 8 : how, level, body);
	}

	function pack(how:Int, level:Int, body:Bytes):Void
	{
		method = 0;
		out = body;
		outPos = 0;
		outLen = len;
		if(how == 0 || level <= 0 || len == 0) return;

		// Pure-Haxe backend: every compressed ZIP entry is emitted as standard Deflate (method 8).
		// This replaces the old native LZMA (14) and Zstandard (93) implementations.
		var input:Bytes = len == body.length ? body : body.sub(0, len);
		var z:Bytes = haxe.zip.Compress.run(input, AdrChartWriter.deflateLevel(level));
		// Compress.run emits a zlib wrapper; ZIP method 8 stores the raw Deflate payload.
		if (z.length >= 6 && z.length - 6 < len) {
			method = 8;
			out = z;
			outPos = 2;
			outLen = z.length - 6;
		}
	}
}

private class SectionFields
{
	static var STANDARD:Array<String> = ['sectionNotes', 'mustHitSection', 'gfSection', 'altAnim', 'changeBPM', 'bpm', 'sectionBeats'];

	var sections:Array<Dynamic>;
	var defaultValues:Map<String, String> = new Map();
	var defaultRaw:Dynamic = null;

	public function new(sections:Array<Dynamic>)
	{
		this.sections = sections;
		if(sections.length == 0 || sections[0] == null) return;
		var first:Dynamic = sections[0];
		var values:Map<String, String> = new Map();
		var keep:Array<String> = [];
		for(key in Reflect.fields(first)) {
			if (isStandard(first, key)) continue;
			var want:String = haxe.Json.stringify(Reflect.field(first, key));
			values.set(key, want);
			var same:Bool = true;
			var count:Int = 0;
			for(sec in sections) {
				if(sec == null) continue;
				if (++count > 4096) break;
				if(!Reflect.hasField(sec, key) || haxe.Json.stringify(Reflect.field(sec, key)) != want) {
					same = false;
					break;
				}
			}
			if (same) keep.push(key);
		}
		if(keep.length == 0) return;
		defaultRaw = {};
		for(key in keep) {
			defaultValues.set(key, values.get(key));
			Reflect.setField(defaultRaw, key, Reflect.field(first, key));
		}
	}

	static function isStandard(sec:Dynamic, key:String):Bool
	{
		if (!STANDARD.contains(key)) return false;
		var v:Dynamic = Reflect.field(sec, key);
		return switch (key)
		{
			case 'sectionNotes': true;
			case 'mustHitSection', 'gfSection', 'altAnim', 'changeBPM': Std.isOfType(v, Bool);
			default: Std.isOfType(v, Float);
		}
	}

	public function defaults():Dynamic
		return defaultRaw;

	public function flags(k:Int):Int
	{
		var sec:Dynamic = sections[k];
		if(sec == null) return 0;
		var f:Int = 0;
		f |= flag(sec, 'mustHitSection', 1, 16);
		f |= flag(sec, 'changeBPM', 2, 32);
		f |= flag(sec, 'altAnim', 4, 64);
		f |= flag(sec, 'gfSection', 8, 128);
		if(Std.isOfType(Reflect.field(sec, 'sectionBeats'), Float)) f |= 256;
		if (Std.isOfType(Reflect.field(sec, 'bpm'), Float)) f |= 512;
		return f;
	}

	static function flag(sec:Dynamic, key:String, on:Int, has:Int):Int
	{
		var v:Dynamic = Reflect.field(sec, key);
		if(!Std.isOfType(v, Bool)) return 0;
		return v == true ? on | has : has;
	}

	public function beats(k:Int):Float
	{
		var v:Dynamic = sections[k] != null ? Reflect.field(sections[k], 'sectionBeats') : null;
		return Std.isOfType(v, Float) ? v : 0;
	}

	public function bpm(k:Int):Float
	{
		var v:Dynamic = sections[k] != null ? Reflect.field(sections[k], 'bpm') : null;
		return Std.isOfType(v, Float) ? v : 0;
	}

	public function overrides():Dynamic
	{
		var out:Dynamic = null;
		for (k in 0...sections.length) {
			var sec:Dynamic = sections[k];
			if(sec == null) continue;
			var keys:Array<String> = Reflect.fields(sec);
			var x:Dynamic = null;
			for (key in keys) {
				if (isStandard(sec, key)) continue;
				var value:Dynamic = Reflect.field(sec, key);
				var def:Null<String> = defaultValues.get(key);
				if (def != null && haxe.Json.stringify(value) == def) continue;
				if (x == null) x = {};
				Reflect.setField(x, key, value);
			}
			var missing:Array<String> = null;
			for (key in defaultValues.keys()) if(!keys.contains(key)) {
				if(missing == null) missing = [];
				missing.push(key);
			}
			if(missing != null) {
				if (x == null) x = {};
				Reflect.setField(x, '~missing', missing);
			}
			if (x != null) {
				if (out == null) out = {};
				Reflect.setField(out, Std.string(k), x);
			}
		}
		return out;
	}
}

// tiny zip writer, zip64 past 4gb
private class ZipOut
{
	static inline var BIG:Float = 4294967295.0;

	public var written(default, null):Float = 0;

	var file:Int;
	var entries:Array<{name:String, method:Int, crc:Int, comp:Float, size:Float, offset:Float}> = [];
	var head:Bytes = Bytes.alloc(1024);
	var dosTime:Int;
	var dosDate:Int;

	public function new(path:String)
	{
		file = NoteFixerIO.open(path, NoteFixerIO.WRITE);
		if(file < 0) throw 'cant create $path';
		var now:Date = Date.now();
		dosTime = (now.getHours() << 11) | (now.getMinutes() << 5) | (now.getSeconds() >> 1);
		dosDate = ((now.getFullYear() - 1980) << 9) | ((now.getMonth() + 1) << 5) | now.getDate();
	}

	static inline function version(method:Int, zip64:Bool):Int
		return method == 14 || method == 93 ? 63 : zip64 ? 45 : 20;

	public function add(name:String, method:Int, crc:Int, size:Float, bytes:Bytes, pos:Int, len:Int):Void
	{
		var nameBytes:Bytes = Bytes.ofString(name);
		var zip64:Bool = len >= BIG || size >= BIG;
		var extraLen:Int = zip64 ? 20 : 0;
		var total:Int = 30 + nameBytes.length + extraLen;
		if(head.length < total) head = Bytes.alloc(total * 2);
		head.setInt32(0, 0x04034b50);
		head.setUInt16(4, version(method, zip64));
		head.setUInt16(6, 0x0800);
		head.setUInt16(8, method);
		head.setUInt16(10, dosTime);
		head.setUInt16(12, dosDate);
		head.setInt32(14, crc);
		u32(head, 18, zip64 ? BIG : len);
		u32(head, 22, zip64 ? BIG : size);
		head.setUInt16(26, nameBytes.length);
		head.setUInt16(28, extraLen);
		head.blit(30, nameBytes, 0, nameBytes.length);
		if (zip64) {
			var p:Int = 30 + nameBytes.length;
			head.setUInt16(p, 0x0001);
			head.setUInt16(p + 2, 16);
			u64(head, p + 4, size);
			u64(head, p + 12, len);
		}
		entries.push({name: name, method: method, crc: crc, comp: len, size: size, offset: written});
		put(head, 0, total);
		put(bytes, pos, len);
	}

	inline function put(bytes:Bytes, pos:Int, len:Int):Void
	{
		if(len <= 0) return;
		NoteFixerIO.write(file, bytes, pos, len);
		written += len;
	}

	public function finish():Void
	{
		var cdStart:Float = written;
		for (e in entries) {
			var nameBytes:Bytes = Bytes.ofString(e.name);
			var bigComp:Bool = e.comp >= BIG;
			var bigSize:Bool = e.size >= BIG;
			var bigOff:Bool = e.offset >= BIG;
			var extraData:Int = (bigSize ? 8 : 0) + (bigComp ? 8 : 0) + (bigOff ? 8 : 0);
			var extraLen:Int = extraData > 0 ? extraData + 4 : 0;
			var total:Int = 46 + nameBytes.length + extraLen;
			if(head.length < total) head = Bytes.alloc(total * 2);
			head.setInt32(0, 0x02014b50);
			head.setUInt16(4, 63);
			head.setUInt16(6, version(e.method, extraLen > 0));
			head.setUInt16(8, 0x0800);
			head.setUInt16(10, e.method);
			head.setUInt16(12, dosTime);
			head.setUInt16(14, dosDate);
			head.setInt32(16, e.crc);
			u32(head, 20, bigComp ? BIG : e.comp);
			u32(head, 24, bigSize ? BIG : e.size);
			head.setUInt16(28, nameBytes.length);
			head.setUInt16(30, extraLen);
			head.setUInt16(32, 0);
			head.setUInt16(34, 0);
			head.setUInt16(36, 0);
			head.setInt32(38, 0);
			u32(head, 42, bigOff ? BIG : e.offset);
			head.blit(46, nameBytes, 0, nameBytes.length);
			var p:Int = 46 + nameBytes.length;
			if(extraLen > 0) {
				head.setUInt16(p, 0x0001);
				head.setUInt16(p + 2, extraData);
				p += 4;
				if (bigSize) {
					u64(head, p, e.size);
					p += 8;
				}
				if(bigComp) {
					u64(head, p, e.comp);
					p += 8;
				}
				if(bigOff) u64(head, p, e.offset);
			}
			put(head, 0, total);
		}
		var cdSize:Float = written - cdStart;
		var count:Int = entries.length;
		var need64:Bool = count >= 0xFFFF || cdSize >= BIG || cdStart >= BIG;
		if(need64) {
			var z64At:Float = written;
			head.setInt32(0, 0x06064b50);
			u64(head, 4, 44);
			head.setUInt16(12, 63);
			head.setUInt16(14, 45);
			head.setInt32(16, 0);
			head.setInt32(20, 0);
			u64(head, 24, count);
			u64(head, 32, count);
			u64(head, 40, cdSize);
			u64(head, 48, cdStart);
			put(head, 0, 56);
			head.setInt32(0, 0x07064b50);
			head.setInt32(4, 0);
			u64(head, 8, z64At);
			head.setInt32(16, 1);
			put(head, 0, 20);
		}
		head.setInt32(0, 0x06054b50);
		head.setUInt16(4, 0);
		head.setUInt16(6, 0);
		head.setUInt16(8, need64 ? 0xFFFF : count);
		head.setUInt16(10, need64 ? 0xFFFF : count);
		u32(head, 12, need64 ? BIG : cdSize);
		u32(head, 16, need64 ? BIG : cdStart);
		head.setUInt16(20, 0);
		put(head, 0, 22);
		NoteFixerIO.flush(file);
		NoteFixerIO.close(file);
		file = -1;
	}

	public function abort():Void
	{
		if(file >= 0) NoteFixerIO.close(file);
		file = -1;
	}

	static inline function u32(b:Bytes, p:Int, v:Float):Void
		b.setInt32(p, v >= 2147483648.0 ? Std.int(v - 4294967296.0) : Std.int(v));

	static function u64(b:Bytes, p:Int, v:Float):Void
	{
		var hi:Float = Math.ffloor(v / 4294967296.0);
		u32(b, p, v - hi * 4294967296.0);
		u32(b, p + 4, hi);
	}
}

// -----------------------------------------------------------------------------
// Merged from: chart/ChartLoader.hx
// -----------------------------------------------------------------------------

#if sys
#end

class ChartLoader
{
	public static var status:String = null;
	public static var progress:Float = -1;

	public static function isChart(file:String):Bool
	{
		var lower:String = file.toLowerCase();
		if (!(StringTools.endsWith(lower, '.json') || AdrChart.isAdr(lower))) return false;
		var base:String = haxe.io.Path.withoutExtension(lower);
		return !(base == 'events' || StringTools.endsWith(base, '-events') || StringTools.endsWith(base, '-metadata') || base == 'metadata');
	}

	// Collect the main chart and compatible sidecar parts; native .adr bundles win over loose JSON.
	public static function splitFiles(main:String):Array<String>
	{
		var out:Array<String> = [main];
		#if sys
		// A split JSON manifest already resolves and streams its numbered parts.
		// Do not layer those parts again as independent charts.
		if (ChartJsonStream.isSplitChart(AdrChart.diskPath(main))) return out;
		#end
		var disk:String = AdrChart.diskPath(main).split('\\').join('/');
		var dir:String = haxe.io.Path.directory(disk);
		// main can be spelled differently than dir + name, so match by name or it gets loaded twice lmao
		var mainBase:String = haxe.io.Path.withoutExtension(haxe.io.Path.withoutDirectory(disk)).toLowerCase();
		var mainPart:Int = AdrChart.partOf(main);
		var mainAdr:Bool = AdrChart.isAdr(main);
		try {
			var names:Array<String> = sys.FileSystem.readDirectory(dir);
			names.sort((a, b) -> Reflect.compare(a.toLowerCase(), b.toLowerCase()));
			var bundles:Map<String, Bool> = new Map();
			var packed:Map<String, Array<String>> = new Map();
			for (n in names) if(AdrChart.isAdr(n)) {
				bundles.set(haxe.io.Path.withoutExtension(n).toLowerCase(), true);
				// bundles hold the other split jsons too, skip those or every note counts twice
				var pn:Array<String> = AdrChart.partNames(dir + '/' + n);
				packed.set(n, pn);
				for (x in pn) if (x != '') bundles.set(x, true);
			}
			for(n in names) {
				if (!isChart(n) || StringTools.startsWith(n.toLowerCase(), 'dialogue')) continue;
				var p:String = dir + '/' + n;
				if(sys.FileSystem.isDirectory(p)) continue;
				var base:String = haxe.io.Path.withoutExtension(n).toLowerCase();
				if(!AdrChart.isAdr(n)) {
					if (!bundles.exists(base) && base != mainBase) out.push(p);
					continue;
				}
				var pn:Array<String> = packed.get(n);
				for(i in 0...AdrChart.partCount(p)) {
					if(base == mainBase && i == mainPart) continue;
					// bundles get named after the song too, its only a dupe if main is the loose json
					if(!mainAdr && base != mainBase && pn != null && i < pn.length && pn[i] == mainBase) continue;
					out.push(i == 0 ? p : p + '#' + (i + 1));
				}
			}
		} catch(e:Dynamic) {
			trace('couldnt list split charts in $dir: $e');
		}
		return out;
	}

	public static function stampOf(path:String):String
	{
		var date:Float = 0;
		var disk:String = AdrChart.diskPath(path);
		try date = sys.FileSystem.stat(disk).mtime.getTime() catch(e:Dynamic) {}
		return NoteFixerIO.fileSize(disk) + ':' + date;
	}

	public static function read(path:String):JsonChart.ChartResult
	{
		var lower:String = path.toLowerCase();
		status = 'reading chart';
		progress = 0;
		var report:Float->Void = p -> progress = p;
		var r:JsonChart.ChartResult = null;
		try {
			if(AdrChart.isAdr(lower)) r = AdrChart.load(path, report);
			#if sys
			else if (ChartJsonStream.isSplitChart(AdrChart.diskPath(path))) r = readStreamed(path, report);
			#end
			else r = JsonChart.load(path, report);
			if(r.meta.customTypes) throw 'custom note types require the standard Note renderer';
		} catch(e:Dynamic) {
			// Haxe has no finally clause, so reset the loader state before rethrowing.
			status = null;
			progress = -1;
			throw e;
		}
		status = null;
		progress = -1;
		return r;
	}


	#if sys
	/**
	 * Convert ADR split-JSON/HSCB sidecars into the compact NoteBuilder without
	 * materializing the source chart's sectionNotes arrays.
	 */
	static function readStreamed(path:String, report:Float->Void):JsonChart.ChartResult
	{
		var song:Dynamic = ChartJsonStream.loadSong(AdrChart.diskPath(path));
		if (song == null) throw 'split chart stream returned no song metadata';
		var streamPath:String = Reflect.field(song, '__chartStreamPath');
		if (streamPath == null || streamPath.length == 0) throw 'split chart stream did not return a sidecar path';
		var reader:ChartJsonStream = null;
		var builder:NoteBuilder = null;
		var meta:ChartMeta = null;
		try
		{
			reader = ChartJsonStream.takePreparedReader(streamPath);
			var sections:Array<Dynamic> = Reflect.field(song, 'notes');
			if (sections == null) sections = [];
			meta = new ChartMeta();
			meta.song = Reflect.field(song, 'song') == null ? haxe.io.Path.withoutExtension(haxe.io.Path.withoutDirectory(path)) : Std.string(Reflect.field(song, 'song'));
			meta.bpm = song.bpm == null ? 100 : song.bpm;
			meta.speed = song.speed == null ? 1 : song.speed;
			meta.keys = song.keyCount == null ? 4 : Std.int(song.keyCount);
			meta.format = song.format == null ? 'psych_v1 split json' : Std.string(song.format) + ' split json';
			builder = new NoteBuilder(meta.keys);
			var psychV1:Bool = StringTools.startsWith(Std.string(Reflect.field(song, 'format')), 'psych_v1');
			var processed:Float = 0;
			while (true)
			{
				var record:Dynamic = reader.readNextRecord();
				if (record == null) break;
				var sectionIndex:Int = Std.int(Reflect.field(record, 'sectionIndex'));
				var row:Array<Dynamic> = cast Reflect.field(record, 'row');
				if (row == null || row.length < 2 || sectionIndex < 0 || sectionIndex >= sections.length) continue;
				var rawLane:Int = Std.int(row[1]);
				var noteType:Dynamic = row.length > 3 ? row[3] : null;
				if (noteType != null)
				{
					if (Std.string(noteType).toLowerCase() == 'hurt note')
					{
						builder.dropped++;
						continue;
					}
					meta.customTypes = true;
				}
				var section:Dynamic = sections[sectionIndex];
				var mustHit:Bool = section != null && Reflect.field(section, 'mustHitSection') == true;
				var firstHalf:Bool = rawLane % (meta.keys * 2) < meta.keys;
				var right:Bool = psychV1 ? firstHalf : firstHalf == mustHit;
				var time:Float = row[0] == null ? 0 : row[0];
				var sustain:Float = row.length > 2 && row[2] != null ? row[2] : 0;
				builder.add(time, builder.laneOf(rawLane, right), sustain);
				processed++;
				if (processed % 100000 == 0 && report != null) report(0.5);
			}
			builder.finish();
			meta.measure(builder);
			if (report != null) report(1);
		}
		catch (error:Dynamic)
		{
			if (reader != null) try reader.close() catch (closeError:Dynamic) {}
			ChartJsonStream.discardPreparedReader(streamPath);
			throw error;
		}
		ChartJsonStream.discardPreparedReader(streamPath);
		return {meta: meta, builder: builder};
	}
	#end

	static function readLayered(paths:Array<String>):JsonChart.ChartResult
	{
		var meta:ChartMeta = null;
		var builder:NoteBuilder = null;
		var parts:Array<ChartMeta.SplitPart> = [];
		var dropped:Float = 0;
		for (i in 0...paths.length) {
			var r:JsonChart.ChartResult = null;
			try {
				r = read(paths[i]);
				fourKeys(r.meta.keys, null);
			} catch(e:Dynamic) {
				// one busted chart shouldnt kill the whole song
				if (i == 0) throw e;
				trace('skipped split chart ${paths[i]}: $e');
				continue;
			}
			dropped += r.builder.dropped;
			if(r.meta.entries > 0) parts.push({speed: r.meta.speed, bpm: r.meta.bpm, startMs: r.meta.firstMs, endMs: r.meta.lastMs});
			if(builder == null) {
				meta = r.meta;
				builder = r.builder;
				continue;
			}
			for (l in 0...builder.laneCount) builder.lanes[l].takeFrom(r.builder.lanes[l]);
		}
		builder.dropped = dropped;
		builder.finish();
		meta.measure(builder);
		meta.parts = parts;
		meta.format = 'layered split (' + paths.length + ' charts)';
		return {meta: meta, builder: builder};
	}

	static function fourKeys(keys:Int, e:CacheEntry):CacheEntry
	{
		if(keys != 4) throw '$keys key chart, only 4k works for now';
		return e;
	}

	// editor chart straight from memory
	public static function fromSong(song:Dynamic, ?stash:Array<Array<Dynamic>>, ?more:NoteBuilder->Void):JsonChart.ChartResult
	{
		status = 'reading chart';
		var meta:ChartMeta = new ChartMeta();
		meta.format = 'psych 1.0 json';
		meta.song = song.song != null ? Std.string(song.song) : '';
		meta.bpm = song.bpm != null ? song.bpm : 100;
		meta.speed = song.speed != null ? song.speed : 1;
		meta.keys = 4;
		var b:NoteBuilder = new NoteBuilder(4);
		var secs:Array<Dynamic> = song.notes;
		for(i in 0...secs.length) {
			var list:Array<Dynamic> = stash != null && i < stash.length ? stash[i] : secs[i].sectionNotes;
			if(list == null) continue;
			for(n in list) {
				if(n == null) continue;
				if(Std.isOfType(n[3], String) && (n[3] : String).toLowerCase() == 'hurt note') {
					b.dropped++;
					continue;
				}
				if(n.length > 3 && n[3] != null) meta.customTypes = true;
				var lane:Int = Std.int(n[1]);
				var len:Float = n[2] != null ? n[2] : 0;
				b.add(n[0], b.laneOf(lane, lane % 8 < 4), Math.isNaN(len) ? 0 : len);
			}
		}
		if(more != null) more(b);
		b.finish();
		meta.measure(b);
		status = null;
		return {meta: meta, builder: b};
	}

	public static function stampOfAll(paths:Array<String>):String
		return paths.length == 1 ? stampOf(paths[0]) : [for (p in paths) haxe.io.Path.withoutDirectory(p) + '=' + stampOf(p)].join('|');

	public static function entryFor(cache:BinCache, key:String, paths:Array<String>, threads:Int):CacheEntry
	{
		var stamp:String = stampOfAll(paths);
		var hit:CacheEntry = cache.find(key, stamp);
		if (hit != null) return fourKeys(hit.keys, hit);
		var r = paths.length == 1 ? read(paths[0]) : readLayered(paths);
		fourKeys(r.meta.keys, null);
		status = 'making cache';
		var e:CacheEntry = cache.store(key, stamp, r.meta, r.builder, threads);
		status = null;
		return e;
	}
}

// -----------------------------------------------------------------------------
// Merged from: chart/ChartMeta.hx
// -----------------------------------------------------------------------------

typedef SplitPart = {speed:Float, bpm:Float, startMs:Float, endMs:Float};

class ChartMeta
{
	public var song:String = '';
	public var bpm:Float = 100;
	public var speed:Float = 1;
	public var keys:Int = 4;

	public var notes:Float = 0;

	public var entries:Float = 0;
	public var firstMs:Float = 0;
	public var lastMs:Float = 0;
	public var avgNps:Float = 0;
	public var peakNps:Float = 0;
	public var dropped:Float = 0;
	public var format:String = 'json';
	public var customTypes:Bool = false;
	public var parts:Array<SplitPart> = [];

	public function new() {}

	public function toObject():Dynamic
		return {
			song: song,
			bpm: bpm,
			speed: speed,
			keys: keys,
			notes: notes,
			entries: entries,
			firstMs: firstMs,
			lastMs: lastMs,
			avgNps: avgNps,
			peakNps: peakNps,
			dropped: dropped,
			format: format,
			customTypes: customTypes,
			parts: parts
		};

	public static function fromObject(o:Dynamic):ChartMeta
	{
		var m:ChartMeta = new ChartMeta();
		if (o == null) return m;
		m.song = o.song != null ? o.song : '';
		m.bpm = num(o.bpm, 100);
		m.speed = num(o.speed, 1);
		m.keys = Std.int(num(o.keys, 4));
		m.notes = num(o.notes, 0);
		m.entries = num(o.entries, 0);
		m.firstMs = num(o.firstMs, 0);
		m.lastMs = num(o.lastMs, 0);
		m.avgNps = num(o.avgNps, 0);
		m.peakNps = num(o.peakNps, 0);
		m.dropped = num(o.dropped, 0);
		m.format = o.format != null ? o.format : 'json';
		m.customTypes = o.customTypes == true;
		var parts:Array<Dynamic> = o.parts;
		if(parts != null)
			for (p in parts)
				m.parts.push({speed: num(p.speed, 1), bpm: num(p.bpm, 100), startMs: num(p.startMs, 0), endMs: num(p.endMs, 0)});
		return m;
	}

	static inline function num(v:Dynamic, fallback:Float):Float
	{
		if(v == null) return fallback;
		var f:Float = v;
		return Math.isNaN(f) ? fallback : f;
	}

	public function measure(b:NoteBuilder):Void
	{
		notes = 0;
		entries = 0;
		var first:Float = Math.POSITIVE_INFINITY, last:Float = Math.NEGATIVE_INFINITY;
		for(l in b.lanes) {
			notes += l.notes;
			entries += l.length;
			if(l.length > 0) {
				if (l.times[0] < first) first = l.times[0];
				if(l.times[l.length - 1] > last) last = l.times[l.length - 1];
			}
		}
		dropped = b.dropped;
		if (entries == 0) {
			firstMs = lastMs = 0;
			avgNps = peakNps = 0;
			return;
		}
		firstMs = first / 1000;
		lastMs = last / 1000;
		var span:Float = Math.max(1, lastMs - firstMs);
		avgNps = notes / (span / 1000);

		var buckets:Int = Std.int(Math.min(1 << 24, Math.ceil(span / 1000) + 1));
		var per:Array<Float> = [];
		per[buckets - 1] = 0;
		for(i in 0...buckets) per[i] = 0;
		for(l in b.lanes) {
			for (i in 0...l.length) {
				var k:Int = Std.int((l.times[i] / 1000 - firstMs) / 1000);
				if(k >= buckets) k = buckets - 1;
				per[k] += l.counts[i];
			}
		}
		var peak:Float = 0;
		for (v in per) if (v > peak) peak = v;
		peakNps = peak;
	}
}

// -----------------------------------------------------------------------------
// Merged from: chart/JsonChart.hx
// -----------------------------------------------------------------------------

class JsonChart
{
	inline static var CHUNK = 4 << 20;
	static inline var RAW_LANES = 64;
	static inline var WINDOW:Int = 1024;
	static inline var HURT:String = 'hurt note';

	public var progress(default, null):Float = 0;

	var file:Int = -1;
	var fileSize:Float = 0;
	var fileRead:Float = 0;
	var buf:Bytes;
	var data:Bytes;
	var pos:Int = 0;
	var end:Int = 0;
	var eof:Bool = false;
	var direct:Bool;
	var val:Float = 0;
	var hurtNote:Bool = false;

	var raw:Array<BuilderLane> = [];
	var sectionStarted:Bool = false;
	var pendTime:Array<Float> = [];
	var pendLane:Array<Int> = [];
	var pendLen:Array<Float> = [];
	var pendCount:Int = 0;
	var hurt:Float = 0;
	var badNotes:Float = 0;
	var customTypes:Bool = false;
	var sb:StringBuf = new StringBuf();

	// editor mode, notes go straight to the sink with their section
	var sink:NoteSink = null;
	var secIdx:Int = 0;
	var strAt:Int = 0;
	var lastType:String = null;

	public function new(direct:Bool = true)
	{
		this.direct = direct;
	}

	public static function load(path:String, ?onProgress:Float->Void):ChartResult
	{
		try {
			return new JsonChart(true).run(path, onProgress);
		} catch (e:LateMustHit) {
			return new JsonChart(false).run(path, onProgress);
		}
	}

	// the song with empty sectionNotes, every note went to the sink
	public static function editorLoad(path:String, sink:NoteSink, ?onProgress:Float->Void):Dynamic
	{
		var j:JsonChart = new JsonChart(false);
		j.sink = sink;
		return j.readRoot(path, onProgress);
	}

	function run(path:String, onProgress:Float->Void):ChartResult
		return finish(readRoot(path, onProgress), path);

	function readRoot(path:String, onProgress:Float->Void):Dynamic
	{
		file = NoteFixerIO.open(path, NoteFixerIO.READ);
		if (file < 0) throw 'cant open $path';
		fileSize = NoteFixerIO.seekEnd(file);
		NoteFixerIO.seek(file, 0);
		buf = Bytes.alloc(CHUNK);
		data = buf;
		var root:Dynamic = null;
		var reporter:Float->Void = onProgress;
		try {
			skipWs();

			if(pos + 2 < end && buf.get(pos) == 0xEF && buf.get(pos + 1) == 0xBB && buf.get(pos + 2) == 0xBF) pos += 3;
			lastReport = reporter;
			root = parseValue(null);
		} catch(e:Dynamic) {
			NoteFixerIO.close(file);
			throw e;
		}
		NoteFixerIO.close(file);
		buf = null;
		data = null;
		return root;
	}

	var lastReport:Float->Void = null;
	var reportAt:Float = 0;

	function finish(root:Dynamic, path:String):ChartResult
	{
		var song:Dynamic = root;
		if(root != null && Reflect.hasField(root, 'song') && !Std.isOfType(Reflect.field(root, 'song'), String)) song = Reflect.field(root, 'song');
		if (song == null) throw 'chart is empty';
		var meta:ChartMeta = new ChartMeta();
		meta.format = 'json';

		var notesField:Dynamic = Reflect.field(song, 'notes');
		if(notesField != null && !Std.isOfType(notesField, Array) && Reflect.isObject(notesField)) return vslice(song, notesField, meta, path);

		meta.song = str(Reflect.field(song, 'song'), haxe.io.Path.withoutExtension(haxe.io.Path.withoutDirectory(path)));
		meta.bpm = num(Reflect.field(song, 'bpm'), 100);
		meta.speed = num(Reflect.field(song, 'speed'), 1);
		var keys:Int = Std.int(num(Reflect.field(song, 'keyCount'), 4));
		if (keys < 1 || keys > 32) keys = 4;
		meta.keys = keys;
		var format:String = str(Reflect.field(song, 'format'), '');
		var v1:Bool = StringTools.startsWith(format, 'psych_v1');
		if (v1) meta.format = 'psych 1.0 json';

		var b:NoteBuilder = new NoteBuilder(keys);
		for (bucket in 0...raw.length) {
			var lane:BuilderLane = raw[bucket];
			if(lane == null || lane.length == 0) continue;
			var rawLane:Int = bucket >> 1;
			var must:Bool = bucket & 1 != 0;
			var firstHalf:Bool = rawLane % (keys * 2) < keys;
			var right:Bool = v1 ? firstHalf : firstHalf == must;
			b.lanes[b.laneOf(rawLane, right)].takeFrom(lane);
		}
		raw = null;
		b.dropped = hurt + badNotes;
		b.finish();
		meta.measure(b);
		return {meta: meta, builder: b};
	}

	function vslice(root:Dynamic, notes:Dynamic, meta:ChartMeta, path:String):ChartResult
	{
		var diffs:Array<String> = Reflect.fields(notes);
		var diff:String = null;
		for(want in ['hard', 'normal', 'easy']) if(diff == null && diffs.contains(want)) diff = want;
		if(diff == null) diff = diffs[0];
		meta.format = 'v-slice json';
		meta.song = haxe.io.Path.withoutExtension(haxe.io.Path.withoutDirectory(path));
		var speeds:Dynamic = Reflect.field(root, 'scrollSpeed');
		meta.speed = speeds != null && Reflect.isObject(speeds) ? num(Reflect.field(speeds, diff), num(Reflect.field(speeds, 'default'), 1)) : num(speeds, 1);
		meta.bpm = 100;

		try {
			var dir:String = haxe.io.Path.directory(path);
			var base:String = haxe.io.Path.withoutExtension(haxe.io.Path.withoutDirectory(path)).split('-chart')[0];
			var metaPath:String = dir + '/' + base + '-metadata.json';
			if (sys.FileSystem.exists(metaPath)) {
				var m:Dynamic = haxe.Json.parse(sys.io.File.getContent(metaPath));
				if(m.songName != null) meta.song = m.songName;
				var changes:Array<Dynamic> = m.timeChanges;
				if (changes != null && changes.length > 0) meta.bpm = num(changes[0].bpm, 100);
			}
		} catch (e:Dynamic) {}
		meta.keys = 4;
		var b:NoteBuilder = new NoteBuilder(4);
		var list:Array<Dynamic> = Reflect.field(notes, diff);
		if(list != null) for(n in list) {
			var d:Int = Std.int(num(n.d, -1));
			if(d < 0) continue;
			var kind:Dynamic = n.k;
			if (kind != null && Std.string(kind).toLowerCase().indexOf('hurt') != -1) {
				b.dropped++;
				continue;
			}
			if(kind != null) meta.customTypes = true;

			b.add(num(n.t, 0), b.laneOf(d % 4, d < 4), num(n.l, 0));
		}
		b.finish();
		meta.measure(b);
		return {meta: meta, builder: b};
	}

	function fill():Bool
	{
		if(pos < end) return true;
		pos = 0;
		end = 0;
		return readMore();
	}

	function ensure():Void
	{
		if(eof || end - pos >= WINDOW) return;
		var keep:Int = end - pos;
		if(keep > 0 && pos > 0) buf.blit(0, buf, pos, keep);
		pos = 0;
		end = keep;
		while (end < WINDOW && readMore()) {}
	}

	function readMore():Bool
	{
		if (eof) return false;
		var n:Int = NoteFixerIO.read(file, buf, end, CHUNK - end);
		if(n <= 0) {
			eof = true;
			return false;
		}
		end += n;
		fileRead += n;
		if(fileSize > 0) {
			progress = fileRead / fileSize;
			if(lastReport != null && progress - reportAt >= 0.002) {
				reportAt = progress;
				lastReport(progress);
			}
		}
		return true;
	}

	inline function peek():Int
		return pos < end ? buf.get(pos) : (fill() ? buf.get(pos) : -1);

	inline function next():Int
		return pos < end ? buf.get(pos++) : (fill() ? buf.get(pos++) : -1);

	inline function skipWs():Void
	{
		while (true) {
			var c:Int = peek();
			if (c == 32 || c == 10 || c == 13 || c == 9) pos++;
			else break;
		}
	}

	function expect(c:Int):Void
	{
		skipWs();
		var got:Int = next();
		if(got != c) throw 'bad json: wanted "' + String.fromCharCode(c) + '" got ' + (got < 0 ? 'eof' : '"' + String.fromCharCode(got) + '"')
			+ ' near byte ' + Std.int(fileRead - end + pos);
	}

	function parseValue(key:String):Dynamic
	{
		skipWs();
		var c:Int = peek();
		switch (c)
		{
			case '{'.code:
				return parseObject();
			case '['.code:
				if (key == 'sectionNotes') {
					streamSectionNotes(-1);
					return null;
				}
				return parseArray();
			case '"'.code:
				return parseString();
			case 't'.code:
				word('true');
				return true;
			case 'f'.code:
				word('false');
				return false;
			case 'n'.code:
				word('null');
				return null;
			default:
				return parseNumber();
		}
	}

	function word(w:String):Void
	{
		for(i in 0...w.length) if(next() != w.charCodeAt(i)) throw 'bad json: wanted $w';
	}

	function parseObject():Dynamic
	{
		expect('{'.code);
		var o:Dynamic = {};
		var hadNotes:Bool = false;
		var directUsed:Bool = false;
		var pendBefore:Int = pendCount;
		skipWs();
		if (peek() == '}'.code) {
			pos++;
			return o;
		}
		while (true) {
			skipWs();
			var k:String = parseString();
			expect(':'.code);
			if(k == 'sectionNotes' && sink != null) {
				hadNotes = true;
				skipWs();
				if(peek() == '['.code) streamSectionNotes(0);
				else parseValue(k);
				Reflect.setField(o, k, []);
			} else if (k == 'sectionNotes') {
				hadNotes = true;
				skipWs();
				if(peek() == '['.code) {
					var bit:Int = -1;
					if(direct && Reflect.hasField(o, 'mustHitSection')) {
						bit = Reflect.field(o, 'mustHitSection') == true ? 1 : 0;
						directUsed = true;
					}
					streamSectionNotes(bit);
				} else parseValue(k);
			} else {
				if(directUsed && k == 'mustHitSection') throw new LateMustHit();
				Reflect.setField(o, k, parseValue(k));
			}
			skipWs();
			var c:Int = next();
			if(c == ','.code) continue;
			if(c == '}'.code) break;
			throw 'bad json: no , or } in object';
		}
		if(hadNotes) {
			if(sink != null) secIdx++;
			else flushSection(o, pendBefore);
		}
		return o;
	}

	function parseArray():Array<Dynamic>
	{
		expect('['.code);
		var a:Array<Dynamic> = [];
		skipWs();
		if(peek() == ']'.code) {
			pos++;
			return a;
		}
		while (true) {
			a.push(parseValue(null));
			skipWs();
			var c:Int = next();
			if(c == ','.code) continue;
			if (c == ']'.code) break;
			throw 'bad json: no , or ] in array';
		}
		return a;
	}

	function parseString():String
	{
		skipWs();
		if (next() != '"'.code) throw 'bad json: wanted a string';

		var start:Int = pos;
		var i:Int = pos;
		while (i < end) {
			var c:Int = buf.get(i);
			if(c == '"'.code) {
				pos = i + 1;
				return buf.getString(start, i - start);
			}
			if(c == '\\'.code) break;
			i++;
		}
		var out:haxe.io.BytesBuffer = new haxe.io.BytesBuffer();
		while (true) {
			var c:Int = next();
			if (c < 0) throw 'bad json: string never ends';
			if(c == '"'.code) break;
			if (c == '\\'.code) {
				var e:Int = next();
				switch (e)
				{
					case 'n'.code: out.addByte(10);
					case 'r'.code: out.addByte(13);
					case 't'.code: out.addByte(9);
					case 'b'.code: out.addByte(8);
					case 'f'.code: out.addByte(12);
					case 'u'.code:
						var code:Int = 0;
						for (k in 0...4) {
							var h:Int = next();
							code = code * 16 + (h >= 97 ? h - 87 : h >= 65 ? h - 55 : h - 48);
						}
						addUtf8(out, code);
					default: out.addByte(e);
				}
			} else out.addByte(c);
		}
		return out.getBytes().toString();
	}

	static function addUtf8(out:haxe.io.BytesBuffer, c:Int):Void
	{
		if(c < 0x80) out.addByte(c);
		else if(c < 0x800) {
			out.addByte(0xC0 | (c >> 6));
			out.addByte(0x80 | (c & 63));
		} else {
			out.addByte(0xE0 | (c >> 12));
			out.addByte(0x80 | ((c >> 6) & 63));
			out.addByte(0x80 | (c & 63));
		}
	}

	static var POW10:Array<Float> = [for(i in 0...23) Math.pow(10, i)];

	function parseNumber():Float
	{
		skipWs();
		var neg:Bool = false;
		var c:Int = peek();
		if (c == '-'.code) {
			neg = true;
			pos++;
			c = peek();
		} else if (c == '+'.code) {
			pos++;
			c = peek();
		}
		var mant:Float = 0;
		var digits:Int = 0;
		var scale:Int = 0;
		var any:Bool = false;
		while (c >= 48 && c <= 57) {
			if(digits < 18) {
				mant = mant * 10 + (c - 48);
				if (mant != 0) digits++;
			} else scale++;
			any = true;
			pos++;
			c = peek();
		}
		if(c == '.'.code) {
			pos++;
			c = peek();
			while(c >= 48 && c <= 57) {
				if(digits < 18) {
					mant = mant * 10 + (c - 48);
					if (mant != 0) digits++;
					scale--;
				}
				any = true;
				pos++;
				c = peek();
			}
		}
		if (c == 'e'.code || c == 'E'.code) {
			pos++;
			c = peek();
			var eneg:Bool = false;
			if(c == '-'.code || c == '+'.code) {
				eneg = c == '-'.code;
				pos++;
				c = peek();
			}
			var e:Int = 0;
			while(c >= 48 && c <= 57) {
				if(e < 10000) e = e * 10 + (c - 48);
				pos++;
				c = peek();
			}
			scale += eneg ? -e : e;
		}
		if(!any) {
			if(c == 'N'.code) {
				word('NaN');
				return Math.NaN;
			}
			throw 'bad json: what is "' + (c < 0 ? 'eof' : String.fromCharCode(c)) + '" near byte ' + Std.int(fileRead - end + pos);
		}
		var v:Float = mant;
		if (scale != 0) {
			if(scale > 0) v = scale < 23 ? v * POW10[scale] : v * Math.pow(10, scale);
			else v = -scale < 23 ? v / POW10[-scale] : v / Math.pow(10, -scale);
		}
		return neg ? -v : v;
	}

	function streamSectionNotes(bit:Int):Void
	{
		expect('['.code);
		skipWs();
		if(peek() == ']'.code) {
			pos++;
			return;
		}
		while (true) {
			ensure();
			var f:Int = fastNote(bit);
			if(f == ','.code) continue;
			if (f == ']'.code) break;
			skipWs();
			if (peek() == '['.code) readNote(bit);
			else parseValue(null);
			skipWs();
			var c:Int = next();
			if(c == ','.code) continue;
			if (c == ']'.code) break;
			throw 'bad json: no , or ] in sectionNotes';
		}
	}

	function fastNote(bit:Int):Int
	{
		var d:Bytes = data;
		var lim:Int = end;
		var i:Int = skipWsAt(d, pos, lim);
		if(i >= lim || d.get(i) != '['.code) return 0;
		i = scanNum(d, skipWsAt(d, i + 1, lim), lim);
		if(i < 0) return 0;
		var time:Float = val;
		i = skipWsAt(d, i, lim);
		if(i >= lim || d.get(i) != ','.code) return 0;
		i = scanNum(d, skipWsAt(d, i + 1, lim), lim);
		if(i < 0) return 0;
		var lane:Float = val;
		if(sink != null && (lane < 0 || lane >= 256 || lane != Math.ffloor(lane))) return 0;
		var len:Float = 0;
		var isHurt:Bool = false;
		var type:String = null;
		var k:Int = 2;
		while (true) {
			i = skipWsAt(d, i, lim);
			if (i >= lim) return 0;
			var c:Int = d.get(i);
			if (c == ']'.code) break;
			if(c != ','.code) return 0;
			i = skipWsAt(d, i + 1, lim);
			if (i >= lim) return 0;
			c = d.get(i);
			if (k == 2) {
				i = scanNum(d, i, lim);
				if(i < 0) return 0;
				len = val;
			} else if (c == '"'.code) {
				i = scanStr(d, i + 1, lim);
				if(i < 0) return 0;
				if (k == 3 && hurtNote) isHurt = true;
				if (k == 3 && !hurtNote) customTypes = true;
				if(sink != null) {
					if(k != 3) return 0;
					type = typeAt(strAt, i - 1 - strAt);
				}
			} else if (sink != null && (k > 3 || c != 'n'.code)) {
				// number types, bools, extra stuff, let the slow path deal with it
				return 0;
			} else if (c == 't'.code) {
				if(!lit(d, i, lim, 't'.code, 'r'.code, 'u'.code, 'e'.code)) return 0;
				i += 4;
			} else if(c == 'f'.code) {
				if (i + 4 >= lim || d.get(i + 4) != 'e'.code || !lit(d, i, lim, 'f'.code, 'a'.code, 'l'.code, 's'.code)) return 0;
				i += 5;
			} else if(c == 'n'.code) {
				if (!lit(d, i, lim, 'n'.code, 'u'.code, 'l'.code, 'l'.code)) return 0;
				i += 4;
			} else {
				i = scanNum(d, i, lim);
				if(i < 0) return 0;
			}
			if ((k == 3 && c != 'n'.code && c != '"'.code) || k > 3) customTypes = true;
			k++;
		}
		i = skipWsAt(d, i + 1, lim);
		if(i >= lim) return 0;
		var sep:Int = d.get(i);
		if (sep != ','.code && sep != ']'.code) return 0;
		pos = i + 1;
		if(sink != null) {
			sink.note(secIdx, time, Std.int(lane), len, type);
			return sep;
		}
		if(isHurt) hurt++;
		else if(lane < 0 || lane >= RAW_LANES) badNotes++;
		else addNote(time, Std.int(lane), len, bit);
		return sep;
	}

	static inline function skipWsAt(d:Bytes, i:Int, lim:Int):Int
	{
		while(i < lim) {
			var c:Int = d.get(i);
			if(c == 32 || c == 10 || c == 13 || c == 9) i++;
			else break;
		}
		return i;
	}

	static inline function lit(d:Bytes, i:Int, lim:Int, a:Int, b:Int, c:Int, e:Int):Bool
		return i + 3 < lim && d.get(i) == a && d.get(i + 1) == b && d.get(i + 2) == c
			&& d.get(i + 3) == e;

	// same type string over and over, dont make a new one each time
	function typeAt(at:Int, len:Int):String
	{
		var t:String = lastType;
		if(t != null && t.length == len) {
			var same:Bool = true;
			for (j in 0...len) if (buf.get(at + j) != StringTools.fastCodeAt(t, j)) {
				same = false;
				break;
			}
			if(same) return t;
		}
		return lastType = buf.getString(at, len);
	}

	function scanStr(d:Bytes, i:Int, lim:Int):Int
	{
		var start:Int = i;
		strAt = i;
		while(i < lim) {
			var c:Int = d.get(i);
			if(c == '"'.code) break;
			if (c == '\\'.code || c >= 128) return -1;
			i++;
		}
		if(i >= lim) return -1;
		hurtNote = i - start == 9;
		if(hurtNote) for (j in 0...9) {
			var c:Int = d.get(start + j);
			if(c >= 'A'.code && c <= 'Z'.code) c += 32;
			if(c != StringTools.fastCodeAt(HURT, j)) {
				hurtNote = false;
				break;
			}
		}
		return i + 1;
	}

	function scanNum(d:Bytes, i:Int, lim:Int):Int
	{
		if(i >= lim) return -1;
		var c:Int = d.get(i);
		var neg:Bool = false;
		if (c == '-'.code) {
			neg = true;
			i++;
			c = i < lim ? d.get(i) : -1;
		}
		var mant:Float = 0;
		var digits:Int = 0;
		var scale:Int = 0;
		var any:Bool = false;
		while (c >= 48 && c <= 57) {
			if(digits < 18) {
				mant = mant * 10 + (c - 48);
				if (mant != 0) digits++;
			} else scale++;
			any = true;
			i++;
			c = i < lim ? d.get(i) : -1;
		}
		if(c == '.'.code) {
			i++;
			c = i < lim ? d.get(i) : -1;
			while(c >= 48 && c <= 57) {
				if(digits < 18) {
					mant = mant * 10 + (c - 48);
					if (mant != 0) digits++;
					scale--;
				}
				any = true;
				i++;
				c = i < lim ? d.get(i) : -1;
			}
		}
		if(!any || c < 0 || c == 'e'.code || c == 'E'.code || c == '.'.code) return -1;
		var v:Float = mant;
		if (scale != 0) {
			if(scale > 0) v = scale < 23 ? v * POW10[scale] : v * Math.pow(10, scale);
			else v = -scale < 23 ? v / POW10[-scale] : v / Math.pow(10, -scale);
		}
		val = neg ? -v : v;
		return i;
	}

	inline function addNote(time:Float, lane:Int, len:Float, bit:Int):Void
	{
		if(bit < 0) {
			pendTime[pendCount] = time;
			pendLane[pendCount] = lane;
			pendLen[pendCount] = len;
			pendCount++;
		} else {
			var bucket:Int = lane * 2 + bit;
			var l:BuilderLane = raw[bucket];
			if (l == null) raw[bucket] = l = new BuilderLane();
			l.add(Math.fround(time * 1000), len > 0 ? Math.fround(len * 1000) : 0, 1);
		}
	}

	function readNote(bit:Int):Void
	{
		if(sink != null) {
			sink.odd(secIdx, parseArray());
			return;
		}
		pos++;
		var time:Float = Math.NaN, lane:Float = -1, len:Float = 0;
		var i:Int = 0;
		var isHurt:Bool = false;
		skipWs();
		if(peek() == ']'.code) {
			pos++;
			badNotes++;
			return;
		}
		while (true) {
			skipWs();
			var c:Int = peek();
			if(i < 3 && (c == '-'.code || (c >= 48 && c <= 57) || c == '.'.code)) {
				var v:Float = parseNumber();
				if(i == 0) time = v;
				else if(i == 1) lane = v;
				else len = v;
			} else {
				var v:Dynamic = parseValue(null);
				if(i == 0) time = num(v, Math.NaN);
				else if (i == 1) lane = num(v, -1);
				else if(i == 2) len = num(v, 0);
				else if (i == 3 && Std.isOfType(v, String) && (v : String).toLowerCase() == 'hurt note') isHurt = true;
			}
			i++;
			skipWs();
			var d:Int = next();
			if(d == ','.code) continue;
			if (d == ']'.code) break;
			throw 'bad json: no , or ] in a note';
		}
		if(isHurt) {
			hurt++;
			return;
		}
		if(Math.isNaN(time) || lane < 0 || lane >= RAW_LANES) {
			badNotes++;
			return;
		}
		addNote(time, Std.int(lane), len, bit);
	}

	function flushSection(section:Dynamic, from:Int):Void
	{
		var must:Bool = Reflect.field(section, 'mustHitSection') == true;
		for(i in from...pendCount) {
			var bucket:Int = pendLane[i] * 2 + (must ? 1 : 0);
			var lane:BuilderLane = raw[bucket];
			if (lane == null) raw[bucket] = lane = new BuilderLane();
			var t:Float = pendTime[i];
			var l:Float = pendLen[i];
			lane.add(Math.fround(t * 1000), l > 0 ? Math.fround(l * 1000) : 0, 1);
		}
		pendCount = from;
		if (from == 0 && pendTime.length > 65536) {
			pendTime = [];
			pendLane = [];
			pendLen = [];
		}
	}

	static inline function num(v:Dynamic, fallback:Float):Float
	{
		if(v == null) return fallback;
		if(Std.isOfType(v, String)) {
			var f:Float = Std.parseFloat(v);
			return Math.isNaN(f) ? fallback : f;
		}
		if(Std.isOfType(v, Float) || Std.isOfType(v, Int)) {
			var f:Float = v;
			return Math.isNaN(f) ? fallback : f;
		}
		return fallback;
	}

	static inline function str(v:Dynamic, fallback:String):String
		return v == null ? fallback : Std.string(v);
}

typedef ChartResult = {meta:ChartMeta, builder:NoteBuilder};

class LateMustHit
{
	public function new() {}
}

// -----------------------------------------------------------------------------
// Merged from: chart/NoteBuilder.hx
// -----------------------------------------------------------------------------

class NoteBuilder
{
	public var keys(default, null):Int;
	public var laneCount(default, null):Int;
	public var lanes(default, null):Array<BuilderLane>;
	public var dropped:Float = 0;

	public function new(keys:Int)
	{
		this.keys = keys < 1 ? 4 : keys;
		laneCount = this.keys * 2;
		lanes = [for(i in 0...laneCount) new BuilderLane()];
	}

	public inline function add(timeMs:Float, lane:Int, lengthMs:Float):Void
	{
		if (Math.isNaN(timeMs) || lane < 0 || lane >= laneCount) {
			dropped++;
			return;
		}
		lanes[lane].add(Math.fround(timeMs * 1000), lengthMs > 0 ? Math.fround(lengthMs * 1000) : 0, 1);
	}

	public inline function laneOf(raw:Int, right:Bool):Int
		return (right ? keys : 0) + raw % keys;

	public function finish():Void
	{
		for(l in lanes) l.finish();
	}

	public function totalEntries():Float
	{
		var n:Float = 0;
		for(l in lanes) n += l.length;
		return n;
	}
}

class BuilderLane
{
	public var times:Array<Float> = [];
	public var counts:Array<Int> = [];

	public var lens:Array<Float> = [];
	public var length:Int = 0;
	public var notes:Float = 0;

	var sorted:Bool = true;
	var last:Float = Math.NEGATIVE_INFINITY;

	public function new() {}

	public inline function add(us:Float, lenUs:Float, count:Int):Void
	{
		notes += count;
		if(us == last) {
			var i:Int = length - 1;
			counts[i] += count;
			if(lenUs > lens[i]) lens[i] = lenUs;
			return;
		}
		if(us < last) sorted = false;
		times[length] = us;
		counts[length] = count;
		lens[length] = lenUs;
		length++;
		last = us;
	}

	public function takeFrom(o:BuilderLane):Void
	{
		if(o.length == 0) return;
		if(length == 0) {
			times = o.times;
			counts = o.counts;
			lens = o.lens;
			length = o.length;
			notes = o.notes;
			sorted = o.sorted;
			last = o.last;
		} else {
			for (i in 0...o.length) add(o.times[i], o.lens[i], o.counts[i]);
		}
		o.times = [];
		o.counts = [];
		o.lens = [];
		o.length = 0;
		o.notes = 0;
	}

	public function finish():Void
	{
		if(!sorted) {
			sortAll();
			mergeEqual();
			sorted = true;
		}
		last = length > 0 ? times[length - 1] : Math.NEGATIVE_INFINITY;
	}

	function sortAll():Void
	{
		var n:Int = length;
		var t:Array<Float> = times, c:Array<Int> = counts, l:Array<Float> = lens;
		var t2:Array<Float> = [], c2:Array<Int> = [], l2:Array<Float> = [];
		t2[n - 1] = 0;
		c2[n - 1] = 0;
		l2[n - 1] = 0;

		var runs:Array<Int> = [0];
		for (i in 1...n) if (t[i] < t[i - 1]) runs.push(i);
		runs.push(n);
		var bounds:Array<Int> = runs;
		while (bounds.length > 2) {
			var next:Array<Int> = [0];
			var r:Int = 0;
			while(r + 1 < bounds.length) {
				var a0:Int = bounds[r];
				var a1:Int = bounds[r + 1];
				var b1:Int = r + 2 < bounds.length ? bounds[r + 2] : a1;
				var i:Int = a0, j:Int = a1, k:Int = a0;
				while(i < a1 && j < b1) {
					if(t[j] < t[i]) {
						t2[k] = t[j];
						c2[k] = c[j];
						l2[k] = l[j];
						j++;
					} else {
						t2[k] = t[i];
						c2[k] = c[i];
						l2[k] = l[i];
						i++;
					}
					k++;
				}
				while (i < a1) {
					t2[k] = t[i];
					c2[k] = c[i];
					l2[k] = l[i];
					i++;
					k++;
				}
				while (j < b1) {
					t2[k] = t[j];
					c2[k] = c[j];
					l2[k] = l[j];
					j++;
					k++;
				}
				next.push(b1);
				r += 2;
			}
			bounds = next;
			var st = t; t = t2; t2 = st;
			var sc = c; c = c2; c2 = sc;
			var sl = l; l = l2; l2 = sl;
		}
		times = t;
		counts = c;
		lens = l;
	}

	function mergeEqual():Void
	{
		if (length == 0) return;
		var w:Int = 0;
		for(i in 1...length) {
			if(times[i] == times[w]) {
				counts[w] += counts[i];
				if (lens[i] > lens[w]) lens[w] = lens[i];
			} else {
				w++;
				times[w] = times[i];
				counts[w] = counts[i];
				lens[w] = lens[i];
			}
		}
		length = w + 1;
		times.resize(length);
		counts.resize(length);
		lens.resize(length);
	}
}

// -----------------------------------------------------------------------------
// Merged from: chart/NoteSink.hx
// -----------------------------------------------------------------------------

// the chart editor reads charts through this instead of making a million little arrays
interface NoteSink
{
	// raw lane, like note[1] in the json before any converting
	function note(sec:Int, time:Float, lane:Int, len:Float, type:Dynamic):Void;
	// anything weird (events in sectionNotes, extra fields), the whole note as is
	function odd(sec:Int, data:Array<Dynamic>):Void;
}

// -----------------------------------------------------------------------------
// Merged from: native/Native.hx
// -----------------------------------------------------------------------------

// Pure-Haxe replacement for the old C/C++ file and compression bridge.
// File access and compression now use Haxe APIs only; no native build bridge is required.
class NoteFixerIO
{
	inline public static var READ:Int = 0;
	inline public static var WRITE:Int = 1;
	inline public static var UPDATE:Int = 2;

	// Haxe's public FileInput/FileOutput seek API accepts Int offsets. Keep the
	// limitation explicit instead of silently overflowing large Float offsets.
	static inline var MAX_SEEK:Int = 2147483647;
	static var handles:Map<Int, Dynamic> = new Map();
	static var kinds:Map<Int, Int> = new Map();
	static var nextId:Int = 1;
	static var handleLock:sys.thread.Mutex = new sys.thread.Mutex();

	static function addHandle(handle:Dynamic, kind:Int):Int
	{
		handleLock.acquire();
		var id:Int = nextId++;
		if (nextId <= 0) nextId = 1;
		while (handles.exists(id)) {
			id = nextId++;
			if (nextId <= 0) nextId = 1;
		}
		handles.set(id, handle);
		kinds.set(id, kind);
		handleLock.release();
		return id;
	}

	static function getHandle(id:Int):Dynamic
	{
		handleLock.acquire();
		var h:Dynamic = handles.get(id);
		handleLock.release();
		if (h == null) throw 'invalid or closed file handle $id';
		return h;
	}

	static function getKind(id:Int):Int
	{
		handleLock.acquire();
		var k:Null<Int> = kinds.get(id);
		handleLock.release();
		if (k == null) throw 'invalid or closed file handle $id';
		return k;
	}

	static function checkedOffset(offset:Float):Int
	{
		if (!Math.isFinite(offset) || offset < 0 || offset > MAX_SEEK)
			throw 'pure-Haxe sys.io file streams support seek offsets up to 2 GiB; requested $offset';
		return Std.int(offset);
	}

	public static function open(path:String, mode:Int):Int
	{
		try {
			var h:Dynamic;
			switch (mode) {
				case READ: h = sys.io.File.read(path, true);
				case WRITE: h = sys.io.File.write(path, true);
				case UPDATE: h = sys.io.File.update(path, true);
				default: return -1;
			}
			return addHandle(h, mode);
		} catch (e:Dynamic) {
			return -1;
		}
	}

	public static function close(id:Int):Void
	{
		handleLock.acquire();
		var h:Dynamic = handles.get(id);
		handles.remove(id);
		kinds.remove(id);
		handleLock.release();
		if (h != null) h.close();
	}

	public static function read(id:Int, bytes:Bytes, pos:Int, len:Int):Int
	{
		if (len <= 0) return 0;
		if (pos < 0 || pos + len > bytes.length) throw 'read out of range';
		if (getKind(id) != READ) throw 'file handle is not open for reading';
		var input:sys.io.FileInput = cast getHandle(id);
		return input.readBytes(bytes, pos, len);
	}

	public static function readFully(id:Int, bytes:Bytes, pos:Int, len:Int):Void
	{
		var got:Int = 0;
		while (got < len) {
			var n:Int = read(id, bytes, pos + got, len - got);
			if (n <= 0) throw 'file ended early';
			got += n;
		}
	}

	public static function write(id:Int, bytes:Bytes, pos:Int, len:Int):Void
	{
		if (len <= 0) return;
		if (pos < 0 || pos + len > bytes.length) throw 'write out of range';
		var kind:Int = getKind(id);
		if (kind == READ) throw 'file handle is not open for writing';
		var output:sys.io.FileOutput = cast getHandle(id);
		var put:Int = output.writeBytes(bytes, pos, len);
		if (put != len) throw 'write failed';
	}

	public static function seek(id:Int, offset:Float):Void
	{
		var p:Int = checkedOffset(offset);
		if (getKind(id) == READ) {
			var input:sys.io.FileInput = cast getHandle(id);
			input.seek(p, sys.io.FileSeek.SeekBegin);
		} else {
			var output:sys.io.FileOutput = cast getHandle(id);
			output.seek(p, sys.io.FileSeek.SeekBegin);
		}
	}

	public static function seekEnd(id:Int):Float
	{
		if (getKind(id) == READ) {
			var input:sys.io.FileInput = cast getHandle(id);
			input.seek(0, sys.io.FileSeek.SeekEnd);
			var p:Int = input.tell();
			if (p < 0) throw 'file position exceeds the pure-Haxe stream limit';
			return p;
		}
		var output:sys.io.FileOutput = cast getHandle(id);
		output.seek(0, sys.io.FileSeek.SeekEnd);
		var p:Int = output.tell();
		if (p < 0) throw 'file position exceeds the pure-Haxe stream limit';
		return p;
	}

	public static function tell(id:Int):Float
	{
		if (getKind(id) == READ) {
			var input:sys.io.FileInput = cast getHandle(id);
			var p:Int = input.tell();
			if (p < 0) throw 'file position exceeds the pure-Haxe stream limit';
			return p;
		}
		var output:sys.io.FileOutput = cast getHandle(id);
		var p:Int = output.tell();
		if (p < 0) throw 'file position exceeds the pure-Haxe stream limit';
		return p;
	}

	public static function flush(id:Int):Void
	{
		if (getKind(id) == READ) return;
		var output:sys.io.FileOutput = cast getHandle(id);
		output.flush();
	}

	public static function readAt(id:Int, offset:Float, bytes:Bytes, pos:Int, len:Int):Void
	{
		if (len <= 0) return;
		seek(id, offset);
		readFully(id, bytes, pos, len);
	}

	public static function fileSize(path:String):Float
	{
		var f:Int = open(path, READ);
		if (f < 0) return -1;
		try {
			var n:Float = seekEnd(f);
			close(f);
			return n;
		} catch (e:Dynamic) {
			close(f);
			return -1;
		}
	}
}

// -----------------------------------------------------------------------------
// Merged from: play/Lanes.hx
// -----------------------------------------------------------------------------

class Lanes
{
	public static inline var LEFT = 0;
	inline public static var DOWN:Int = 1;
	public static inline var UP:Int = 2;
	public static inline var RIGHT = 3;
	public static inline var DIAMOND:Int = 4;
	public static inline var CIRCLE:Int = 5;

	public static var NOTE_ANIMS:Array<String> = ['purple', 'blue', 'green', 'red', 'rombus', 'circle'];
	public static var STRUM_ANIMS:Array<String> = ['arrowLEFT', 'arrowDOWN', 'arrowUP', 'arrowRIGHT', 'arrowROMBUS', 'arrowCIRCLE'];
	public static var PRESS_ANIMS:Array<String> = ['left', 'down', 'up', 'right', 'rombus', 'circle'];

	static inline var PURPLE:Int = 0;
	static inline var BLUE:Int = 1;
	static inline var GREEN:Int = 2;
	inline static var RED = 3;
	static inline var GREY = 4;
	inline static var YELLOW = 5;
	static inline var VIOLET = 6;
	inline static var DARK_RED:Int = 7;
	static inline var DARK_BLUE = 8;
	inline static var C_PURPLE:Int = 9;
	inline static var C_YELLOW:Int = 14;
	inline static var C_GREY:Int = 13;

	public static var RGB:Array<Array<Int>> = [
		[0xC24B99, 0xFFFFFF, 0x3C1F56], [0x00FFFF, 0xFFFFFF, 0x1542B7], [0x12FA05, 0xFFFFFF, 0x0A4447],
		[0xF9393F, 0xFFFFFF, 0x651038], [0x999999, 0xFFFFFF, 0x201E31], [0xFFFF00, 0xFFFFFF, 0x993300],
		[0x8B4AFF, 0xFFFFFF, 0x3B177D], [0xFF0000, 0xFFFFFF, 0x660000], [0x0033FF, 0xFFFFFF, 0x000066],
		[0xC24B99, 0xFFFFFF, 0x3C1F56], [0x00FFFF, 0xFFFFFF, 0x1542B7], [0x12FA05, 0xFFFFFF, 0x0A4447],
		[0xF9393F, 0xFFFFFF, 0x651038], [0xB8B8B8, 0xFFFFFF, 0x201E31], [0xFFFF00, 0xFFFFFF, 0x993300],
		[0x8B4AFF, 0xFFFFFF, 0x3B177D], [0xFF0000, 0xFFFFFF, 0x660000], [0x0033FF, 0xFFFFFF, 0x000066]
	];

	static var SHAPES:Array<Array<Int>> = [
		[DIAMOND],
		[LEFT, RIGHT],
		[LEFT, DIAMOND, RIGHT],
		[LEFT, DOWN, UP, RIGHT],
		[LEFT, DOWN, DIAMOND, UP, RIGHT],
		[LEFT, UP, RIGHT, LEFT, DOWN, RIGHT],
		[LEFT, UP, RIGHT, DIAMOND, LEFT, DOWN, RIGHT],
		[LEFT, DOWN, UP, RIGHT, LEFT, DOWN, UP, RIGHT],
		[LEFT, DOWN, UP, RIGHT, DIAMOND, LEFT, DOWN, UP, RIGHT]
	];

	static var COLORS:Array<Array<Int>> = [
		[GREY],
		[PURPLE, RED],
		[PURPLE, GREY, RED],
		[PURPLE, BLUE, GREEN, RED],
		[PURPLE, BLUE, GREY, GREEN, RED],
		[PURPLE, GREEN, RED, YELLOW, BLUE, DARK_BLUE],
		[PURPLE, GREEN, RED, GREY, YELLOW, BLUE, DARK_BLUE],
		[PURPLE, BLUE, GREEN, RED, YELLOW, VIOLET, DARK_RED, DARK_BLUE],
		[PURPLE, BLUE, GREEN, RED, GREY, YELLOW, VIOLET, DARK_RED, DARK_BLUE]
	];

	static inline var SIDE_WIDTH:Float = 600;
	public static inline var SWAG_WIDTH:Float = 160 * 0.7;

	public static function shape(keys:Int, lane:Int):Int
	{
		if (keys <= SHAPES.length) return SHAPES[keys - 1][lane];
		return big(keys, lane)[0];
	}

	public static function color(keys:Int, lane:Int):Int
	{
		if(keys <= COLORS.length) return COLORS[keys - 1][lane];
		return big(keys, lane)[1];
	}

	static function big(keys:Int, lane:Int):Array<Int>
	{
		var half:Int = keys >> 1;
		if(keys % 2 == 1 && lane == half) return [DIAMOND, GREY];
		var left:Bool = lane < half;
		var fromEdge:Int = left ? lane : keys - 1 - lane;
		var bands:Int = half >> 2;
		if(fromEdge >= bands * 4) return [CIRCLE, C_GREY];
		var band:Int = fromEdge >> 2;
		var pos:Int = left ? fromEdge % 4 : 3 - fromEdge % 4;
		var group:Int = band >> 1;
		if (band % 2 == 0) return [pos, (group % 2 == 1 ? YELLOW : PURPLE) + pos];
		return [CIRCLE, (group % 2 == 1 ? C_YELLOW : C_PURPLE) + pos];
	}

	public static function laneWidth(keys:Int):Float
	{
		var w:Float = SIDE_WIDTH / keys;
		return w < SWAG_WIDTH ? w : SWAG_WIDTH;
	}

	public static function scale(keys:Int):Float
	{
		var w:Float = SIDE_WIDTH / keys;
		return 0.7 * (w < SWAG_WIDTH ? w / SWAG_WIDTH : 1);
	}

	/**
	 * Match the X position used by PlayState.generateStaticArrows() and
	 * StrumNote.playerPosition(). Keeping one source of truth prevents the
	 * NoteFixer lanes from drifting a few pixels away from the receptors.
	 */
	public static function strumX(keys:Int, lane:Int, side:Int, middle:Bool):Float
	{
		var x:Float = middle ? PlayState.STRUM_X_MIDDLESCROLL : PlayState.STRUM_X;
		x += 50 + Note.swagWidth * lane;
		if (side == 1)
			x += FlxG.width / 2;
		else if (middle)
		{
			x += 310;
			if (lane > 1) x += FlxG.width / 2 + 25;
		}
		return x + ClientPrefs.data.noteOptimiserXOffset;
	}
}

// -----------------------------------------------------------------------------
// Merged from: play/NoteBlock.hx
// -----------------------------------------------------------------------------

class LaneData
{
	public var n:Int = 0;

	public var times:Array<Float>;

	public var cum:Array<Float>;

	public var lens:Array<Float>;

	public function new() {}

	public inline function lowerBound(t:Float):Int
	{
		var lo:Int = 0, hi:Int = n;
		while(lo < hi) {
			var mid:Int = (lo + hi) >>> 1;
			if(times[mid] < t) lo = mid + 1;
			else hi = mid;
		}
		return lo;
	}

	public inline function notesBefore(i:Int):Float
		return i <= 0 ? 0 : cum[i - 1];
}

class NoteBlock
{
	public var index:Int;

	public var startMs:Float;
	public var endMs:Float;
	public var lanes:Array<LaneData> = null;

	public var notes:Float = 0;

	public var drawn:Float = 0;

	public var before:Array<Float> = [0, 0];

	public function new(index:Int, startMs:Float, endMs:Float)
	{
		this.index = index;
		this.startMs = startMs;
		this.endMs = endMs;
	}

	public inline function loaded():Bool
		return lanes != null;
}

// -----------------------------------------------------------------------------
// Merged from: play/NoteFixerLayer.hx
// -----------------------------------------------------------------------------

// flixel quads, raw openfl drawQuads gave us black squares lol
class NoteFixerLayer extends FlxBasic
{
	inline static var MAX_QUADS = 400000;
	static inline var CONFIRM_FPS:Float = 24;

	public var store:NoteStore;
	public var skin(default, null):NoteSkin;

	public var downscroll:Bool = false;
	public var pxPerMs:Float = 0.45;

	public var skipPx:Float = 1;
	public var smooth:Bool = false;

	public var strumX:Array<Float> = [];
	public var strumY:Float = 50;

	public var farY:Float = 720;

	public var showNotes:Bool = true;
	// PlayState uses the standard StrumNote sprites as a separate topmost layer.
	// Keep this false there to avoid drawing a second, batched set of receptors.
	public var showStrums:Bool = true;
	public var drawHolds:Bool = true;
	public var showOpponent:Bool = true;
	public var lightOpp:Bool = true;
	public var lightPlayer:Bool = true;

	public var litMs:Float = 150;

	public var stepMs:Float = 150;
	public var splashPlayer:Bool = true;
	public var splashOpp:Bool = false;

	public var drawnNotes(default, null):Int = 0;
	public var skippedNotes(default, null):Float = 0;
	public var maxDrawn(default, null):Int = 0;
	public var maxSkipped(default, null):Float = 0;
	public var mergedNotes(default, null):Float = 0;
	public var maxMerged(default, null):Float = 0;

	var graphic:FlxGraphic;
	var frames:Array<FlxFrame> = [];
	var mtx:FlxMatrix = new FlxMatrix();
	var tint:Array<ColorTransform> = [new ColorTransform(), new ColorTransform()];
	var sideQuads:Array<Int> = [0, 0];

	var sideIndices:Array<Vector<Int>> = [new Vector<Int>(), new Vector<Int>()];
	var sideTransforms:Array<Vector<Float>> = [new Vector<Float>(), new Vector<Float>()];
	var indices:Vector<Int>;
	var transforms:Vector<Float>;
	var quads:Int = 0;
	var quadLimit:Int = MAX_QUADS;

	var lastHit:Array<Float> = [];
	var lastLen:Array<Float> = [];

	// manual play, NoteFixer fills these
	public var manual:Bool = false;
	public var nearY:Float = 0;
	public var skipBefore:Float = Math.NEGATIVE_INFINITY;
	public var hitT:Array<Float> = [];
	public var hitLen:Array<Float> = [];
	public var splashT:Array<Float> = [];
	public var pressT:Array<Float> = [];
	public var pressed:Array<Bool> = [];
	public var hits:Array<Array<Float>> = [];

	public function new(store:NoteStore, skin:NoteSkin)
	{
		super();
		this.store = store;
		this.skin = skin;
		active = false;
		graphic = FlxGraphic.fromBitmapData(skin.atlas, false, null, false);
		graphic.persist = true;
		graphic.destroyOnNoUse = false;
		var r:Vector<Float> = skin.rects;
		for (i in 0...Std.int(r.length / 4)) {
			var f:FlxFrame = @:privateAccess new FlxFrame(graphic);
			f.frame = FlxRect.get(r[i * 4], r[i * 4 + 1], r[i * 4 + 2], r[i * 4 + 3]);
			frames.push(f);
		}
		for (l in 0...store.laneCount) {
			hitT.push(Math.NEGATIVE_INFINITY);
			hitLen.push(0);
			splashT.push(Math.NEGATIVE_INFINITY);
			pressT.push(Math.NEGATIVE_INFINITY);
			pressed.push(false);
			hits.push([]);
		}
	}

	inline function mine(l:Int):Bool
		return manual && l >= store.keys;

	public function setOpponentAlpha(a:Float):Void
		tint[NoteStore.OPP].alphaMultiplier = a;

	inline function quad(id:Int, x:Float, y:Float, sx:Float, sy:Float):Void
	{
		if(id >= 0 && quads < quadLimit) {
			indices[quads] = id;
			var o:Int = quads * 6;
			transforms[o] = sx;
			transforms[o + 1] = 0;
			transforms[o + 2] = 0;
			transforms[o + 3] = sy;
			transforms[o + 4] = x;
			transforms[o + 5] = y;
			quads++;
		}
	}

	inline function centred(id:Int, cx:Float, cy:Float):Void
	{
		if (id >= 0) quad(id, cx - skin.tileW[id] / 2, cy - skin.tileH[id] / 2, 1, 1);
	}

	public function render(songTime:Float):Void
	{
		drawnNotes = 0;
		skippedNotes = 0;
		mergedNotes = 0;
		var keys:Int = store.keys;
		for (l in 0...store.laneCount) {
			if(mine(l)) {
				lastHit[l] = hitT[l];
				lastLen[l] = hitLen[l];
				continue;
			}
			lastHit[l] = store.lastBefore(l, songTime);
			lastLen[l] = store.lastLen;
		}
		for (side in 0...2) {
			quads = 0;
			quadLimit = MAX_QUADS;
			indices = sideIndices[side];
			transforms = sideTransforms[side];
			if (side == NoteStore.PLAYER || showOpponent) {
				// Reserve slots for receptors and splashes so dense charts cannot crowd them out.
				quadLimit = MAX_QUADS - keys * 2;
				if(showNotes) for(k in 0...keys) drawLane(side * keys + k, songTime);
				// Gameplay uses the standard animated StrumNote group as a separate
				// layer above the scrolling notes. Keep this disabled there to avoid
				// drawing a duplicate set of batched receptors.
				quadLimit = MAX_QUADS;
				if (showStrums) for (k in 0...keys) drawStrum(side * keys + k, songTime);
				// Hit splashes intentionally remain above notes and receptors.
				if (side == NoteStore.PLAYER ? splashPlayer : splashOpp) for (k in 0...keys) drawSplash(side * keys + k, songTime);
			}
			indices.length = quads;
			transforms.length = quads * 6;
			sideQuads[side] = quads;
		}
		if(drawnNotes > maxDrawn) maxDrawn = drawnNotes;
		if(skippedNotes > maxSkipped) maxSkipped = skippedNotes;
		if(mergedNotes > maxMerged) maxMerged = mergedNotes;
	}

	inline function centreX(l:Int):Float
	{
		var k:Int = l % store.keys;
		return strumX[l] + skin.tileW[skin.strum[k]] / 2;
	}

	inline function centreY(l:Int):Float
		return strumY + skin.tileH[skin.strum[l % store.keys]] / 2;

	function drawStrum(l:Int, t:Float):Void
	{
		var k:Int = l % store.keys;
		var cx:Float = centreX(l), cy:Float = centreY(l);
		var lit:Bool = l < store.keys ? lightOpp : lightPlayer;
		var frames:Array<Int> = skin.confirm[k];
		if(mine(l)) {
			// psych style: confirm while you hold, press anim on a whiff
			if (pressed[l]) {
				if(lastHit[l] >= pressT[l] && frames.length > 0) {
					confirm(frames, l, t, cx, cy);
					return;
				}
				var pf:Array<Int> = skin.press[k];
				if(pf.length > 0) {
					var f:Int = Std.int((t - pressT[l]) / 1000 * CONFIRM_FPS);
					if(f >= pf.length) f = pf.length - 1;
					centred(pf[f], cx, cy);
					return;
				}
			}
			centred(skin.strum[k], cx, cy);
			return;
		}
		if(lit && frames.length > 0) {
			var hit:Float = lastHit[l];
			var holding:Bool = lastLen[l] > 0 && hit + lastLen[l] > t;
			if(holding || t - hit < litMs) {
				confirm(frames, l, t, cx, cy);
				return;
			}
		}
		centred(skin.strum[k], cx, cy);
	}

	function confirm(frames:Array<Int>, l:Int, t:Float, cx:Float, cy:Float):Void
	{
		var since:Float = t - lastHit[l];
		var holding:Bool = lastLen[l] > 0 && lastHit[l] + lastLen[l] > t;
		var age:Float = holding && since > stepMs ? since % stepMs : since;
		var f:Int = Std.int(age / 1000 * CONFIRM_FPS);
		if(f >= frames.length) f = frames.length - 1;
		if (f < 0) f = 0;
		centred(frames[f], cx, cy);
	}

	function drawSplash(l:Int, t:Float):Void
	{
		var k:Int = l % store.keys;
		if(k >= skin.splash.length) return;
		var hit:Float = mine(l) ? splashT[l] : lastHit[l];
		var since:Float = t - hit;
		if(since < 0 || since > 1000) return;
		var anims:Array<Array<Int>> = skin.splash[k];
		if(anims.length == 0) return;

		var h:Int = Std.int(Math.abs(hit * 7.31)) & 0xFFFF;
		var a:Int = h % anims.length;
		var fps:Float = skin.splashFps[0] + (h >> 4) % (skin.splashFps[1] - skin.splashFps[0] + 1);
		var f:Int = Std.int(since / 1000 * fps);
		var frames:Array<Int> = anims[a];
		if(f >= frames.length) return;
		var off:Array<Float> = skin.splashOff[k][a];
		quad(frames[f], strumX[l] + off[0], strumY + off[1], 1, 1);
	}

	function drawLane(l:Int, songTime:Float):Void
	{
		var blocks:Array<NoteBlock> = store.blocks;
		if(blocks.length == 0) return;
		var k:Int = l % store.keys;
		var dir:Float = downscroll ? -1 : 1;
		var cx:Float = centreX(l);
		var sy:Float = centreY(l);
		var span:Float = Math.abs(farY - sy);
		var noteH:Float = skin.note[k] >= 0 ? skin.tileH[skin.note[k]] : 0;
		var tEnd:Float = songTime + (span + noteH) / pxPerMs;
		var skipMs:Float = skipPx > 0 ? skipPx / pxPerMs : 0;
		var noteId:Int = skin.note[k];
		var holds:Bool = drawHolds && skin.holdPiece[k] >= 0;

		if(holds && lastLen[l] > 0 && lastHit[l] + lastLen[l] > songTime)
			hold(k, cx, sy, songTime, lastHit[l] + lastLen[l], tEnd, songTime, dir);

		// The cache stores finalized lane times in ascending order. Render them in
		// reverse time order (far-to-near), matching FlxSort.byY: the notes nearest
		// the receptor are submitted last and therefore draw over farther notes.
		var own:Bool = mine(l);
		var from:Float = own ? Math.max(skipBefore, songTime - (Math.abs(sy - nearY) + noteH) / pxPerMs) : songTime;
		var hl:Array<Float> = hits[l];
		while (hl.length > 0 && hl[0] < from) hl.shift();
		var h:Int = hl.length - 1;

		var lastDrawn:Float = Math.POSITIVE_INFINITY;
		var firstBlock:Int = store.blockAt(from);
		var lastBlock:Int = store.blockAt(tEnd);
		if(lastBlock >= blocks.length) lastBlock = blocks.length - 1;
		while(lastBlock >= firstBlock && blocks[lastBlock].startMs >= tEnd) lastBlock--;
		var b:Int = lastBlock;
		while (b >= firstBlock) {
			var block:NoteBlock = blocks[b];
			if(block.endMs < from) break;
			b--;
			var lanes:Array<LaneData> = block.lanes;
			if(lanes == null) continue;
			var lane:LaneData = lanes[l];
			var times:Array<Float> = lane.times;
			var lens:Array<Float> = holds ? lane.lens : null;
			var first:Int = lane.lowerBound(from);
			var end:Int = lane.lowerBound(tEnd);
			var i:Int = end - 1;
			while (i >= first) {
				var t:Float = times[i];
				if(own && h >= 0) {
					while (h >= 0 && hl[h] > t) h--;
					if (h >= 0 && hl[h] == t) {
						i--;
						continue;
					}
				}
				if (skipMs > 0 && lastDrawn - t < skipMs) {
					var next:Int = upperBoundTo(times, lastDrawn - skipMs, first, i + 1);
					skippedNotes += i - next + 1;
					i = next - 1;
					continue;
				}
				var y:Float = sy + dir * (t - songTime) * pxPerMs;
				if(lens != null && lens[i] > 0) hold(k, cx, y, t, t + lens[i], tEnd, songTime, dir);
				centred(noteId, cx, y);
				drawnNotes++;
				lastDrawn = t;
				i--;
			}
			mergedNotes += lane.notesBefore(end) - lane.notesBefore(first) - (end - first);
		}
	}

	function hold(k:Int, cx:Float, fromY:Float, fromT:Float, endT:Float, tEnd:Float, songTime:Float, dir:Float):Void
	{
		var piece:Int = skin.holdPiece[k];
		var cap:Int = skin.holdEnd[k];
		var pw:Float = skin.tileW[piece];
		var capped:Bool = endT < tEnd && cap >= 0;
		var stopT:Float = capped ? endT : tEnd;
		var len:Float = (stopT - fromT) * pxPerMs;
		if(len >= 0.5) {
			var y:Float = dir > 0 ? fromY : fromY - len;
			quad(piece, cx - pw / 2, y, 1, len / skin.tileH[piece]);
		}
		if (capped) {
			var endY:Float = fromY + dir * (len - 1);
			var cw:Float = skin.tileW[cap];
			var ch:Float = skin.tileH[cap];

			if (dir > 0) quad(cap, cx - cw / 2, endY, 1, 1);
			else quad(cap, cx - cw / 2, endY, 1, -1);
		}
	}

	// First element greater than t in the [from, to) range. Used by the
	// reverse renderer to skip dense notes without walking each skipped entry.
	static inline function upperBoundTo(a:Array<Float>, t:Float, from:Int, to:Int):Int
	{
		var lo:Int = from, hi:Int = to;
		while(lo < hi) {
			var mid:Int = (lo + hi) >>> 1;
			if(a[mid] <= t) lo = mid + 1;
			else hi = mid;
		}
		return lo;
	}

	override function draw():Void
	{
		if (graphic == null) return;
		for (cam in cameras) {
			if(cam == null || !cam.visible || !cam.exists) continue;
			for (side in 0...2) {
				var n:Int = sideQuads[side];
				if(n == 0) continue;
				var ids:Vector<Int> = sideIndices[side];
				var tr:Vector<Float> = sideTransforms[side];
				var ct:ColorTransform = tint[side];
				var item:FlxDrawQuadsItem = cam.startQuadBatch(graphic, false, false, null, smooth, null);
				for (q in 0...n) {
					var o:Int = q * 6;
					mtx.setTo(tr[o], tr[o + 1], tr[o + 2], tr[o + 3], tr[o + 4], tr[o + 5]);
					item.addQuad(frames[ids[q]], mtx, ct);
				}
			}
		}
	}

	override function destroy():Void
	{
		for (f in frames) f.destroy();
		frames = [];
		if(graphic != null) {
			graphic.persist = false;
			graphic.destroy();
		}
		graphic = null;
		if(skin != null) skin.dispose();
		skin = null;
		super.destroy();
	}
}

// -----------------------------------------------------------------------------
// Merged from: play/NoteSkin.hx
// -----------------------------------------------------------------------------

typedef SubTex =
{
	name:String,
	x:Int,
	y:Int,
	w:Int,
	h:Int,
	rot:Bool,
	fx:Int,
	fy:Int,
	fw:Int,
	fh:Int
}

class Sparrow
{
	public var width(default, null):Int;
	public var height(default, null):Int;
	public var subs(default, null):Array<SubTex> = [];
	public var id(default, null):Int = nextId++;

	static var nextId:Int = 0;

	var px:ByteArray;

	public function new(bmp:BitmapData, xml:String)
	{
		width = bmp.width;
		height = bmp.height;
		px = bmp.getPixels(bmp.rect);
		if(xml.charCodeAt(0) == 0xFEFF) xml = xml.substr(1);
		for(node in Xml.parse(xml).firstElement().elementsNamed('SubTexture')) {
			inline function num(a:String, d:Int):Int
			{
				var v:String = node.get(a);
				return v == null ? d : Std.parseInt(v);
			}
			var w:Int = num('width', 0), h:Int = num('height', 0);
			var rot:Bool = node.get('rotated') == 'true';
			subs.push({
				name: node.get('name'),
				x: num('x', 0),
				y: num('y', 0),
				w: w,
				h: h,
				rot: rot,
				fx: num('frameX', 0),
				fy: num('frameY', 0),
				fw: num('frameWidth', rot ? h : w),
				fh: num('frameHeight', rot ? w : h)
			});
		}
	}

	public function frames(prefix:String):Array<SubTex>
	{
		var out:Array<SubTex> = [];
		for (s in subs) {
			if (!StringTools.startsWith(s.name, prefix)) continue;
			var rest:String = StringTools.trim(s.name.substr(prefix.length));
			if(rest.length > 0 && !~/^[0-9]+$/.match(rest)) continue;
			out.push(s);
		}
		out.sort((a, b) -> a.name < b.name ? -1 : a.name > b.name ? 1 : 0);
		return out;
	}

	public inline function argb(x:Int, y:Int):Int
	{
		var o:Int = (y * width + x) * 4;
		return (px[o] << 24) | (px[o + 1] << 16) | (px[o + 2] << 8) | px[o + 3];
	}

	public static function load(key:String):Sparrow
	{
		var png:String = Paths.getPath('images/$key.png', openfl.utils.AssetType.IMAGE);
		var xml:String = Paths.getPath('images/$key.xml', openfl.utils.AssetType.TEXT);
		try {
			if (sys.FileSystem.exists(png) && sys.FileSystem.exists(xml))
				return new Sparrow(BitmapData.fromFile(png), sys.io.File.getContent(xml));
			if (openfl.utils.Assets.exists(png) && openfl.utils.Assets.exists(xml))
				return new Sparrow(openfl.utils.Assets.getBitmapData(png, false), openfl.utils.Assets.getText(xml));
		} catch(e:Dynamic) {
			trace('$key not loaded: $e');
		}
		return null;
	}
}

class NoteSkin
{

	public var atlas(default, null):BitmapData;
	public var rects(default, null):Vector<Float> = new Vector<Float>();

	public var tileW(default, null):Array<Float> = [];
	public var tileH(default, null):Array<Float> = [];

	public var strum(default, null):Array<Int> = [];
	public var confirm(default, null):Array<Array<Int>> = [];
	public var press(default, null):Array<Array<Int>> = [];
	public var note(default, null):Array<Int> = [];

	public var holdPiece(default, null):Array<Int> = [];
	public var holdEnd(default, null):Array<Int> = [];

	public var splash(default, null):Array<Array<Array<Int>>> = [];

	public var splashOff(default, null):Array<Array<Array<Float>>> = [];
	public var splashFps(default, null):Array<Int> = [22, 26];

	public var scale(default, null):Float;
	public var keys(default, null):Int;

	var cells:Array<Cell> = [];
	var cellOf:Map<String, Int> = new Map();

	// whatever skin and splash you picked in visuals
	public function new(keys:Int, splashes:Bool)
	{
		this.keys = keys;
		scale = Lanes.scale(keys);
		var fallback:Sparrow = Sparrow.load(objects.Note.defaultNoteSkin);
		var picked:Sparrow = Sparrow.load(objects.Note.defaultNoteSkin + objects.Note.getNoteSkinPostfix());
		var skin:Sparrow = picked != null ? picked : fallback;

		for (l in 0...keys) {
			var shape:Int = Lanes.shape(keys, l);
			var own:Bool = skin.frames(Lanes.STRUM_ANIMS[shape]).length > 0;
			var src:Sparrow = own || fallback == null ? skin : fallback;
			var pal:Array<Int> = colors(l);
			strum.push(first(src, Lanes.STRUM_ANIMS[shape], null, 1));
			confirm.push(all(src, Lanes.PRESS_ANIMS[shape] + ' confirm', pal, 1));
			press.push(all(src, Lanes.PRESS_ANIMS[shape] + ' press', pal, 1));
			var na:String = Lanes.NOTE_ANIMS[shape];
			note.push(first(src, na + '0', pal, 1, na));
			holdPiece.push(first(src, na + ' hold piece', pal, 0.6));
			var end:Int = first(src, na + ' hold end', pal, 0.6);
			if(end < 0 && shape == Lanes.LEFT) end = first(src, 'pruple end hold', pal, 0.6);
			holdEnd.push(end);
		}

		if(splashes) loadSplashes();
		pack();
	}

	function colors(l:Int):Array<Int>
	{
		if(keys == 4) return [for(c in ClientPrefs.data.arrowRGB[l]) (c:Int)];
		return Lanes.RGB[Lanes.color(keys, l) % Lanes.RGB.length];
	}

	function loadSplashes():Void
	{
		var key:String = objects.NoteSplash.defaultNoteSplash + objects.NoteSplash.getSplashSkinPostfix();
		var sp:Sparrow = Sparrow.load(key);
		if(sp == null) sp = Sparrow.load(key = objects.NoteSplash.defaultNoteSplash);
		if(sp == null) return;
		var raw:String = readText('images/$key.json');
		if(raw == null) return;
		var cfg:Dynamic = haxe.Json.parse(raw);
		var rgb:Bool = cfg.allowRGB != false;
		var mult:Float = scale / 0.7 * (cfg.scale != null ? (cfg.scale : Float) : 1);
		var alpha:Float = ClientPrefs.data.splashAlpha;

		// psych json: 0-3 first set, 4-7 second set
		var byDir:Array<Array<Dynamic>> = [[], [], [], []];
		var anims:Dynamic = cfg.animations;
		if(anims != null) for(name in Reflect.fields(anims)) {
			var a:Dynamic = Reflect.field(anims, name);
			var d:Null<Int> = a.noteData;
			if(d != null && d >= 0 && a.prefix != null) byDir[d % 4].push(a);
		}
		for (list in byDir) list.sort((a, b) -> (a.noteData : Int) - (b.noteData : Int));

		for(list in byDir) if(list.length > 0 && list[0].fps != null) {
			var fps:Array<Int> = list[0].fps;
			if (fps.length > 1) splashFps = [fps[0], fps[1]];
			break;
		}

		for (l in 0...keys) {
			var shape:Int = Lanes.shape(keys, l);
			var dir:Int = shape < 4 ? shape : Lanes.UP;
			var pal:Array<Int> = rgb ? colors(l) : null;
			var out:Array<Array<Int>> = [];
			var where:Array<Array<Float>> = [];
			for (a in byDir[dir]) {
				var frames:Array<SubTex> = sp.frames(a.prefix);
				if(frames.length == 0) continue;
				out.push([for(f in frames) add(sp, f, pal, mult, alpha)]);
				var o:Array<Float> = a.offsets != null && a.offsets.length > 1 ? a.offsets : [0, 0];
				var f0:SubTex = frames[0];
				where.push([
					-Lanes.SWAG_WIDTH * 0.95 - 10 - o[0] + f0.fw / 2 * (1 - mult),
					-Lanes.SWAG_WIDTH - 10 - o[1] + f0.fh / 2 * (1 - mult)
				]);
			}
			splash.push(out);
			splashOff.push(where);
		}
	}

	static function readText(key:String):String
	{
		var p:String = Paths.getPath(key, openfl.utils.AssetType.TEXT);
		try {
			if (sys.FileSystem.exists(p)) return sys.io.File.getContent(p);
			if (openfl.utils.Assets.exists(p)) return openfl.utils.Assets.getText(p);
		} catch (e:Dynamic) {}
		return null;
	}

	function first(sp:Sparrow, prefix:String, pal:Array<Int>, alpha:Float, ?alt:String):Int
	{
		var f:Array<SubTex> = sp.frames(prefix);
		if (f.length == 0 && alt != null) f = sp.frames(alt);
		return f.length > 0 ? add(sp, f[0], pal, 1, alpha, true) : -1;
	}

	function all(sp:Sparrow, prefix:String, pal:Array<Int>, alpha:Float):Array<Int>
		return [for (f in sp.frames(prefix)) add(sp, f, pal, 1, alpha, true)];

	function add(sp:Sparrow, f:SubTex, pal:Array<Int>, mult:Float, alpha:Float, noteScale:Bool = false):Int
	{
		var s:Float = noteScale ? scale : mult;
		var key:String = sp.id + ':' + sp.subs.indexOf(f) + ':' + (pal == null ? 'raw' : pal.join(',')) + ':' + s + ':' + alpha;
		if (cellOf.exists(key)) return cellOf.get(key);
		var id:Int = cells.length;
		cells.push(new Cell(sp, f, pal, s, alpha));
		cellOf.set(key, id);
		return id;
	}

	function pack():Void
	{
		for (c in cells) c.bake();
		var order:Array<Cell> = cells.copy();
		order.sort((a, b) -> b.h - a.h);
		var W:Int = 4096, PAD:Int = 2;
		var x:Int = PAD, y:Int = PAD, rowH:Int = 0;
		for (c in order) {
			if(x + c.w + PAD > W) {
				x = PAD;
				y += rowH + PAD;
				rowH = 0;
			}
			c.ax = x;
			c.ay = y;
			x += c.w + PAD;
			if(c.h > rowH) rowH = c.h;
		}
		var H:Int = y + rowH + PAD;
		var buf:Bytes = Bytes.alloc(W * H * 4);
		buf.fill(0, buf.length, 0);
		for(c in cells) {
			for (row in 0...c.h) buf.blit(((c.ay + row) * W + c.ax) * 4, c.px, row * c.w * 4, c.w * 4);
			c.px = null;
		}
		atlas = new BitmapData(W, H, true, 0);
		var ba:ByteArray = ByteArray.fromBytes(buf);
		ba.endian = openfl.utils.Endian.BIG_ENDIAN;
		ba.position = 0;
		atlas.setPixels(new Rectangle(0, 0, W, H), ba);
		for(c in cells) {
			rects.push(c.ax);
			rects.push(c.ay);
			rects.push(c.w);
			rects.push(c.h);
			tileW.push(c.w);
			tileH.push(c.h);
		}

		for(l in 0...holdPiece.length) {
			var id:Int = holdPiece[l];
			if(id < 0) continue;
			var c:Cell = cells[id];
			var cut:Int = c.h > 4 ? 1 : 0;
			holdPiece[l] = Std.int(rects.length / 4);
			rects.push(c.ax);
			rects.push(c.ay + cut);
			rects.push(c.w);
			rects.push(c.h - cut * 2);
			tileW.push(c.w);
			tileH.push(c.h - cut * 2);
		}
		cells = null;
		cellOf = null;
	}

	public function dispose():Void
	{
		if(atlas != null) atlas.dispose();
		atlas = null;
	}
}

private class Cell
{
	public var w:Int;
	public var h:Int;
	public var ax:Int = 0;
	public var ay:Int = 0;

	public var px:Bytes;

	var sp:Sparrow;
	var f:SubTex;
	var pal:Array<Int>;
	var s:Float;
	var alpha:Float;

	public function new(sp:Sparrow, f:SubTex, pal:Array<Int>, s:Float, alpha:Float)
	{
		this.sp = sp;
		this.f = f;
		this.pal = pal;
		this.s = s;
		this.alpha = alpha;
		w = Std.int(Math.max(1, Math.ceil(f.fw * s)));
		h = Std.int(Math.max(1, Math.ceil(f.fh * s)));
	}

	public function bake():Void
	{
		px = Bytes.alloc(w * h * 4);

		var cw:Int = f.rot ? f.h : f.w;
		var ch:Int = f.rot ? f.w : f.h;
		var N:Int = s >= 0.99 ? 1 : 3;
		var inv:Float = 1 / (N * N);
		var rr:Float = 0, rg:Float = 0, rb:Float = 0, gr:Float = 0, gg:Float = 0, gb:Float = 0, br:Float = 0, bg:Float = 0, bb:Float = 0;
		if(pal != null) {
			rr = ((pal[0] >> 16) & 0xFF) / 255;
			rg = ((pal[0] >> 8) & 0xFF) / 255;
			rb = (pal[0] & 0xFF) / 255;
			gr = ((pal[1] >> 16) & 0xFF) / 255;
			gg = ((pal[1] >> 8) & 0xFF) / 255;
			gb = (pal[1] & 0xFF) / 255;
			br = ((pal[2] >> 16) & 0xFF) / 255;
			bg = ((pal[2] >> 8) & 0xFF) / 255;
			bb = (pal[2] & 0xFF) / 255;
		}
		for (oy in 0...h) {
			for (ox in 0...w) {
				var sa:Float = 0, sr:Float = 0, sg:Float = 0, sb:Float = 0;
				for (j in 0...N) {
					var cy:Int = Math.floor((oy + (j + 0.5) / N) / s) + f.fy;
					if(cy < 0 || cy >= ch) continue;
					for (i in 0...N) {
						var cx:Int = Math.floor((ox + (i + 0.5) / N) / s) + f.fx;
						if (cx < 0 || cx >= cw) continue;

						var c:Int = f.rot ? sp.argb(f.x + f.w - 1 - cy, f.y + cx) : sp.argb(f.x + cx, f.y + cy);
						var a:Float = ((c >>> 24) & 0xFF) / 255;
						if (a <= 0) continue;
						var r:Float = ((c >> 16) & 0xFF) / 255;
						var g:Float = ((c >> 8) & 0xFF) / 255;
						var b:Float = (c & 0xFF) / 255;
						if(pal != null) {
							var nr:Float = r * rr + g * gr + b * br;
							var ng:Float = r * rg + g * gg + b * bg;
							var nb:Float = r * rb + g * gb + b * bb;
							r = nr > 1 ? 1 : nr;
							g = ng > 1 ? 1 : ng;
							b = nb > 1 ? 1 : nb;
						}
						sa += a;
						sr += r * a;
						sg += g * a;
						sb += b * a;
					}
				}
				var o:Int = (oy * w + ox) * 4;
				if (sa <= 0) {
					px.setInt32(o, 0);
					continue;
				}
				var outA:Float = sa * inv * alpha;
				px.set(o, Math.round(outA * 255));
				px.set(o + 1, Math.round(sr / sa * 255));
				px.set(o + 2, Math.round(sg / sa * 255));
				px.set(o + 3, Math.round(sb / sa * 255));
			}
		}
		sp = null;
	}
}

// -----------------------------------------------------------------------------
// Merged from: play/NoteStore.hx
// -----------------------------------------------------------------------------

class NoteStore
{
	public static inline var OPP = 0;
	inline public static var PLAYER:Int = 1;

	static inline var KEEP_BEHIND_MS:Float = 3000;

	public var entry(default, null):CacheEntry;
	public var blocks(default, null):Array<NoteBlock> = [];
	public var keys(default, null):Int;
	public var laneCount(default, null):Int;
	public var mergeMs:Float;

	public var totals(default, null):Array<Float> = [0, 0];

	public var streaming(default, null):Bool = false;
	public var aheadMs:Float = 8000;

	public var songTime:Float = 0;

	public var chartNoteCount(default, null):Float = 0;
	public var chartNotesLoaded(default, null):Float = 0;
	public var cacheLoadSeconds(default, null):Float = 0;

	public var streamMadeUntil(default, null):Float = 0;

	public var streamFinished(default, null):Bool = false;
	public var streamError(default, null):String = null;

	var cache:BinCache;
	var stop:Bool = false;
	var threadDone:sys.thread.Lock = null;
	var wake:sys.thread.Lock = new sys.thread.Lock();

	public function new(cache:BinCache, entry:CacheEntry, mergeMs:Float)
	{
		this.cache = cache;
		this.entry = entry;
		this.mergeMs = mergeMs;
		keys = entry.keys;
		laneCount = keys * 2;
		var opp:Float = 0, pl:Float = 0;
		for (i in 0...entry.blocks.length) {
			var info:BlockInfo = entry.blocks[i];
			var b:NoteBlock = new NoteBlock(i, info.startUs / 1000, info.endUs / 1000);
			b.before = [opp, pl];
			opp += info.opp;
			pl += info.player;
			blocks.push(b);
		}
		totals = [opp, pl];
		chartNoteCount = opp + pl;
	}

	public inline function sideOf(lane:Int):Int
		return lane < keys ? OPP : PLAYER;

	public function loadAll(?onProgress:Float->Void):Void
	{
		var t0:Float = haxe.Timer.stamp();
		var r:CacheReader = cache.reader();
		try {
			for (b in blocks) {
				decodeInto(r, b);
				if(onProgress != null) onProgress((b.index + 1) / blocks.length);
			}
		} catch(e:Dynamic) {
			r.close();
			throw e;
		}
		r.close();
		cacheLoadSeconds = haxe.Timer.stamp() - t0;
		streamFinished = true;
		streamMadeUntil = Math.POSITIVE_INFINITY;
		countLoaded();
	}

	public function startStream(fromMs:Float, aheadMs:Float):Void
	{
		this.aheadMs = aheadMs;
		songTime = fromMs;
		var t0:Float = haxe.Timer.stamp();
		var r:CacheReader = cache.reader();
		try {
			for(b in blocks) if (b.endMs > fromMs - KEEP_BEHIND_MS && b.startMs < fromMs + Math.min(aheadMs, 3000)) decodeInto(r, b);
		} catch(e:Dynamic) {
			r.close();
			throw e;
		}
		r.close();
		cacheLoadSeconds = haxe.Timer.stamp() - t0;
		countLoaded();
		streaming = true;
		threadDone = new sys.thread.Lock();
		sys.thread.Thread.create(streamLoop);
	}

	function decodeInto(r:CacheReader, b:NoteBlock):Void
	{
		var info:BlockInfo = entry.blocks[b.index];
		NoteCodec.decode(r.readBlock(info), info.startUs, mergeMs, b);
	}

	function streamLoop():Void
	{
		var r:CacheReader = null;
		try {
			r = cache.reader();
			while (!stop) {
				var now:Float = songTime;
				var did:Bool = false;

				for (b in blocks) if(b.lanes != null && b.endMs < now - KEEP_BEHIND_MS) b.lanes = null;

				for (b in blocks) {
					if (b.startMs > now + aheadMs) break;
					if(b.endMs < now - KEEP_BEHIND_MS || b.lanes != null) continue;
					decodeInto(r, b);
					did = true;
					break;
				}
				updateMadeUntil(now);
				countLoaded();
				if(!did) wake.wait(0.05);
			}
		} catch(e:Dynamic) {
			streamError = Std.string(e);
			trace('stream json stopped: $e');
		}
		if(r != null) r.close();
		threadDone.release();
	}

	function updateMadeUntil(now:Float):Void
	{
		var until:Float = now;
		var all:Bool = true;
		for (b in blocks) {
			if (b.endMs <= now) continue;
			if(b.lanes == null) {
				all = false;
				break;
			}
			until = b.endMs;
		}
		streamMadeUntil = all ? Math.POSITIVE_INFINITY : until;
		streamFinished = all;
	}

	function countLoaded():Void
	{
		var n:Float = 0;
		for (b in blocks) if(b.lanes != null) n += b.drawn;
		chartNotesLoaded = n;
	}

	public function blockAt(t:Float):Int
	{
		var lo:Int = 0, hi:Int = blocks.length - 1, found:Int = 0;
		while (lo <= hi) {
			var mid:Int = (lo + hi) >> 1;
			if(blocks[mid].startMs <= t) {
				found = mid;
				lo = mid + 1;
			} else hi = mid - 1;
		}
		return found;
	}

	public function passed(t:Float, side:Int):Float
	{
		if (blocks.length == 0) return 0;
		var k:Int = blockAt(t);
		var b:NoteBlock = blocks[k];
		var lanes:Array<LaneData> = b.lanes;
		if(t >= b.endMs) return b.before[side] + (side == OPP ? entry.blocks[k].opp : entry.blocks[k].player);
		if(lanes == null) {
			var f:Float = Math.max(0, Math.min(1, (t - b.startMs) / Math.max(1, b.endMs - b.startMs)));
			return b.before[side] + f * (side == OPP ? entry.blocks[k].opp : entry.blocks[k].player);
		}
		var n:Float = b.before[side];
		var from:Int = side == OPP ? 0 : keys;
		for(l in from...from + keys) {
			var lane:LaneData = lanes[l];
			n += lane.notesBefore(lane.lowerBound(t));
		}
		return n;
	}

	public var lastLen(default, null):Float = 0;

	public function lastBefore(lane:Int, t:Float):Float
	{
		lastLen = 0;
		var k:Int = blockAt(t);
		while (k >= 0) {
			var lanes:Array<LaneData> = blocks[k].lanes;
			if(lanes == null) return Math.NEGATIVE_INFINITY;
			var l:LaneData = lanes[lane];
			var i:Int = l.lowerBound(t);
			if(i > 0) {
				if(l.lens != null) lastLen = l.lens[i - 1];
				return l.times[i - 1];
			}
			if (blocks[k].startMs < t - 10000) return Math.NEGATIVE_INFINITY;
			k--;
		}
		return Math.NEGATIVE_INFINITY;
	}

	public function dispose():Void
	{
		if(streaming) {
			stop = true;
			wake.release();
			threadDone.wait(5);
			streaming = false;
		}
		for (b in blocks) b.lanes = null;
	}
}

// -----------------------------------------------------------------------------
// Merged from legacy source: adr/noteoptimiser/Playfield.hx
// Retained for compatibility; NoteFixer uses the newer NoteFixerLayer path.
// -----------------------------------------------------------------------------

// no Note objects in here, they were too slow lmao
class Playfield
{
	static var SINGS:Array<String> = ['singLEFT', 'singDOWN', 'singUP', 'singRIGHT'];

	public static var cache:BinCache;

	// unsaved editor charts play straight from memory
	public static var memEntry:CacheEntry = null;
	public static var stash:Array<Array<Dynamic>> = null;
	static var pending:Dynamic = null;
	// the editor keeps its notes packed, this adds them to the builder
	static var pendingMore:NoteBuilder->Void = null;

	public var store:NoteStore;
	public var layer:NoteLayer;

	public var chartNotesPassed:Float = 0;
	public var oppChartNotesPassed:Float = 0;
	public var chartNPS:Float = 0;
	public var oppChartNPS:Float = 0;
	public var chartMaxNPS:Float = 0;
	public var oppChartMaxNPS:Float = 0;

	var game:PlayState;
	var seen:Array<Float> = [];
	var statsTxt:FlxText;

	// first note nobody judged yet per lane (block, index)
	var curB:Array<Int> = [];
	var curI:Array<Int> = [];
	var holdEnd:Array<Float> = [];
	var skipBefore:Float = Math.NEGATIVE_INFINITY;
	var pl:LaneData;
	var wasBot:Bool;

	public static function threads():Int
	{
		if(ClientPrefs.data.noteLoadThreads > 0) return ClientPrefs.data.noteLoadThreads;
		var n:Null<Int> = Std.parseInt(Sys.getEnv('NUMBER_OF_PROCESSORS'));
		if (n == null || n < 1) n = 4;
		return n > 16 ? 16 : n;
	}

	// each song gets its own cache: data/<song>/<song>-cache.adrc
	public static function cacheFor(chart:String):BinCache
	{
		var dir:String = haxe.io.Path.directory(AdrChart.diskPath(chart).split('\\').join('/'));
		if(dir.length > 0 && !sys.FileSystem.exists(dir)) sys.FileSystem.createDirectory(dir);
		var file:String = (dir.length > 0 ? dir + '/' : '') + haxe.io.Path.withoutDirectory(dir) + '-cache.adrc';
		if(cache == null || cache.path != file) cache = new BinCache(file);
		return cache;
	}

	// builds the cache, fine to run off the main thread
	public static function prepare(path:String)
	{
		var file:String = path.split('\\').join('/');
		var files:Array<String> = ClientPrefs.data.runSplitCharts ? ChartLoader.splitFiles(file) : [file];
		// file name only, move the folder around all you want
		var key:String = haxe.io.Path.withoutDirectory(file).toLowerCase() + (files.length > 1 ? '|layered' : '');
		return ChartLoader.entryFor(cacheFor(file), key, files, threads());
	}

	// yoink the notes so playstate doesnt make a Note for every single one
	public static function fromEditor(song:Dynamic, ?more:NoteBuilder->Void)
	{
		pendingMore = more;
		var secs:Array<Dynamic> = song.notes;
		stash = [];
		for (sec in secs) {
			stash.push(sec.sectionNotes);
			sec.sectionNotes = [];
		}
		pending = song;
		memEntry = null;
	}

	public static inline function hasPending():Bool
		return pending != null;

	// loading screen thread goes brrr
	public static function buildPending()
	{
		var song:Dynamic = pending;
		pending = null;
		if(song == null) return;
		// no folder yet?? use the one it'll get
		var where:String = Song.chartPath;
		if(where == null) where = Paths.getSharedPath('data/' + Paths.formatToSongPath(Std.string(song.song)) + '/chart.json');
		var c:BinCache = cacheFor(where);
		var r = ChartLoader.fromSong(song, stash, pendingMore);
		if(r.meta.customTypes) throw 'custom note types require the standard Note renderer';
		pendingMore = null;
		ChartLoader.status = 'making cache';
		memEntry = c.store('editor-chart', Std.string(Date.now().getTime()), r.meta, r.builder, threads());
		ChartLoader.status = null;
	}

	// give the notes back, or pass null and forget about them
	public static function giveBack(song:Dynamic)
	{
		if(stash != null && song != null && song.notes != null) {
			var secs:Array<Dynamic> = song.notes;
			for (i in 0...secs.length) if(i < stash.length) secs[i].sectionNotes = stash[i];
		}
		stash = null;
		memEntry = null;
		pending = null;
		pendingMore = null;
	}

	public function new(game:PlayState, path:String)
	{
		this.game = game;
		var entry = path == null ? memEntry : prepare(path);
		if(entry == null) throw 'no chart to play';
		// songSpeed doesnt exist yet here, cool
		var spd:Float = PlayState.SONG.speed;
		switch (ClientPrefs.getGameplaySetting('scrolltype')) {
			case 'multiplicative': spd *= ClientPrefs.getGameplaySetting('scrollspeed');
			case 'constant': spd = ClientPrefs.getGameplaySetting('scrollspeed');
		}
		store = new NoteStore(cache, entry, mergeFor(spd));
		game.maxScore = store.chartNoteCount * 350;
		game.opponentScore = 0;
		var mode:String = ClientPrefs.data.noteStreamMode;
		// auto = only charts too fat for one block
		if (mode == 'On' || (mode == 'Auto' && entry.blocks.length > 1)) store.startStream(Math.max(0, Conductor.songPosition), ClientPrefs.data.noteStreamAhead * 1000);
		else store.loadAll();

		var down:Bool = ClientPrefs.data.downScroll;
		var middle:Bool = ClientPrefs.data.middleScroll;
		var splashes:Bool = ClientPrefs.data.splashAlpha > 0;
		var keys:Int = store.keys;
		layer = new NoteLayer(store, new NoteSkin(keys, splashes));
		for (side in 0...2) for(k in 0...keys) layer.strumX.push(Lanes.strumX(keys, k, side, middle));
		layer.downscroll = down;
		layer.strumY = down ? FlxG.height - 150 : 50;
		layer.farY = down ? 0 : FlxG.height;
		layer.nearY = down ? FlxG.height : 0;
		layer.pxPerMs = 0.45 * game.songSpeed;
		layer.skipPx = ClientPrefs.data.noteDrawSkip;
		layer.smooth = ClientPrefs.data.antialiasing;
		layer.showOpponent = ClientPrefs.data.opponentStrums;
		layer.setOpponentAlpha(middle ? 0.35 : 1);
		layer.stepMs = Conductor.stepCrochet;
		layer.splashPlayer = splashes;
		layer.splashOpp = splashes;
		layer.cameras = [game.camHUD];
		game.noteGroup.add(layer);

		for (l in 0...store.laneCount) {
			seen.push(Math.NEGATIVE_INFINITY);
			curB.push(0);
			curI.push(0);
			holdEnd.push(Math.NEGATIVE_INFINITY);
		}
		wasBot = game.cpuControlled;

		if (ClientPrefs.data.showNoteStats) {
			statsTxt = new FlxText(10, 0, 460, '', 16);
			statsTxt.setFormat(Paths.font('vcr.ttf'), 16, FlxColor.WHITE, LEFT, OUTLINE, FlxColor.BLACK);
			statsTxt.borderSize = 1.25;
			statsTxt.cameras = [game.camHUD];
			game.add(statsTxt);
		}
	}

	static function mergeFor(speed:Float):Float
		return speed > 0 ? ClientPrefs.data.noteStackMerge / (0.45 * speed) : 0;

	public function update(elapsed:Float, time:Float):Void
	{
		store.songTime = time;

		var bot:Bool = game.cpuControlled;
		layer.manual = !bot;
		if(bot) skipTo(time);
		else if(!game.endingSong) play(elapsed, time);
		if(bot != wasBot) {
			wasBot = bot;
			if(!bot) game.updateScore(false, false);
		}

		layer.pxPerMs = 0.45 * game.songSpeed;
		store.mergeMs = mergeFor(game.songSpeed); // only blocks decoded after this, whatever
		layer.stepMs = Conductor.stepCrochet;
		layer.render(time);

		var opponentHeadHit:Bool = sing(time, bot);
		stats(time, bot);
		// Stats refresh the shared ScoreTxt counters after optimized note detection.
		// One popup per optimizer update avoids flooding the HUD on dense charts.
		// Draw one combined popup after stats() so its count matches ScoreTxt.
		if (opponentHeadHit || game.pendingCombinedCountPopup) game.popUpCombinedCountNumber();
	}

	function play(elapsed:Float, time:Float):Void
	{
		var keys:Int = store.keys;
		var late:Float = time - Conductor.safeZoneOffset;
		var binds:Array<String> = @:privateAccess game.keysArray;
		for(k in 0...keys) {
			var l:Int = keys + k;
			var down:Bool = k < binds.length && Controls.instance.pressed(binds[k]);
			layer.pressed[l] = down;

			if(holdEnd[l] > time) {
				if(down) {
					if(game.boyfriend != null) game.boyfriend.holdTimer = 0;
					game.health += 0.023 * game.healthGain * elapsed * 1000 * game.playbackRate / Conductor.stepCrochet;
				} else {
					// let go too early, we'll let it slide
					if(holdEnd[l] - time > Conductor.stepCrochet) miss(k, 1);
					holdEnd[l] = Math.NEGATIVE_INFINITY;
					layer.hitLen[l] = 0;
				}
			}

			var n:Int = 0;
			while(peek(l) < late) {
				var j:Int = pl.lowerBound(late);
				n += j - curI[l];
				curI[l] = j;
			}
			if(n > 0) miss(k, n);
		}
	}

	// next note nobody judged in this lane, lane data goes in pl
	function peek(l:Int):Float
	{
		var blocks:Array<NoteBlock> = store.blocks;
		while(curB[l] < blocks.length) {
			var b:NoteBlock = blocks[curB[l]];
			var lanes:Array<LaneData> = b.lanes;
			if (lanes == null) {
				// stream already threw it out, nothing to judge
				if(b.endMs < store.songTime - 2000) {
					curB[l]++;
					curI[l] = 0;
					continue;
				}
				return Math.POSITIVE_INFINITY;
			}
			pl = lanes[l];
			if (curI[l] == 0 && skipBefore > b.startMs) curI[l] = pl.lowerBound(skipBefore);
			if(curI[l] < pl.n) return pl.times[curI[l]];
			curB[l]++;
			curI[l] = 0;
		}
		return Math.POSITIVE_INFINITY;
	}

	public function skipTo(t:Float):Void
	{
		skipBefore = t;
		layer.skipBefore = t;
		var b:Int = store.blockAt(t);
		for(l in store.keys...store.laneCount) {
			curB[l] = b;
			curI[l] = 0;
		}
	}

	public function press(k:Int, pos:Float):Bool
	{
		var l:Int = store.keys + k;
		if(l >= store.laneCount || game.strumsBlocked[k] == true) return false;
		layer.pressT[l] = pos;
		var t:Float = peek(l);
		if(Math.abs(t - pos) > Conductor.safeZoneOffset) return false;

		var len:Float = pl.lens != null ? pl.lens[curI[l]] : 0;
		curI[l]++;
		layer.hits[l].push(t);
		layer.hitT[l] = pos;
		layer.hitLen[l] = len > 0 ? t + len - pos : 0;
		holdEnd[l] = len > 0 ? t + len : Math.NEGATIVE_INFINITY;

		if(game.combo < 2147483647) game.combo++; // no more 9999 cap, just dont wrap negative
		var r:backend.Rating = @:privateAccess game.popUpScore(null, Math.abs(t - pos + ClientPrefs.data.ratingOffset));
		if(r.noteSplash) layer.splashT[l] = pos;
		game.health += 0.023 * game.healthGain;

		var ch:Character = game.boyfriend;
		if(ch != null) {
			ch.playAnim(SINGS[k % 4], true);
			ch.holdTimer = 0;
		}
		game.callOnScripts('goodNoteHit', [-1, k, '', false]);
		return true;
	}

	// a bunch of notes flew by this frame, count em all at once
	function miss(k:Int, n:Int):Void
	{
		if(game.instakillOnMiss) {
			game.vocals.volume = 0;
			game.opponentVocals.volume = 0;
			@:privateAccess game.doDeathCheck(true);
		}
		var last:Int = game.combo;
		game.combo = 0;
		game.health -= 0.1 * n * game.healthLoss;
		game.songScore -= 10 * n;
		game.songMisses += n;
		game.totalPlayed += n;
		game.RecalculateRating(true);

		var ch:Character = game.boyfriend;
		if(ch != null && ch.hasMissAnimations) {
			ch.playAnim(SINGS[k % 4] + 'miss', true);
			if(last > 5 && game.gf != null && game.gf.hasAnimation('sad')) {
				game.gf.playAnim('sad');
				game.gf.specialAnim = true;
			}
		}
		game.vocals.volume = 0;
		game.callOnScripts('noteMiss', [-1, k, '', false]);
	}

	function sing(t:Float, bot:Bool):Bool
	{
		var opponentHeadHit:Bool = false;
		var keys:Int = store.keys;
		for (l in 0...(bot ? store.laneCount : keys)) {
			var hit:Float = store.lastBefore(l, t);
			var len:Float = store.lastLen;
			var holding:Bool = len > 0 && hit + len > t;
			if (hit <= seen[l] && !holding) continue;
			var fresh:Bool = hit > seen[l];
			seen[l] = hit;
			// Optimized opponent notes bypass PlayState.opponentNoteHit(), so track their heads here.
			if (fresh && l < keys)
			{
				opponentHeadHit = true;
				if (game.popupNoteCount < 9007199254740991.0) game.popupNoteCount++;
			}
			var ch:Character = l < keys ? game.dad : game.boyfriend;
			if(ch == null) continue;
			if (fresh) {
				ch.playAnim(SINGS[(l % keys) % 4], true);
				// Botplay skips the manual press() path, so create the player's
				// judgement popup here when an optimized player note is reached.
				// Opponent notes must not produce player rating/combo popups.
				if (bot && l >= keys) {
					if (game.combo < 2147483647) game.combo++;
					var popupRating:backend.Rating = @:privateAccess game.popUpScore(null,
						Math.abs(hit - t + ClientPrefs.data.ratingOffset));
					if (popupRating.noteSplash) layer.splashT[l] = hit;
				}
				game.callOnScripts(l < keys ? 'opponentNoteHit' : 'goodNoteHit', [-1, l % keys, '', false]);
			}
			ch.holdTimer = 0;
		}
		return opponentHeadHit;
	}

	function stats(t:Float, bot:Bool):Void
	{
		game.maxScore = store.chartNoteCount * 350;
		chartNotesPassed = store.passed(t, NoteStore.PLAYER);
		oppChartNotesPassed = store.passed(t, NoteStore.OPP);
		game.opponentScore = oppChartNotesPassed * 350;
		chartNPS = chartNotesPassed - store.passed(t - 1000, NoteStore.PLAYER);
		oppChartNPS = oppChartNotesPassed - store.passed(t - 1000, NoteStore.OPP);
		if(chartNPS > chartMaxNPS) chartMaxNPS = chartNPS;
		if(oppChartNPS > oppChartMaxNPS) oppChartMaxNPS = oppChartNPS;

		if(!ClientPrefs.data.disableScriptVariableSync)
		{
			game.setOnScripts('chartNotesPassed', chartNotesPassed);
			game.setOnScripts('oppChartNotesPassed', oppChartNotesPassed);
			game.setOnScripts('chartNPS', chartNPS);
			game.setOnScripts('oppChartNPS', oppChartNPS);
			game.setOnScripts('chartMaxNPS', chartMaxNPS);
			game.setOnScripts('oppChartMaxNPS', oppChartMaxNPS);
			game.setOnScripts('chartNotesLoaded', store.chartNotesLoaded);
			luaVars();
		}

		game.setChartNoteStats(chartNotesPassed, oppChartNotesPassed, chartNPS, oppChartNPS);

		if(statsTxt != null) {
			var s:String = 'Rendered Notes: ' + num(layer.drawnNotes) + ' (Max ' + num(layer.maxDrawn) + ')'
				+ '\nSkipped: ' + num(layer.skippedNotes)
				+ '\nIn Memory: ' + num(store.chartNotesLoaded)
				+ '\nCache Load: ' + Math.round(store.cacheLoadSeconds * 1000) + ' ms';
			if(store.streaming)
				s += '\nStream: ' + (store.streamError != null ? 'stopped: ' + store.streamError : store.streamFinished ? 'all ahead ready' : 'ready until ' + Math.round(store.streamMadeUntil / 1000) + 's');
			if(statsTxt.text != s) {
				statsTxt.text = s;
				statsTxt.y = ClientPrefs.data.downScroll ? 60 : FlxG.height - statsTxt.height - 50;
			}
		}
	}

	// old engine names so old lua scripts dont cry
	var luaNotes:Dynamic = {first: 0, written: 0, length: 0, capacity: 0};
	var luaStream:Dynamic = {madeUntil: 0, finished: false};

	function luaVars():Void
	{
		var vars = game.variables;
		luaNotes.written = luaNotes.length = store.chartNotesLoaded;
		luaNotes.capacity = store.chartNoteCount;
		luaStream.madeUntil = store.streamMadeUntil;
		luaStream.finished = store.streamFinished;
		vars.set('amountOfRenderedNotes', layer.drawnNotes);
		vars.set('skippedCount', layer.skippedNotes);
		vars.set('maxRenderedNotes', layer.maxDrawn);
		vars.set('maxSkipped', layer.maxSkipped);
		vars.set('mergedCount', layer.mergedNotes);
		vars.set('maxMerged', layer.maxMerged);
	}

	public function setupVars():Void
	{
		var vars = game.variables;
		vars.set('chartNotes', luaNotes);
		vars.set('chartStream', luaStream);
		vars.set('ffmpegMode', false);
		luaVars();
		game.setOnScripts('chartTotalNotes', store.totals[NoteStore.PLAYER]);
		game.setOnScripts('oppChartTotalNotes', store.totals[NoteStore.OPP]);
		game.setOnScripts('chartNoteCount', store.chartNoteCount);
		game.setOnScripts('chartStreaming', store.streaming);
		game.setOnScripts('keyCount', store.keys);
	}

	static function num(v:Float):String
	{
		var s:String = Std.string(Math.ffloor(v));
		var out:String = '';
		var n:Int = 0;
		var i:Int = s.length;
		while (i > 0) {
			i--;
			out = s.charAt(i) + out;
			if(++n % 3 == 0 && i > 0 && s.charAt(i - 1) != '-') out = ',' + out;
		}
		return out;
	}

	public function destroy():Void
	{
		if(statsTxt != null) {
			game.remove(statsTxt, true);
			statsTxt.destroy();
			statsTxt = null;
		}
		if (layer != null) {
			if(game.noteGroup != null) game.noteGroup.remove(layer, true);
			layer.destroy();
			layer = null;
		}
		if(store != null) store.dispose();
		store = null;
	}
}

// -----------------------------------------------------------------------------
// Merged from legacy source: adr/noteoptimiser/play/NoteLayer.hx
// Retained for compatibility; NoteFixer uses the newer NoteFixerLayer path.
// -----------------------------------------------------------------------------

// flixel quads, raw openfl drawQuads gave us black squares lol
class NoteLayer extends FlxBasic
{
	inline static var MAX_QUADS = 400000;
	static inline var CONFIRM_FPS:Float = 24;

	public var store:NoteStore;
	public var skin(default, null):NoteSkin;

	public var downscroll:Bool = false;
	public var pxPerMs:Float = 0.45;

	public var skipPx:Float = 1;
	public var smooth:Bool = false;

	public var strumX:Array<Float> = [];
	public var strumY:Float = 50;

	public var farY:Float = 720;

	public var showNotes:Bool = true;
	// PlayState uses the standard StrumNote sprites as a separate topmost layer.
	// Keep this false there to avoid drawing a second, batched set of receptors.
	public var showStrums:Bool = true;
	public var drawHolds:Bool = true;
	public var showOpponent:Bool = true;
	public var lightOpp:Bool = true;
	public var lightPlayer:Bool = true;

	public var litMs:Float = 150;

	public var stepMs:Float = 150;
	public var splashPlayer:Bool = true;
	public var splashOpp:Bool = false;

	public var drawnNotes(default, null):Int = 0;
	public var skippedNotes(default, null):Float = 0;
	public var maxDrawn(default, null):Int = 0;
	public var maxSkipped(default, null):Float = 0;
	public var mergedNotes(default, null):Float = 0;
	public var maxMerged(default, null):Float = 0;

	var graphic:FlxGraphic;
	var frames:Array<FlxFrame> = [];
	var mtx:FlxMatrix = new FlxMatrix();
	var tint:Array<ColorTransform> = [new ColorTransform(), new ColorTransform()];
	var sideQuads:Array<Int> = [0, 0];

	var sideIndices:Array<Vector<Int>> = [new Vector<Int>(), new Vector<Int>()];
	var sideTransforms:Array<Vector<Float>> = [new Vector<Float>(), new Vector<Float>()];
	var indices:Vector<Int>;
	var transforms:Vector<Float>;
	var quads:Int = 0;
	var quadLimit:Int = MAX_QUADS;

	var lastHit:Array<Float> = [];
	var lastLen:Array<Float> = [];

	// manual play, Playfield fills these
	public var manual:Bool = false;
	public var nearY:Float = 0;
	public var skipBefore:Float = Math.NEGATIVE_INFINITY;
	public var hitT:Array<Float> = [];
	public var hitLen:Array<Float> = [];
	public var splashT:Array<Float> = [];
	public var pressT:Array<Float> = [];
	public var pressed:Array<Bool> = [];
	public var hits:Array<Array<Float>> = [];

	public function new(store:NoteStore, skin:NoteSkin)
	{
		super();
		this.store = store;
		this.skin = skin;
		active = false;
		graphic = FlxGraphic.fromBitmapData(skin.atlas, false, null, false);
		graphic.persist = true;
		graphic.destroyOnNoUse = false;
		var r:Vector<Float> = skin.rects;
		for (i in 0...Std.int(r.length / 4)) {
			var f:FlxFrame = @:privateAccess new FlxFrame(graphic);
			f.frame = FlxRect.get(r[i * 4], r[i * 4 + 1], r[i * 4 + 2], r[i * 4 + 3]);
			frames.push(f);
		}
		for (l in 0...store.laneCount) {
			hitT.push(Math.NEGATIVE_INFINITY);
			hitLen.push(0);
			splashT.push(Math.NEGATIVE_INFINITY);
			pressT.push(Math.NEGATIVE_INFINITY);
			pressed.push(false);
			hits.push([]);
		}
	}

	inline function mine(l:Int):Bool
		return manual && l >= store.keys;

	public function setOpponentAlpha(a:Float):Void
		tint[NoteStore.OPP].alphaMultiplier = a;

	inline function quad(id:Int, x:Float, y:Float, sx:Float, sy:Float):Void
	{
		if(id >= 0 && quads < quadLimit) {
			indices[quads] = id;
			var o:Int = quads * 6;
			transforms[o] = sx;
			transforms[o + 1] = 0;
			transforms[o + 2] = 0;
			transforms[o + 3] = sy;
			transforms[o + 4] = x;
			transforms[o + 5] = y;
			quads++;
		}
	}

	inline function centred(id:Int, cx:Float, cy:Float):Void
	{
		if (id >= 0) quad(id, cx - skin.tileW[id] / 2, cy - skin.tileH[id] / 2, 1, 1);
	}

	public function render(songTime:Float):Void
	{
		drawnNotes = 0;
		skippedNotes = 0;
		mergedNotes = 0;
		var keys:Int = store.keys;
		for (l in 0...store.laneCount) {
			if(mine(l)) {
				lastHit[l] = hitT[l];
				lastLen[l] = hitLen[l];
				continue;
			}
			lastHit[l] = store.lastBefore(l, songTime);
			lastLen[l] = store.lastLen;
		}
		for (side in 0...2) {
			quads = 0;
			quadLimit = MAX_QUADS;
			indices = sideIndices[side];
			transforms = sideTransforms[side];
			if (side == NoteStore.PLAYER || showOpponent) {
				// Reserve slots for receptors and splashes so dense charts cannot crowd them out.
				quadLimit = MAX_QUADS - keys * 2;
				if(showNotes) for(k in 0...keys) drawLane(side * keys + k, songTime);
				// The standard StrumNote group is drawn by PlayState after this layer,
				// guaranteeing receptors stay above scrolling notes on dense charts.
				quadLimit = MAX_QUADS;
				if (showStrums) for (k in 0...keys) drawStrum(side * keys + k, songTime);
				// Hit splashes intentionally remain above notes and receptors.
				if (side == NoteStore.PLAYER ? splashPlayer : splashOpp) for (k in 0...keys) drawSplash(side * keys + k, songTime);
			}
			indices.length = quads;
			transforms.length = quads * 6;
			sideQuads[side] = quads;
		}
		if(drawnNotes > maxDrawn) maxDrawn = drawnNotes;
		if(skippedNotes > maxSkipped) maxSkipped = skippedNotes;
		if(mergedNotes > maxMerged) maxMerged = mergedNotes;
	}

	inline function centreX(l:Int):Float
	{
		var k:Int = l % store.keys;
		return strumX[l] + skin.tileW[skin.strum[k]] / 2;
	}

	inline function centreY(l:Int):Float
		return strumY + skin.tileH[skin.strum[l % store.keys]] / 2;

	function drawStrum(l:Int, t:Float):Void
	{
		var k:Int = l % store.keys;
		var cx:Float = centreX(l), cy:Float = centreY(l);
		var lit:Bool = l < store.keys ? lightOpp : lightPlayer;
		var frames:Array<Int> = skin.confirm[k];
		if(mine(l)) {
			// psych style: confirm while you hold, press anim on a whiff
			if (pressed[l]) {
				if(lastHit[l] >= pressT[l] && frames.length > 0) {
					confirm(frames, l, t, cx, cy);
					return;
				}
				var pf:Array<Int> = skin.press[k];
				if(pf.length > 0) {
					var f:Int = Std.int((t - pressT[l]) / 1000 * CONFIRM_FPS);
					if(f >= pf.length) f = pf.length - 1;
					centred(pf[f], cx, cy);
					return;
				}
			}
			centred(skin.strum[k], cx, cy);
			return;
		}
		if(lit && frames.length > 0) {
			var hit:Float = lastHit[l];
			var holding:Bool = lastLen[l] > 0 && hit + lastLen[l] > t;
			if(holding || t - hit < litMs) {
				confirm(frames, l, t, cx, cy);
				return;
			}
		}
		centred(skin.strum[k], cx, cy);
	}

	function confirm(frames:Array<Int>, l:Int, t:Float, cx:Float, cy:Float):Void
	{
		var since:Float = t - lastHit[l];
		var holding:Bool = lastLen[l] > 0 && lastHit[l] + lastLen[l] > t;
		var age:Float = holding && since > stepMs ? since % stepMs : since;
		var f:Int = Std.int(age / 1000 * CONFIRM_FPS);
		if(f >= frames.length) f = frames.length - 1;
		if (f < 0) f = 0;
		centred(frames[f], cx, cy);
	}

	function drawSplash(l:Int, t:Float):Void
	{
		var k:Int = l % store.keys;
		if(k >= skin.splash.length) return;
		var hit:Float = mine(l) ? splashT[l] : lastHit[l];
		var since:Float = t - hit;
		if(since < 0 || since > 1000) return;
		var anims:Array<Array<Int>> = skin.splash[k];
		if(anims.length == 0) return;

		var h:Int = Std.int(Math.abs(hit * 7.31)) & 0xFFFF;
		var a:Int = h % anims.length;
		var fps:Float = skin.splashFps[0] + (h >> 4) % (skin.splashFps[1] - skin.splashFps[0] + 1);
		var f:Int = Std.int(since / 1000 * fps);
		var frames:Array<Int> = anims[a];
		if(f >= frames.length) return;
		var off:Array<Float> = skin.splashOff[k][a];
		quad(frames[f], strumX[l] + off[0], strumY + off[1], 1, 1);
	}

	function drawLane(l:Int, songTime:Float):Void
	{
		var blocks:Array<NoteBlock> = store.blocks;
		if(blocks.length == 0) return;
		var k:Int = l % store.keys;
		var dir:Float = downscroll ? -1 : 1;
		var cx:Float = centreX(l);
		var sy:Float = centreY(l);
		var span:Float = Math.abs(farY - sy);
		var noteH:Float = skin.note[k] >= 0 ? skin.tileH[skin.note[k]] : 0;
		var tEnd:Float = songTime + (span + noteH) / pxPerMs;
		var skipMs:Float = skipPx > 0 ? skipPx / pxPerMs : 0;
		var noteId:Int = skin.note[k];
		var holds:Bool = drawHolds && skin.holdPiece[k] >= 0;

		if(holds && lastLen[l] > 0 && lastHit[l] + lastLen[l] > songTime)
			hold(k, cx, sy, songTime, lastHit[l] + lastLen[l], tEnd, songTime, dir);

		// player notes keep going till they leave the screen, hit ones get skipped
		var own:Bool = mine(l);
		var from:Float = own ? Math.max(skipBefore, songTime - (Math.abs(sy - nearY) + noteH) / pxPerMs) : songTime;
		var hl:Array<Float> = hits[l];
		while (hl.length > 0 && hl[0] < from) hl.shift();
		var h:Int = 0;

		var lastDrawn:Float = Math.NEGATIVE_INFINITY;
		var b:Int = store.blockAt(from);
		while (b < blocks.length) {
			var block:NoteBlock = blocks[b];
			if(block.startMs >= tEnd) break;
			b++;
			var lanes:Array<LaneData> = block.lanes;
			if(lanes == null) continue;
			var lane:LaneData = lanes[l];
			var times:Array<Float> = lane.times;
			var lens:Array<Float> = holds ? lane.lens : null;
			var n:Int = lane.n;
			var i:Int = lane.lowerBound(from);
			var first:Int = i;
			while (i < n) {
				var t:Float = times[i];
				if (t >= tEnd) break;
				if(own && h < hl.length) {
					while (h < hl.length && hl[h] < t) h++;
					if (h < hl.length && hl[h] == t) {
						i++;
						continue;
					}
				}
				if (skipMs > 0 && t - lastDrawn < skipMs) {
					var j:Int = lowerBoundFrom(times, n, lastDrawn + skipMs, i + 1);
					skippedNotes += j - i;
					i = j;
					continue;
				}
				var y:Float = sy + dir * (t - songTime) * pxPerMs;
				if(lens != null && lens[i] > 0) hold(k, cx, y, t, t + lens[i], tEnd, songTime, dir);
				centred(noteId, cx, y);
				drawnNotes++;
				lastDrawn = t;
				i++;
			}
			mergedNotes += lane.notesBefore(i) - lane.notesBefore(first) - (i - first);
		}
	}

	function hold(k:Int, cx:Float, fromY:Float, fromT:Float, endT:Float, tEnd:Float, songTime:Float, dir:Float):Void
	{
		var piece:Int = skin.holdPiece[k];
		var cap:Int = skin.holdEnd[k];
		var pw:Float = skin.tileW[piece];
		var capped:Bool = endT < tEnd && cap >= 0;
		var stopT:Float = capped ? endT : tEnd;
		var len:Float = (stopT - fromT) * pxPerMs;
		if(len >= 0.5) {
			var y:Float = dir > 0 ? fromY : fromY - len;
			quad(piece, cx - pw / 2, y, 1, len / skin.tileH[piece]);
		}
		if (capped) {
			var endY:Float = fromY + dir * (len - 1);
			var cw:Float = skin.tileW[cap];
			var ch:Float = skin.tileH[cap];

			if (dir > 0) quad(cap, cx - cw / 2, endY, 1, 1);
			else quad(cap, cx - cw / 2, endY, 1, -1);
		}
	}

	static inline function lowerBoundFrom(a:Array<Float>, n:Int, t:Float, from:Int):Int
	{
		var lo:Int = from, step:Int = 1, hi:Int = from;
		while(hi < n && a[hi] < t) {
			lo = hi + 1;
			hi += step;
			step <<= 1;
		}
		if(hi > n) hi = n;
		while(lo < hi) {
			var mid:Int = (lo + hi) >>> 1;
			if (a[mid] < t) lo = mid + 1;
			else hi = mid;
		}
		return lo;
	}

	override function draw():Void
	{
		if (graphic == null) return;
		for (cam in cameras) {
			if(cam == null || !cam.visible || !cam.exists) continue;
			for (side in 0...2) {
				var n:Int = sideQuads[side];
				if(n == 0) continue;
				var ids:Vector<Int> = sideIndices[side];
				var tr:Vector<Float> = sideTransforms[side];
				var ct:ColorTransform = tint[side];
				var item:FlxDrawQuadsItem = cam.startQuadBatch(graphic, false, false, null, smooth, null);
				for (q in 0...n) {
					var o:Int = q * 6;
					mtx.setTo(tr[o], tr[o + 1], tr[o + 2], tr[o + 3], tr[o + 4], tr[o + 5]);
					item.addQuad(frames[ids[q]], mtx, ct);
				}
			}
		}
	}

	override function destroy():Void
	{
		for (f in frames) f.destroy();
		frames = [];
		if(graphic != null) {
			graphic.persist = false;
			graphic.destroy();
		}
		graphic = null;
		if(skin != null) skin.dispose();
		skin = null;
		super.destroy();
	}
}
