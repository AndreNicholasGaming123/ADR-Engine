package adr.noteforge;

import haxe.io.Bytes;
import adr.noteforge.NoteForgeChartMeta;
import adr.noteforge.NoteForgeBuilder;
import adr.noteforge.NoteForgeBuilder.BuilderLane;
import adr.noteforge.NoteForgeNativeBridge;

class NoteForgeCache
{
	public static inline var MAGIC:String = 'NFORGE01';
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
			trace('cache $path is busted, making a new one: $e');
			entries = new Map();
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
		var f:Int = NoteForgeNativeBridge.open(path, NoteForgeNativeBridge.READ);
		if (f < 0) throw 'cannot open';
		try {
			var size:Float = NoteForgeNativeBridge.seekEnd(f);
			if(size < HEADER) throw 'too small';
			var head:Bytes = Bytes.alloc(HEADER);
			NoteForgeNativeBridge.readAt(f, 0, head, 0, HEADER);
			if (head.getString(0, 8) != MAGIC) throw 'not a note cache';
			if (head.getInt32(8) > VERSION) throw 'made by a newer version';
			var at:Float = head.getDouble(16);
			var comp:Int = Std.int(head.getDouble(24));
			var rawLen:Int = Std.int(head.getDouble(32));
			if(comp <= 0 || at + comp > size) throw 'index missing';
			var data:Bytes = Bytes.alloc(comp + 5);
			data.blit(0, head, 40, 5);
			NoteForgeNativeBridge.readAt(f, at, data, 5, comp);
			var raw:Bytes = NoteForgeCodec.decompress(data, comp + 5, rawLen);
			var index:Dynamic = haxe.Json.parse(raw.toString());
			var list:Array<Dynamic> = index.entries;
			for (o in list) {
				var e:CacheEntry = CacheEntry.fromObject(o);
				entries.set(e.key, e);
			}
			fileEnd = at + comp;
		} catch(e:Dynamic) {
			NoteForgeNativeBridge.close(f);
			throw e;
		}
		NoteForgeNativeBridge.close(f);
	}

	public function reader():CacheReader
		return new CacheReader(path);

	public function store(key:String, stamp:String, meta:NoteForgeChartMeta, b:NoteForgeBuilder, threads:Int):CacheEntry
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
						var raw:Bytes = NoteForgeCodec.encode(b, from[k], to[k], base);
						var comp:Bytes = NoteForgeCodec.compress(raw);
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
				NoteForgeNativeBridge.seek(f, at);
				for (k in 0...blockCount) {
					var comp:Bytes = results[k];
					NoteForgeNativeBridge.write(f, comp, 0, comp.length);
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
				NoteForgeNativeBridge.close(f);
			} catch(e:Dynamic) {
				NoteForgeNativeBridge.close(f);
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
		if(sys.FileSystem.exists(path)) f = NoteForgeNativeBridge.open(path, NoteForgeNativeBridge.UPDATE);
		if(f < 0) {
			f = NoteForgeNativeBridge.open(path, NoteForgeNativeBridge.WRITE);
			if(f < 0) throw 'cant write $path';
			var head:Bytes = Bytes.alloc(HEADER);
			head.blit(0, Bytes.ofString(MAGIC), 0, 8);
			head.setInt32(8, VERSION);
			NoteForgeNativeBridge.write(f, head, 0, HEADER);
			fileEnd = HEADER;
		}
		return f;
	}

	function writeIndex(f:Int, at:Float):Void
	{
		var list:Array<Dynamic> = [for (e in entries) e.toObject()];
		var raw:Bytes = Bytes.ofString(haxe.Json.stringify({entries: list}));
		var comp:Bytes = NoteForgeCodec.compress(raw);
		NoteForgeNativeBridge.seek(f, at);
		NoteForgeNativeBridge.write(f, comp, 5, comp.length - 5);
		NoteForgeNativeBridge.flush(f);
		var head:Bytes = Bytes.alloc(HEADER);
		head.blit(0, Bytes.ofString(MAGIC), 0, 8);
		head.setInt32(8, VERSION);
		head.setDouble(16, at);
		head.setDouble(24, comp.length - 5);
		head.setDouble(32, raw.length);
		head.blit(40, comp, 0, 5);
		NoteForgeNativeBridge.seek(f, 0);
		NoteForgeNativeBridge.write(f, head, 0, HEADER);
		NoteForgeNativeBridge.flush(f);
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
		var src:Int = NoteForgeNativeBridge.open(path, NoteForgeNativeBridge.READ);
		if (src < 0) return;
		var dst:Int = NoteForgeNativeBridge.open(temp, NoteForgeNativeBridge.WRITE);
		if (dst < 0) {
			NoteForgeNativeBridge.close(src);
			return;
		}
		try {
			var head:Bytes = Bytes.alloc(HEADER);
			head.blit(0, Bytes.ofString(MAGIC), 0, 8);
			head.setInt32(8, VERSION);
			NoteForgeNativeBridge.write(dst, head, 0, HEADER);
			var at:Float = HEADER;
			var buf:Bytes = Bytes.alloc(1 << 20);
			var moved:Map<String, Array<Float>> = new Map();
			for (e in entries) {
				var offsets:Array<Float> = [];
				for(b in e.blocks) {
					if (buf.length < b.comp) buf = Bytes.alloc(b.comp);
					NoteForgeNativeBridge.readAt(src, b.offset, buf, 0, b.comp);
					NoteForgeNativeBridge.write(dst, buf, 0, b.comp);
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
			NoteForgeNativeBridge.close(dst);
			NoteForgeNativeBridge.close(src);
			sys.FileSystem.deleteFile(path);
			sys.FileSystem.rename(temp, path);
		} catch(e:Dynamic) {
			NoteForgeNativeBridge.close(dst);
			NoteForgeNativeBridge.close(src);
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
				NoteForgeNativeBridge.close(f);
			}
		} catch(e:Dynamic) {
			trace('couldnt update cache: $e');
		}
		lock.release();
	}

	static function cutTimes(b:NoteForgeBuilder):Array<Float>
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
		file = NoteForgeNativeBridge.open(path, NoteForgeNativeBridge.READ);
		if (file < 0) throw 'cant open $path';
	}

	public function readBlock(info:BlockInfo):Bytes
	{
		if(buf.length < info.comp) buf = Bytes.alloc(info.comp);
		NoteForgeNativeBridge.readAt(file, info.offset, buf, 0, info.comp);
		return NoteForgeCodec.decompress(buf, info.comp, info.raw);
	}

	public function close():Void
	{
		if(file >= 0) NoteForgeNativeBridge.close(file);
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
	public var meta:NoteForgeChartMeta;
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
		e.meta = NoteForgeChartMeta.fromObject(o.meta);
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
