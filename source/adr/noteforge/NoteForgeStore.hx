package adr.noteforge;

import adr.noteforge.NoteForgeCache;
import adr.noteforge.NoteForgeCache.BlockInfo;
import adr.noteforge.NoteForgeCache.CacheEntry;
import adr.noteforge.NoteForgeCache.CacheReader;
import adr.noteforge.NoteForgeCodec;
import adr.noteforge.NoteForgeBlock.LaneData;

class NoteForgeStore
{
	public static inline var OPP = 0;
	inline public static var PLAYER:Int = 1;

	static inline var KEEP_BEHIND_MS:Float = 3000;

	public var entry(default, null):CacheEntry;
	public var blocks(default, null):Array<NoteForgeBlock> = [];
	public var keys(default, null):Int;
	public var laneCount(default, null):Int;
	public var densityWindowMs:Float;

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

	var cache:NoteForgeCache;
	var stop:Bool = false;
	var threadDone:sys.thread.Lock = null;
	var wake:sys.thread.Lock = new sys.thread.Lock();

	public function new(cache:NoteForgeCache, entry:CacheEntry, densityWindowMs:Float)
	{
		this.cache = cache;
		this.entry = entry;
		this.densityWindowMs = densityWindowMs;
		keys = entry.keys;
		laneCount = keys * 2;
		var opp:Float = 0, pl:Float = 0;
		for (i in 0...entry.blocks.length) {
			var info:BlockInfo = entry.blocks[i];
			var b:NoteForgeBlock = new NoteForgeBlock(i, info.startUs / 1000, info.endUs / 1000);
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

	function decodeInto(r:CacheReader, b:NoteForgeBlock):Void
	{
		var info:BlockInfo = entry.blocks[b.index];
		NoteForgeCodec.decode(r.readBlock(info), info.startUs, densityWindowMs, b);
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
		var b:NoteForgeBlock = blocks[k];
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
