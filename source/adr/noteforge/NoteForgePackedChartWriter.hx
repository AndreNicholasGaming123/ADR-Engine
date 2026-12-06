package adr.noteforge;

import haxe.io.Bytes;
import adr.noteforge.NoteForgeNativeBridge;

// notes(k) hands over section k's notes when the song doesnt carry them (editor saves)
// raw(k) is the editor's packed arrays (d = lane | type id << 8, ids index rawTypes), notes(k) contains the remaining notes then
typedef AdrRaw = {t:Array<Float>, d:Array<Int>, l:Array<Float>};
typedef AdrPart = {name:String, song:Dynamic, ?notes:Int->Array<Dynamic>, ?raw:Int->AdrRaw, ?rawTypes:Array<String>, ?count:Float};

// Writes ADR packed chart bundles (.adr).
class NoteForgePackedChartWriter
{
	public static var LEVELS:Array<String> = ['Auto', 'Store', 'Fastest', 'Fast', 'Normal', 'Maximum', 'Ultra'];
	public static var METHODS:Array<String> = ['Deflate', 'LZMA', 'Zstd'];
	public static var NOTES_PER_FILE:Array<String> = ['1M', '2M', '4M', '8M', '16M'];

	static inline var STORE = 0;
	inline static var DEFLATE = 8;
	inline static var LZMA = 14;
	inline static var ZSTD:Int = 93;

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
		how = lvl <= 0 ? STORE : method == 'LZMA' ? LZMA : method == 'Zstd' ? ZSTD : DEFLATE;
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
				method: how == STORE ? 'Store' : method,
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
		// big lzma/zstd dictionaries eat ram like crazy per thread
		if (how == LZMA) want = Std.int(Math.min(want, lvl >= 7 ? 2 : 4));
		else if(how == ZSTD && lvl >= 9) want = Std.int(Math.min(want, 4));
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

	// NoteForgePackedChart.unfilter but backwards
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

	public static function zstdLevel(level:Int):Int
	{
		return switch (level)
		{
			case 0 | 1: 1;
			case 2 | 3: 3;
			case 4 | 5: 7;
			case 6 | 7: 12;
			default: 19;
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

	public static function lzmaDict(level:Int, size:Int):Int
	{
		var dict:Int = level <= 1 ? 1 << 20 : level <= 3 ? 1 << 22 : level <= 5 ? 1 << 24 : level <= 7 ? 1 << 25 : 1 << 26;
		var fit:Int = 1 << 12;
		while (fit < size && fit < dict) fit <<= 1;
		return fit < dict ? fit : dict;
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
			NoteForgePackedChartWriter.filterBin(data, 32, body, 32, records, recSize);
		}
		data = null;
		size = len;
		crc = NoteForgePackedChartWriter.crc32(body, 0, len);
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

		if(how == 14) {
			var room:Int = len + (len >> 2) + 65536;
			var dst:Bytes = Bytes.alloc(room);
			var props:Bytes = Bytes.alloc(5);
			var n:Int = NoteForgeNativeBridge.lzmaEncode(body, 0, len, dst, 9, props, level, NoteForgePackedChartWriter.lzmaDict(level, len));
			if (n > 0 && n + 9 < len) {
				dst.set(0, 24);
				dst.set(1, 9);
				dst.setUInt16(2, 5);
				dst.blit(4, props, 0, 5);
				method = 14;
				out = dst;
				outLen = n + 9;
			}
			return;
		}
		if(how == 93) {
			var dst:Bytes = Bytes.alloc(len + (len >> 7) + 65536);
			var n:Int = NoteForgeNativeBridge.zstdEncode(body, 0, len, dst, 0, NoteForgePackedChartWriter.zstdLevel(level));
			if(n > 0 && n < len) {
				method = 93;
				out = dst;
				outLen = n;
			}
			return;
		}
		var input:Bytes = len == body.length ? body : body.sub(0, len);
		var z:Bytes = haxe.zip.Compress.run(input, NoteForgePackedChartWriter.deflateLevel(level));
		// zlib adds 2 bytes of header and 4 of checksum, zip wants it naked
		if (z.length - 6 < len) {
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
		file = NoteForgeNativeBridge.open(path, NoteForgeNativeBridge.WRITE);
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
		NoteForgeNativeBridge.write(file, bytes, pos, len);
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
		NoteForgeNativeBridge.flush(file);
		NoteForgeNativeBridge.close(file);
		file = -1;
	}

	public function abort():Void
	{
		if(file >= 0) NoteForgeNativeBridge.close(file);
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
