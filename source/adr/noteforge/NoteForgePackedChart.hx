package adr.noteforge;

import haxe.io.Bytes;
import adr.noteforge.NoteForgeNativeBridge;

class NoteForgePackedChart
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

	public static function load(path:String, ?onProgress:Float->Void):NoteForgeJsonReader.ChartResult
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
	// This is only used when the optimized NoteForge cannot safely handle the chart.
	public static function fullSongJson(path:String):String
	{
		var song:Dynamic = haxe.Json.parse(songJson(path)).song;
		var sink:FullNoteSink = new FullNoteSink(song.notes);
		editorPack(path, sink);
		return haxe.Json.stringify({song: song});
	}

	// editor gets every note through the sink, no arrays
	public static function editorPack(path:String, sink:NoteForgeNoteSink, ?onProgress:Float->Void):Dynamic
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

	static function read(zip:ZipReader, path:String, onProgress:Float->Void):NoteForgeJsonReader.ChartResult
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

		var m = new NoteForgeChartMeta();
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

		var b = new NoteForgeBuilder(keys);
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
		if (raw.getInt32(0) != NoteForgePackedChart.MAGIC_NOTES && raw.getInt32(0) != NoteForgePackedChart.LEGACY_MAGIC_NOTES) throw 'busted $name in ${zip.path}';
		count = Std.int(raw.getDouble(8));
		data = raw;
		at = 32;
		if (raw.getInt32(24) & 1 != 0) {
			data = Bytes.alloc(count * 16);
			NoteForgePackedChart.unfilter(raw, 32, data, 0, count, 16);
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
		file = NoteForgeNativeBridge.open(path, NoteForgeNativeBridge.READ);
		if (file < 0) throw 'cant open $path';
		size = NoteForgeNativeBridge.seekEnd(file);
		try readDirectory() catch (e:Dynamic) {
			close();
			throw e;
		}
	}

	public function close():Void
	{
		if(file >= 0) NoteForgeNativeBridge.close(file);
		file = -1;
	}

	public inline function get(name:String):ZipEntry
		return byName.get(name);

	function readDirectory():Void
	{
		if (size < 22) throw path + ' isnt an ADR chart (too small)';
		var tailLen:Int = Std.int(Math.min(size, 65557));
		var tail:Bytes = Bytes.alloc(tailLen);
		NoteForgeNativeBridge.readAt(file, size - tailLen, tail, 0, tailLen);
		var at:Int = tailLen - 22;
		while (at >= 0 && tail.getInt32(at) != 0x06054b50) at--;
		if(at < 0) throw '$path isnt an ADR chart (no zip dir)';
		var count:Float = tail.getUInt16(at + 10);
		var cdSize:Float = u32(tail, at + 12);
		var cdStart:Float = u32(tail, at + 16);
		if (at >= 20 && tail.getInt32(at - 20) == 0x07064b50) {
			var rec:Bytes = Bytes.alloc(56);
			NoteForgeNativeBridge.readAt(file, u64(tail, at - 20 + 8), rec, 0, 56);
			if (rec.getInt32(0) != 0x06064b50) throw 'busted zip64 dir in $path';
			count = u64(rec, 32);
			cdSize = u64(rec, 40);
			cdStart = u64(rec, 48);
		}
		if(cdSize > 1073741824.0) throw 'zip dir too big in ' + path;
		var cd:Bytes = Bytes.alloc(Std.int(cdSize));
		NoteForgeNativeBridge.readAt(file, cdStart, cd, 0, cd.length);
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
		NoteForgeNativeBridge.readAt(file, e.headerOffset, small, 0, 30);
		if(small.getInt32(0) != 0x04034b50) throw 'busted entry ' + e.name + ' in ' + path;
		e.dataOffset = e.headerOffset + 30 + small.getUInt16(26) + small.getUInt16(28);
		return e.dataOffset;
	}

	public function readRaw(e:ZipEntry, offset:Float, bytes:Bytes, pos:Int, len:Int):Void
		NoteForgeNativeBridge.readAt(file, dataOffset(e) + offset, bytes, pos, len);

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

				if(len < 9 || src.getUInt16(pos + 2) != 5) throw 'lzma broke';
				if (!NoteForgeNativeBridge.lzmaDecode(src, pos + 9, len - 9, dst, dstPos, dstLen, src, pos + 4)) throw 'lzma broke';
			case ZSTD:
				if(!NoteForgeNativeBridge.zstdDecode(src, pos, len, dst, dstPos, dstLen)) throw 'zstd broke';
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


private class FullNoteSink implements NoteForgeNoteSink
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
