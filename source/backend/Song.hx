package backend;

import haxe.Json;
import lime.utils.Assets;

import objects.Note;
#if sys
import backend.ChartJsonStream;
#end

typedef SwagSong =
{
	var song:String;
	var notes:Array<SwagSection>;
	var events:Array<Dynamic>;
	var bpm:Float;
	var needsVoices:Bool;
	var speed:Float;
	var offset:Float;

	var player1:String;
	var player2:String;
	var gfVersion:String;
	var stage:String;
	var format:String;

	@:optional var gameOverChar:String;
	@:optional var gameOverSound:String;
	@:optional var gameOverLoop:String;
	@:optional var gameOverEnd:String;
	
	@:optional var disableNoteRGB:Bool;

	@:optional var arrowSkin:String;
	@:optional var splashSkin:String;
}

typedef SwagSection =
{
	var sectionNotes:Array<Dynamic>;
	var sectionBeats:Float;
	var mustHitSection:Bool;
	@:optional var altAnim:Bool;
	@:optional var gfSection:Bool;
	@:optional var bpm:Float;
	@:optional var changeBPM:Bool;
}

class Song
{
	public var song:String;
	public var notes:Array<SwagSection>;
	public var events:Array<Dynamic>;
	public var bpm:Float;
	public var needsVoices:Bool = true;
	public var arrowSkin:String;
	public var splashSkin:String;
	public var gameOverChar:String;
	public var gameOverSound:String;
	public var gameOverLoop:String;
	public var gameOverEnd:String;
	public var disableNoteRGB:Bool = false;
	public var speed:Float = 1;
	public var stage:String;
	public var player1:String = 'bf';
	public var player2:String = 'dad';
	public var gfVersion:String = 'gf';
	public var format:String = 'psych_v1';

	public static function convert(songJson:Dynamic) // Convert old charts to psych_v1 format
	{
		if(songJson.gfVersion == null)
		{
			songJson.gfVersion = songJson.player3;
			if(Reflect.hasField(songJson, 'player3')) Reflect.deleteField(songJson, 'player3');
		}

		if(songJson.events == null)
		{
			songJson.events = [];
			for (secNum in 0...songJson.notes.length)
			{
				var sec:SwagSection = songJson.notes[secNum];

				var i:Int = 0;
				var notes:Array<Dynamic> = sec.sectionNotes;
				var len:Int = notes.length;
				while(i < len)
				{
					var note:Array<Dynamic> = notes[i];
					if(note[1] < 0)
					{
						songJson.events.push([note[0], [[note[2], note[3], note[4]]]]);
						notes.remove(note);
						len = notes.length;
					}
					else i++;
				}
			}
		}

		var sectionsData:Array<SwagSection> = songJson.notes;
		if(sectionsData == null) return;

		for (section in sectionsData)
		{
			var beats:Null<Float> = cast section.sectionBeats;
			if (beats == null || Math.isNaN(beats))
			{
				section.sectionBeats = 4;
				if(Reflect.hasField(section, 'lengthInSteps')) Reflect.deleteField(section, 'lengthInSteps');
			}

			for (note in section.sectionNotes)
			{
				var gottaHitNote:Bool = (note[1] < 4) ? section.mustHitSection : !section.mustHitSection;
				note[1] = (note[1] % 4) + (gottaHitNote ? 0 : 4);

				if(!Std.isOfType(note[3], String))
					note[3] = Note.defaultNoteTypes[note[3]]; //compatibility with Week 7 and 0.1-0.3 psych charts
			}
		}
	}

	public static var chartPath:String;
	public static var loadedSongName:String;
	public static var notesStripped:Bool = false;
	static var skipNotes:Bool = false;
	static var _stripped:Bool = false;
	public static function loadFromJson(jsonInput:String, ?folder:String):SwagSong
	{
		if(folder == null) folder = jsonInput;
		#if cpp
		adr.noteforge.NoteForge.giveBack(null);
		#end
		skipNotes = ClientPrefs.data.enableNoteForge;
		PlayState.SONG = getChart(jsonInput, folder);
		skipNotes = false;
		notesStripped = _stripped;
		loadedSongName = folder;
		chartPath = _lastPath;
		#if windows
		// prevent any saving errors by fixing the path on Windows (being the only OS to ever use backslashes instead of forward slashes for paths)
		chartPath = chartPath.replace('/', '\\');
		#end
		StageData.loadDirectory(PlayState.SONG);
		return PlayState.SONG;
	}

	static var _lastPath:String;
	public static function getChart(jsonInput:String, ?folder:String):SwagSong
	{
		if(folder == null) folder = jsonInput;
		var rawData:String = null;
		
		var formattedFolder:String = Paths.formatToSongPath(folder);
		var formattedSong:String = Paths.formatToSongPath(jsonInput);
		_lastPath = Paths.json('$formattedFolder/$formattedSong');

		#if cpp
		// Prefer the regular JSON chart, but accept Rust Editor binary bundles as the primary chart.
		if (!FileSystem.exists(_lastPath))
		{
			var zstPath:String = Paths.getPath('data/$formattedFolder/$formattedSong.bin.zst');
			var binPath:String = Paths.getPath('data/$formattedFolder/$formattedSong.bin');
			if (FileSystem.exists(zstPath)) _lastPath = zstPath;
			else if (FileSystem.exists(binPath)) _lastPath = binPath;
		}
		#end

		_stripped = false;
		#if cpp
		// chart doesnt match the folder name?? just use the whole file name
		if(formattedSong.startsWith(formattedFolder + '-') && adrFor(formattedFolder, formattedSong) == null && !FileSystem.exists(_lastPath))
		{
			var bare:String = formattedSong.substr(formattedFolder.length + 1);
			if(adrFor(formattedFolder, bare) != null || FileSystem.exists(Paths.json('$formattedFolder/$bare')))
			{
				formattedSong = bare;
				_lastPath = Paths.json('$formattedFolder/$formattedSong');
			}
		}
		// The difficulty-suffix fallback above may change the chart stem; resolve its binary sibling too.
		if (!FileSystem.exists(_lastPath))
		{
			var alternateZst:String = Paths.getPath('data/$formattedFolder/$formattedSong.bin.zst');
			var alternateBin:String = Paths.getPath('data/$formattedFolder/$formattedSong.bin');
			if (FileSystem.exists(alternateZst)) _lastPath = alternateZst;
			else if (FileSystem.exists(alternateBin)) _lastPath = alternateBin;
		}
		var packed:String = adrFor(formattedFolder, formattedSong);
		// If the requested chart name is a song prefix, select its first part.
		if(packed == null && formattedSong.startsWith(formattedFolder) && !FileSystem.exists(_lastPath))
		{
			var part:String = firstPart(Paths.getPath('data/$formattedFolder'));
			if(part != null)
			{
				if(adr.noteforge.NoteForgePackedChart.isAdr(part)) packed = part;
				else _lastPath = part;
			}
		}
		if(packed != null)
		{
			// Packed bundles use the streaming metadata path only while NoteForge is enabled.
			_lastPath = packed;
			if (ClientPrefs.data.enableNoteForge)
			{
				rawData = adr.noteforge.NoteForgePackedChart.songJson(packed);
				_stripped = true;
			}
			else
			{
				rawData = adr.noteforge.NoteForgePackedChart.fullSongJson(packed);
				_stripped = false;
			}
		}
		#if sys
		else if(adr.noteforge.NoteForgeBinZstReader.isBinaryPath(_lastPath))
		{
			if (!ClientPrefs.data.enableNoteForge)
				throw 'Rust Editor .bin/.bin.zst charts require NoteForge. Enable NoteForge in the performance settings.';
			var entry:adr.noteforge.NoteForgeCache.CacheEntry = adr.noteforge.NoteForge.prepare(_lastPath);
			_stripped = true;
			return adr.noteforge.NoteForgeBinZstReader.songObject(entry.meta, jsonInput);
		}
		else if(ChartJsonStream.isSplitChart(_lastPath) || ChartJsonStream.hasNamedMultipartParts(_lastPath))
		{
			// NoteForge uses a disk-backed stream; disabled mode reconstructs ordinary note arrays.
			var streamedSong:Dynamic = ChartJsonStream.loadSong(_lastPath, !ClientPrefs.data.enableNoteForge);
			_stripped = ClientPrefs.data.enableNoteForge;
			return fromObject({song: streamedSong}, jsonInput);
		}
		#end
		else if(skipNotes && FileSystem.exists(_lastPath))
		{
			rawData = readWithoutNotes(_lastPath);
			_stripped = true;
		}
		else
		#end
		#if MODS_ALLOWED
		if(FileSystem.exists(_lastPath))
			rawData = File.getContent(_lastPath);
		else
		#end
			rawData = Assets.getText(_lastPath);

		return rawData != null ? parseJSON(rawData, jsonInput) : null;
	}

	#if cpp
	static function firstPart(dir:String):String
	{
		if(!FileSystem.exists(dir) || !FileSystem.isDirectory(dir)) return null;
		var best:String = null;
		var bestNum:Int = 0x7fffffff;
		for(n in FileSystem.readDirectory(dir))
		{
			if(!adr.noteforge.NoteForgeChartLoader.isChart(n) || n.toLowerCase().startsWith('dialogue')) continue;
			var base:String = haxe.io.Path.withoutExtension(n);
			var num:Null<Int> = Std.parseInt(base.substr(base.lastIndexOf('-') + 1));
			if(num == null) num = 0x7ffffffe;
			// -1 before -10 pls
			if(best == null || num < bestNum)
			{
				best = '$dir/$n';
				bestNum = num;
			}
		}
		return best;
	}

	public static function adrFor(folder:String, song:String):String
	{
		var adr:String = Paths.getPath('data/$folder/$song.adr');
		if(FileSystem.exists(adr)) return adr;
		// Import bundles created by earlier engines without forcing a conversion.
		var thr:String = Paths.getPath('data/$folder/$song.thr');
		if(FileSystem.exists(thr)) return thr;
		var tbl:String = Paths.getPath('data/$folder/$song.tbl');
		if(FileSystem.exists(tbl)) return tbl;
		return null;
	}

	// skip every sectionNotes array, the NoteForge reads notes itself
	// otherwise ram goes boom on million note charts
	public static function readWithoutNotes(path:String):String
	{
		var key:String = '"sectionNotes"';
		var inp = File.read(path, true);
		var buf = haxe.io.Bytes.alloc(4 << 20);
		var out = new haxe.io.BytesBuffer();
		var match:Int = 0;
		var waiting:Bool = false;
		var skip:Bool = false;
		var depth:Int = 0;
		var inStr:Bool = false, esc:Bool = false;
		while (true)
		{
			var n:Int = 0;
			try n = inp.readBytes(buf, 0, buf.length) catch(e:haxe.io.Eof) n = 0;
			if (n <= 0) break;
			for(i in 0...n)
			{
				var c:Int = buf.get(i);
				if (skip)
				{
					if(inStr) {
						if(esc) esc = false;
						else if(c == 92) esc = true;
						else if(c == 34) inStr = false;
					}
					else if (c == 34) inStr = true;
					else if (c == 91) depth++;
					else if(c == 93 && --depth == 0) {
						skip = false;
						out.addByte(93);
					}
					continue;
				}

				out.addByte(c);
				if(waiting)
				{
					if (c == 91) {
						waiting = false;
						skip = true;
						depth = 1;
					}
					else if (c != 58 && c != 32 && c != 9 && c != 10 && c != 13) waiting = false;
					continue;
				}

				if(c == key.charCodeAt(match)) {
					if(++match == key.length) {
						match = 0;
						waiting = true;
					}
				}
				else match = c == key.charCodeAt(0) ? 1 : 0;
			}
		}
		inp.close();
		return out.getBytes().toString();
	}
	#end


	/** Rebuild stripped chart rows when the standard Psych renderer is selected. */
	public static function restoreStrippedNotes(song:SwagSong):SwagSong
	{
		if (!notesStripped || song == null) return song;
		#if cpp
		if (chartPath == null || chartPath.length == 0)
			throw 'Cannot disable NoteForge for this chart: its source path is unavailable';
		if (adr.noteforge.NoteForgeBinZstReader.isBinaryPath(chartPath))
			throw 'Rust Editor .bin/.bin.zst charts require NoteForge and cannot be restored as ordinary Psych note arrays';
		if (adr.noteforge.NoteForgePackedChart.isAdr(chartPath))
		{
			var packedPath:String = adr.noteforge.NoteForgePackedChart.diskPath(chartPath);
			if (!FileSystem.exists(packedPath)) throw 'Packed chart source is missing: ' + packedPath;
			song = parseJSON(adr.noteforge.NoteForgePackedChart.fullSongJson(chartPath));
		}
		else if (FileSystem.exists(chartPath))
		{
			#if sys
			if (ChartJsonStream.isSplitChart(chartPath) || ChartJsonStream.hasNamedMultipartParts(chartPath))
			{
				var fullSong:Dynamic = ChartJsonStream.loadSong(chartPath, true);
				song = fromObject({song: fullSong});
			}
			else
			#end
				song = parseJSON(File.getContent(chartPath));
		}
		else throw 'Chart source is missing: ' + chartPath;
		if (song == null || song.notes == null) throw 'The standard note renderer could not rebuild this chart';
		notesStripped = false;
		#end
		return song;
	}

	public static function parseJSON(rawData:String, ?nameForError:String = null, ?convertTo:String = 'psych_v1'):SwagSong
		return fromObject(Json.parse(rawData), nameForError, convertTo);

	// parseJSON but the chart is already an object (like from a .thr)
	public static function fromObject(raw:Dynamic, ?nameForError:String = null, ?convertTo:String = 'psych_v1'):SwagSong
	{
		var songJson:SwagSong = cast raw;
		if(Reflect.hasField(songJson, 'song'))
		{
			var subSong:SwagSong = Reflect.field(songJson, 'song');
			if(subSong != null && Type.typeof(subSong) == TObject)
				songJson = subSong;
		}

		if(convertTo != null && convertTo.length > 0)
		{
			var fmt:String = songJson.format;
			if(fmt == null) fmt = songJson.format = 'unknown';

			switch(convertTo)
			{
				case 'psych_v1':
					if(!fmt.startsWith('psych_v1')) //Convert to Psych 1.0 format
					{
						trace('converting chart $nameForError with format $fmt to psych_v1 format...');
						songJson.format = 'psych_v1_convert';
						convert(songJson);
					}
			}
		}
		return songJson;
	}
}
