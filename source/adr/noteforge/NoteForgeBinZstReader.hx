package adr.noteforge;

import haxe.io.Bytes;
import haxe.io.Input;
import sys.io.File;
import sys.FileSystem;
import adr.noteforge.NoteForgeBuilder;
import adr.noteforge.NoteForgeChartMeta;
import adr.noteforge.NoteForgeNativeBridge;

/**
 * Reads Rust Editor FNFEBIN1-4 files. FNFEBIN4 compact patterns are expanded
 * into bounded timestamp batches, never one Haxe object per represented note.
 */
class NoteForgeBinZstReader
{
	public static inline var MAX_STRING:Int = 16 * 1024 * 1024;
	static inline var MAX_SECTIONS:Int = 100000;
	static inline var MAX_PATTERNS:Int = 100000;
	static inline var MAX_INDIVIDUAL_NOTES:Int = 20000000;
	static inline var MAX_PATTERN_ROWS:Int = 4096;
	static inline var BATCHES_PER_ROW:Int = 64;
	static inline var MAX_LANE_COUNT:Int = 64;

	public static inline function isBinaryPath(path:String):Bool
	{
		if (path == null) return false;
		var lower:String = path.toLowerCase();
		return StringTools.endsWith(lower, '.bin') || StringTools.endsWith(lower, '.bin.zst');
	}

	public static function songObject(meta:NoteForgeChartMeta, fallbackName:String):Dynamic
	{
		var sections:Array<Dynamic> = [];
		for (i in 0...meta.sectionLengths.length)
			sections.push({sectionNotes: [], sectionBeats: meta.sectionLengths[i] / 4.0, mustHitSection: i < meta.sectionMustHit.length ? meta.sectionMustHit[i] : false});
		if (sections.length == 0) sections.push({sectionNotes: [], sectionBeats: 4, mustHitSection: false});
		return {
			song: meta.song == null || meta.song.length == 0 ? fallbackName : meta.song,
			notes: sections,
			events: [],
			bpm: meta.bpm,
			needsVoices: meta.needsVoices,
			speed: meta.speed,
			offset: 0,
			player1: meta.player1,
			player2: meta.player2,
			gfVersion: meta.gfVersion,
			stage: '',
			format: 'psych_v1'
		};
	}

	public static function load(path:String, ?onProgress:Float->Void):NoteForgeJsonReader.ChartResult
	{
		var disk:String = NoteForgePackedChart.diskPath(path).split('\\').join('/');
		var source:String = disk;
		var temp:String = null;
		if (StringTools.endsWith(disk.toLowerCase(), '.bin.zst'))
		{
			var tempRoot:String = Sys.getEnv('TEMP');
			if (tempRoot == null || tempRoot.length == 0) tempRoot = Sys.getEnv('TMPDIR');
			if (tempRoot == null || tempRoot.length == 0) tempRoot = Sys.getCwd();
			var token:String = Std.string(Std.int(Date.now().getTime())) + '-' + Std.string(Std.random(1000000));
			temp = haxe.io.Path.join([tempRoot, 'adr-noteforge-' + token + '.bin']);
			if (!NoteForgeNativeBridge.zstdDecompressFile(disk, temp))
			{
				if (FileSystem.exists(temp)) try FileSystem.deleteFile(temp) catch (deleteError:Dynamic) {}
				throw 'Zstandard decompression failed for $disk';
			}
			source = temp;
		}

		var input:sys.io.FileInput = null;
		try
		{
			var size:Float = FileSystem.stat(source).size;
			input = File.read(source, true);
			var reader:BinInput = new BinInput(input, size);
			var result:NoteForgeJsonReader.ChartResult = parse(reader, path, onProgress);
			input.close();
			if (temp != null && FileSystem.exists(temp)) FileSystem.deleteFile(temp);
			return result;
		}
		catch (error:Dynamic)
		{
			if (input != null) try input.close() catch (closeError:Dynamic) {}
			if (temp != null && FileSystem.exists(temp)) try FileSystem.deleteFile(temp) catch (deleteError:Dynamic) {}
			throw error;
		}
	}

	static function parse(r:BinInput, path:String, onProgress:Float->Void):NoteForgeJsonReader.ChartResult
	{
		var magic:String = r.string();
		if (magic != 'FNFEBIN1' && magic != 'FNFEBIN2' && magic != 'FNFEBIN3' && magic != 'FNFEBIN4')
			throw 'Unsupported Rust Editor binary signature: ' + magic;

		var meta:NoteForgeChartMeta = new NoteForgeChartMeta();
		meta.song = r.string();
		meta.bpm = r.f64();
		if (meta.bpm <= 0 || !Math.isFinite(meta.bpm)) throw 'Invalid BPM in ' + magic;
		meta.needsVoices = r.u8() != 0;
		meta.player1 = r.string();
		meta.player2 = r.string();
		if (magic != 'FNFEBIN1') meta.gfVersion = r.string();
		meta.speed = r.f64();
		if (!Math.isFinite(meta.speed) || meta.speed <= 0) meta.speed = 1;

		var totalLanes:Int = 8;
		if (magic == 'FNFEBIN3' || magic == 'FNFEBIN4') totalLanes = r.i32();
		if (totalLanes < 2 || totalLanes > MAX_LANE_COUNT || totalLanes % 2 != 0)
			throw 'Unsupported mania lane count: ' + totalLanes;
		meta.keys = totalLanes >> 1;
		meta.format = magic + (StringTools.endsWith(path.toLowerCase(), '.zst') ? ' Zstandard' : ' binary');
		var builder:NoteForgeBuilder = new NoteForgeBuilder(meta.keys);
		var sectionOffsets:Array<Float> = [];
		var sectionCount:Int = 0;
		var declaredSections:Int = -1;
		if (magic == 'FNFEBIN4')
		{
			declaredSections = r.i32();
			if (declaredSections < 0 || declaredSections > MAX_SECTIONS) throw 'Invalid section count in FNFEBIN4';
		}

		var sectionStart:Float = 0;
		var individualNotes:Float = 0;
		while ((declaredSections < 0 && r.hasMore()) || (declaredSections >= 0 && sectionCount < declaredSections))
		{
			var length:Int = r.i32();
			var mustHit:Bool = r.u8() != 0;
			var count:Float = r.i64Count(MAX_INDIVIDUAL_NOTES);
			if (length < 1 || length > 1000000) throw 'Invalid section length in FNF binary';
			individualNotes += count;
			if (individualNotes > MAX_INDIVIDUAL_NOTES) throw 'This BIN contains too many individually stored notes; use compact FNFEBIN4 patterns for high-density data.';
			sectionOffsets.push(sectionStart);
			meta.sectionLengths.push(length);
			meta.sectionMustHit.push(mustHit);
			for (i in 0...Std.int(count))
			{
				var time:Float = r.f64();
				var lane:Int = r.i32();
				var sustain:Float = r.f64();
				if (!Math.isFinite(time) || !Math.isFinite(sustain)) throw 'Invalid note values in FNF binary';
				if (lane >= 0 && lane < totalLanes) builder.add(time, lane, sustain > 0 ? sustain : 0);
				else builder.dropped++;
			}
			sectionStart += length * (15000.0 / meta.bpm);
			sectionCount++;
			if (onProgress != null && sectionCount % 128 == 0) onProgress(0.25);
		}
		if (declaredSections >= 0 && sectionCount != declaredSections) throw 'FNFEBIN4 section table ended early';

		if (magic == 'FNFEBIN4')
		{
			var patternCount:Int = r.i32();
			if (patternCount < 0 || patternCount > MAX_PATTERNS) throw 'Invalid compact pattern count in FNFEBIN4';
			for (p in 0...patternCount)
			{
				var section:Int = r.i32();
				var startMs:Float = r.f64();
				var rowStepMs:Float = r.f64();
				var rows:Int = r.i32();
				var densityText:String = r.string();
				var strengthRows:Float = r.f64();
				var notesPerLaneText:String = r.string();
				var laneFrom:Int = r.i32();
				var laneTo:Int = r.i32();
				if (section < 0 || section >= sectionOffsets.length) throw 'Compact pattern references missing section ' + section;
				if (!Math.isFinite(startMs) || startMs < 0 || !Math.isFinite(rowStepMs) || rowStepMs <= 0) throw 'Invalid compact pattern time range';
				if (rows < 1 || rows > MAX_PATTERN_ROWS || !Math.isFinite(strengthRows) || strengthRows <= 0 || strengthRows > rows) throw 'Invalid compact pattern row count';
				if (laneFrom < 0 || laneTo < laneFrom || laneTo >= totalLanes) throw 'Invalid compact pattern lane range';
				var density:Float = parsePositiveInteger(densityText, 'pattern density');
				var expectedPerLane:Float = Math.ceil(density * strengthRows);
				var declaredPerLane:Float = parsePositiveInteger(notesPerLaneText, 'pattern note count');
				if (Math.abs(expectedPerLane - declaredPerLane) > 0.5) throw 'Compact pattern note count does not match its density and strength';
				if (declaredPerLane * (laneTo - laneFrom + 1) > 9007199254740991.0) throw 'Compact pattern total exceeds exact NoteForge count precision';
				if (density > 2147483647.0) throw 'Compact pattern density exceeds NoteForge batch counter capacity';

				var baseTime:Float = sectionOffsets[section] + startMs;
				for (row in 0...rows)
				{
					var fraction:Float = Math.min(1, strengthRows - row);
					if (fraction <= 0) continue;
					var rowNotes:Float = Math.ceil(density * fraction);
					if (rowNotes <= 0) continue;
					var batches:Int = Std.int(Math.min(BATCHES_PER_ROW, rowNotes));
					var each:Int = Std.int(Math.floor(rowNotes / batches));
					var extra:Int = Std.int(rowNotes - each * batches);
					for (batch in 0...batches)
					{
						var batchCount:Int = each + (batch < extra ? 1 : 0);
						var timeMs:Float = baseTime + (row + (batch / batches) * fraction) * rowStepMs;
						for (lane in laneFrom...(laneTo + 1)) builder.addCount(timeMs, lane, 0, batchCount);
					}
				}
			}
		}

		if (r.hasMore()) throw 'Unexpected trailing bytes after ' + magic + ' chart data';
		builder.finish();
		meta.measure(builder);
		if (onProgress != null) onProgress(1);
		return {meta: meta, builder: builder};
	}

	static function parsePositiveInteger(value:String, label:String):Float
	{
		if (value == null || value.length == 0) throw 'Missing ' + label;
		for (i in 0...value.length)
		{
			var c:Int = value.charCodeAt(i);
			if (c < 48 || c > 57) throw 'Invalid ' + label + ': ' + value;
		}
		var n:Float = Std.parseFloat(value);
		if (!Math.isFinite(n) || n < 1 || n > 9007199254740991.0) throw label + ' is outside the supported numeric range';
		return n;
	}
}

private class BinInput
{
	var input:Input;
	var size:Float;
	public var pos:Float = 0;

	public function new(input:Input, size:Float)
	{
		this.input = input;
		this.size = size;
		input.bigEndian = true;
	}

	public inline function hasMore():Bool return pos < size;

	public function u8():Int
	{
		var v:Int = input.readByte();
		pos += 1;
		return v;
	}

	public function i32():Int
	{
		var v:Int = input.readInt32();
		pos += 4;
		return v;
	}

	public function i64Count(max:Float):Float
	{
		var high:Int = input.readInt32();
		var low:Int = input.readInt32();
		pos += 8;
		if (high < 0) throw 'Negative or unsupported 64-bit note count';
		var n:Float = high * 4294967296.0 + (low < 0 ? low + 4294967296.0 : low);
		if (!Math.isFinite(n) || n < 0 || n > max) throw 'Individual note count exceeds the safe import limit (' + Std.string(max) + ')';
		return n;
	}

	public function f64():Float
	{
		var v:Float = input.readDouble();
		pos += 8;
		return v;
	}

	public function string():String
	{
		var len:Int = i32();
		if (len < 0 || len > NoteForgeBinZstReader.MAX_STRING) throw 'Invalid string length in FNF binary';
		if (pos + len > size) throw 'Unexpected end of FNF binary string';
		var bytes:Bytes = Bytes.alloc(len);
		input.readFullBytes(bytes, 0, len);
		pos += len;
		return bytes.toString();
	}
}
