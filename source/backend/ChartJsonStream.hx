package backend;

import haxe.Json;
import haxe.crypto.Md5;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import haxe.io.Eof;
import haxe.io.Path;
import sys.io.File;
import sys.io.FileInput;
import sys.io.FileOutput;

/**
 * File-backed JSON chart reader.
 *
 * During the metadata pass, sectionNotes rows are copied one-at-a-time to a
 * temporary binary sidecar. The JSON parser never creates the full chart text
 * or full sectionNotes object graph. PlayState later reads sidecar records
 * sequentially in bounded batches. Sequential IO avoids FileInput.seek's Int
 * offset limitation for files larger than 2 GB.
 *
 * This class is only called from #if sys code. Embedded assets use the normal
 * in-memory Song.loadFromJson fallback.
 */
class ChartJsonStream
{
	// Keep the just-created sidecar reader open across the Freeplay/Story -> PlayState
	// state transition. This avoids reopening a large temporary file after the loader
	// has returned and also keeps the underlying file handle valid if the path changes.
	private static var preparedReaders:Map<String, ChartJsonStream> = new Map<String, ChartJsonStream>();
	private static var deletePreparedOnDiscard:Map<String, Bool> = new Map<String, Bool>();
	// The sidecar belongs to the loaded SONG, not to one PlayState instance.
	// Keep its path across state resets so Retry can reopen it from byte zero.
	private static var currentSidecarPath:String = null;
	private static var currentSidecarReader:ChartJsonStream = null;

	private var file:FileInput;
	private var additionalPartPaths:Array<String> = [];
	private var additionalPartIndex:Int = 0;
	private var binaryPartFiles:Bool = false;
	private var binaryVersion:Int = 1;
	private var byteBuffer:Bytes = Bytes.alloc(1024 * 1024);
	private var bufferPosition:Int = 0;
	private var bufferLength:Int = 0;
	private var logicalPosition:Float = 0;
	private var lookahead:Int = -2;
	private var sidecarOutput:FileOutput = null;
	private var sidecarOutputPath:String = null;
	// Disabled NoteForge mode keeps note rows in normal sectionNotes arrays.
	private var materializeNotesInMemory:Bool = false;
	// Batch tiny record headers and note rows into large writes. This avoids
	// per-byte File_Write_char calls for charts containing billions of notes.
	private var sidecarWriteBuffer:Bytes = Bytes.alloc(1024 * 1024);
	private var sidecarWritePosition:Int = 0;
	private var sidecarBytesWritten:Float = 0;
	private var currentSectionIndex:Int = -1;
	/** Adds a global section offset when reading sequential named JSON parts. */
	private var sectionIndexOffset:Int = 0;
	private var noteRowBuffer:Bytes = Bytes.alloc(4096);

	/** Open a completed sidecar for sequential gameplay reads. */
	public function new(path:String, ?additionalPaths:Array<String>, ?binaryParts:Bool = false)
	{
		if (path == null || path.length == 0 || !sys.FileSystem.exists(path))
			throw 'Chart stream file does not exist: ' + path;
		additionalPartPaths = additionalPaths == null ? [] : additionalPaths.copy();
		additionalPartIndex = 0;
		binaryPartFiles = binaryParts;
		openPart(path);
	}

	private function openPart(path:String):Void
	{
		if (file != null) file.close();
		file = File.read(path, true);
		bufferPosition = 0;
		bufferLength = 0;
		lookahead = -2;
		currentSectionIndex = -1;
		if (binaryPartFiles)
		{
			var h:Int = file.readByte();
			var s:Int = file.readByte();
			var c:Int = file.readByte();
			var b:Int = file.readByte();
			file.bigEndian = true;
			var version:Int = file.readInt32();
			if (h != 72 || s != 83 || c != 67 || b != 66 || (version != 1 && version != 2))
				throw 'Invalid H-Slice binary chart part: ' + path;
			binaryVersion = version;
		}
	}

	private function advancePart():Bool
	{
		if (additionalPartIndex >= additionalPartPaths.length) return false;
		var nextPath:String = additionalPartPaths[additionalPartIndex++];
		if (!sys.FileSystem.exists(nextPath))
			throw 'Missing split chart part: ' + nextPath;
		openPart(nextPath);
		return true;
	}

	/** Reuse the sidecar reader opened immediately after the write completed. */
	public static function takePreparedReader(path:String):ChartJsonStream
	{
		var key = normalizeSidecarPath(path);
		var prepared = preparedReaders.get(key);
		if (prepared != null)
			preparedReaders.remove(key);
		else
			prepared = new ChartJsonStream(key);

		currentSidecarPath = key;
		currentSidecarReader = prepared;
		return prepared;
	}

	/** Close and remove a prepared reader when a chart load is abandoned. */
	public static function discardPreparedReader(path:String):Void
	{
		if (path == null || path.length == 0) return;
		var key = normalizeSidecarPath(path);
		var prepared = preparedReaders.get(key);
		if (prepared != null)
		{
			preparedReaders.remove(key);
			prepared.close();
		}

		var currentKey:String = normalizeSidecarPath(currentSidecarPath);
		if (currentKey != null && currentKey == key)
		{
			if (currentSidecarReader != null) currentSidecarReader.close();
			currentSidecarReader = null;
			currentSidecarPath = null;
		}
		var shouldDelete:Bool = deletePreparedOnDiscard.exists(key) && deletePreparedOnDiscard.get(key);
		deletePreparedOnDiscard.remove(key);
		if (shouldDelete && sys.FileSystem.exists(key) && !sys.FileSystem.isDirectory(key)) sys.FileSystem.deleteFile(key);
	}

	private static function normalizeSidecarPath(path:String):String
	{
		// C++ FileSystem.fullPath() may return null for a path that does not
		// exist yet. Never replace a valid candidate with that null result.
		if (path == null || path.length == 0) return null;
		try
		{
			var resolved:String = sys.FileSystem.fullPath(path);
			if (resolved != null && resolved.length > 0) return resolved;
		}
		catch (error:Dynamic) {}
		return path;
	}

	/** Read only the start of a file to detect split manifests without loading a huge part. */
	public static function isSplitChart(path:String):Bool
	{
		if (path == null || path.length == 0 || !sys.FileSystem.exists(path)) return false;
		var input:FileInput = null;
		try
		{
			var fileSize:Float = sys.FileSystem.stat(path).size;
			var prefixLength:Int = Std.int(Math.min(1048576.0, fileSize));
			if (prefixLength <= 0) return false;
			input = File.read(path, true);
			var prefix:Bytes = input.read(prefixLength);
			var text:String = prefix.toString();
			input.close();
			return text.indexOf('"__hscSplitJson"') >= 0 || text.indexOf('"__hscBinarySplit"') >= 0;
		}
		catch (error:Dynamic)
		{
			if (input != null) input.close();
			return false;
		}
	}

	/**
	 * Resolve a numbered JSON part beside the first part. Matching is
	 * case-insensitive so charts exported on Windows also work on Linux/macOS.
	 * Example: chart.json -> chart-2.json -> chart-3.json.
	 */
	/**
	 * Detect chart files named like "FLP 6 part 1 chart.json" and collect
	 * every sibling part in numeric order. This is deliberately separate from
	 * the __hscSplitJson manifest format: these are ordinary, independently
	 * valid chart JSON documents whose section arrays are concatenated.
	 */
	private static function resolveNamedMultipartParts(path:String):Array<String>
	{
		if (path == null || path.length == 0 || !sys.FileSystem.exists(path)) return null;
		var directory:String = Path.directory(path);
		if (directory == null || directory.length == 0) directory = '.';
		var basename:String = Path.withoutExtension(Path.withoutDirectory(path));
		var pattern = new EReg('^(.*) part ([0-9]+) chart$', 'i');
		if (!pattern.match(basename)) return null;
		var groupName:String = pattern.matched(1);
		var wantedGroup:String = new EReg('[^a-z0-9]', 'g').replace(groupName.toLowerCase(), '');
		var numbered:Array<{index:Int, path:String}> = [];
		var entryPattern = new EReg('^(.*) part ([0-9]+) chart\\.json$', 'i');
		try
		{
			for (entry in sys.FileSystem.readDirectory(directory))
			{
				if (!entryPattern.match(entry)) continue;
				var candidateGroup:String = new EReg('[^a-z0-9]', 'g').replace(entryPattern.matched(1).toLowerCase(), '');
				if (candidateGroup != wantedGroup) continue;
				var index:Int = Std.parseInt(entryPattern.matched(2));
				var candidate:String = Path.join([directory, entry]);
				if (index > 0 && sys.FileSystem.exists(candidate) && !sys.FileSystem.isDirectory(candidate))
					numbered.push({index: index, path: candidate});
			}
		}
		catch (error:Dynamic) return null;
		if (numbered.length < 2) return null;
		numbered.sort(function(a, b) return a.index - b.index);
		// Do not silently skip a missing part: that would produce a corrupted chart.
		var result:Array<String> = [];
		for (i in 0...numbered.length)
		{
			if (numbered[i].index != i + 1)
				throw 'Multipart chart "' + groupName + '" is missing part ' + (i + 1);
			result.push(numbered[i].path);
		}
		return result;
	}

	/** True when a path belongs to a numbered "name part N chart.json" set. */
	public static function hasNamedMultipartParts(path:String):Bool
	{
		var parts = resolveNamedMultipartParts(path);
		return parts != null && parts.length > 1;
	}

	private static function resolveNumberedJsonPart(basePath:String, partIndex:Int):String
	{
		var base:String = Path.withoutExtension(basePath);
		var wantedName:String = Path.withoutDirectory(base) + '-' + partIndex + '.json';
		var direct:String = base + '-' + partIndex + '.json';
		if (sys.FileSystem.exists(direct) && !sys.FileSystem.isDirectory(direct)) return direct;

		var directory:String = Path.directory(basePath);
		if (directory == null || directory.length == 0) directory = '.';
		if (!sys.FileSystem.exists(directory) || !sys.FileSystem.isDirectory(directory)) return null;
		var wantedLower:String = wantedName.toLowerCase();
		try
		{
			for (entry in sys.FileSystem.readDirectory(directory))
			{
				if (entry.toLowerCase() != wantedLower) continue;
				var candidate:String = Path.join([directory, entry]);
				if (sys.FileSystem.exists(candidate) && !sys.FileSystem.isDirectory(candidate)) return candidate;
			}
		}
		catch (error:Dynamic) {}
		return null;
	}

	/** Build a stable cache identity from the source path, byte size, and modification time. */
	private static function getPersistentCacheIdentity(path:String):Dynamic
	{
		var normalizedPath:String = normalizeSidecarPath(path);
		var stat = sys.FileSystem.stat(path);
		var sourceSize:Float = stat.size;
		var sourceMtime:Float = stat.mtime.getTime();
		var identity:String = normalizedPath + '|' + Std.string(sourceSize) + '|' + Std.string(sourceMtime);
		return {
			path: normalizedPath,
			size: sourceSize,
			mtime: sourceMtime,
			key: Md5.encode(identity)
		};
	}

	/** Return cached song metadata only when it exactly matches the source identity. */
	private static function readPersistentCache(cachePath:String, metadataPath:String, identity:Dynamic):Dynamic
	{
		if (cachePath == null || metadataPath == null || !sys.FileSystem.exists(cachePath) || !sys.FileSystem.exists(metadataPath)) return null;
		if (sys.FileSystem.isDirectory(cachePath) || sys.FileSystem.isDirectory(metadataPath)) return null;
		try
		{
			var envelope:Dynamic = Json.parse(File.getContent(metadataPath));
			if (envelope == null || Reflect.field(envelope, 'version') != 1) return null;
			if (Reflect.field(envelope, 'sourcePath') != identity.path) return null;
			if (Reflect.field(envelope, 'sourceSize') != identity.size) return null;
			if (Reflect.field(envelope, 'sourceMtime') != identity.mtime) return null;
			var song:Dynamic = Reflect.field(envelope, 'song');
			if (song == null || !Reflect.hasField(song, 'notes') || !Std.isOfType(Reflect.field(song, 'notes'), Array)) return null;
			return song;
		}
		catch (error:Dynamic)	{ return null; }
	}

	/** Parse song metadata and stream raw note rows into a temporary sidecar. */
	public static function loadSong(path:String, ?materializeNotes:Bool = false):Dynamic
	{
		if (materializeNotes)
		{
			if (currentSidecarPath != null) discardPreparedReader(currentSidecarPath);
			return loadSongMaterialized(path);
		}
		if (currentSidecarPath != null) discardPreparedReader(currentSidecarPath);
		var reader:ChartJsonStream = null;
		var outputPath:String = null;
		var preparedReader:ChartJsonStream = null;
		var cachePath:String = null;
		var cacheMetadataPath:String = null;
		var cacheMetadataTempPath:String = null;
		var cacheIdentity:Dynamic = null;
		var cachePublished:Bool = false;
		try
		{
			// Create a writable cache location first; it also determines which
			// filesystem will hold the persistent sidecar.
			outputPath = createSidecarPath();
			if (outputPath == null || outputPath.length == 0)
				throw 'Chart stream sidecar path creation returned an empty path';
			try
			{
				cacheIdentity = getPersistentCacheIdentity(path);
				var cacheDirectory:String = Path.directory(outputPath);
				cachePath = Path.join([cacheDirectory, 'andres_chart_' + cacheIdentity.key + '.bin']);
				cacheMetadataPath = cachePath + '.meta.json';
			}
			catch (identityError:Dynamic)
			{
				cacheIdentity = null; // Streaming still works when cache identity cannot be read.
			}

			if (cacheIdentity != null)
			{
				var cachedSong:Dynamic = readPersistentCache(cachePath, cacheMetadataPath, cacheIdentity);
				if (cachedSong != null)
				{
					if (sys.FileSystem.exists(outputPath)) sys.FileSystem.deleteFile(outputPath);
					var sourcePath:String = cacheIdentity.path;
					preparedReader = new ChartJsonStream(cachePath);
					var normalizedCachePath:String = normalizeSidecarPath(cachePath);
					preparedReaders.set(normalizedCachePath, preparedReader);
					deletePreparedOnDiscard.set(normalizedCachePath, false);
					currentSidecarPath = normalizedCachePath;
					currentSidecarReader = preparedReader;
					Reflect.setField(cachedSong, '__chartStreamPath', normalizedCachePath);
					Reflect.setField(cachedSong, '__chartSourcePath', sourcePath);
					return cachedSong;
				}
			}

			reader = new ChartJsonStream(path);
			reader.sidecarOutput = File.write(outputPath, true);
			reader.sidecarOutput.bigEndian = true;
			reader.sidecarOutputPath = outputPath;
			var song = reader.parseRootSong();

			if (Reflect.field(song, '__hscBinarySplit') == true)
			{
				// Binary manifest contains section metadata only. The note stream lives
				// in adjacent HSCB parts and is read directly without a RAM copy.
				reader.flushSidecarOutput();
				reader.sidecarOutput.close();
				reader.sidecarOutput = null;
				reader.close();
				if (sys.FileSystem.exists(outputPath)) sys.FileSystem.deleteFile(outputPath);
				var partCount:Int = Std.int(Reflect.field(song, '__hscBinaryPartCount'));
				if (partCount < 1) throw 'Invalid binary chart manifest: no data parts were recorded';
				var base:String = Path.withoutExtension(path);
				var firstPart:String = base + '.bin';
				var additional:Array<String> = [];
				for (partIndex in 2...(partCount + 1)) additional.push(base + '-' + partIndex + '.bin');
				preparedReader = new ChartJsonStream(firstPart, additional, true);
				var key:String = normalizeSidecarPath(firstPart);
				preparedReaders.set(key, preparedReader);
				deletePreparedOnDiscard.set(key, false);
				currentSidecarPath = key;
				currentSidecarReader = preparedReader;
				Reflect.setField(song, '__chartStreamPath', key);
				Reflect.setField(song, '__chartSourcePath', normalizeSidecarPath(path));
				return song;
			}

			var namedParts:Array<String> = resolveNamedMultipartParts(path);
			if (namedParts != null && namedParts.length > 1)
			{
				var mergedSections:Array<Dynamic> = Reflect.field(song, 'notes');
				if (mergedSections == null || !Std.isOfType(mergedSections, Array))
					throw 'Multipart chart part 1 has no notes/sections array: ' + namedParts[0];
				var sectionOffset:Int = mergedSections.length;
				for (partNumber in 1...namedParts.length)
				{
					var partPath:String = namedParts[partNumber];
					var partReader = new ChartJsonStream(partPath);
					reader.flushSidecarOutput();
					partReader.sectionIndexOffset = sectionOffset;
					partReader.sidecarOutput = reader.sidecarOutput;
					partReader.sidecarOutputPath = outputPath;
					var partSong:Dynamic = null;
					try
					{
						partSong = partReader.parseRootSong();
						partReader.flushSidecarOutput();
						reader.sidecarOutput = partReader.sidecarOutput;
						partReader.sidecarOutput = null;
						partReader.close();
					}
					catch (partError:Dynamic)
					{
						partReader.sidecarOutput = null;
						partReader.close();
						throw 'Failed to parse multipart chart part ' + (partNumber + 1) + ' (' + partPath + '): ' + Std.string(partError);
					}
					var moreSections:Array<Dynamic> = Reflect.field(partSong, 'notes');
					if (moreSections == null || !Std.isOfType(moreSections, Array))
						throw 'Multipart chart part has no notes/sections array: ' + partPath;
					for (section in moreSections) mergedSections.push(section);
					sectionOffset = mergedSections.length;
					var moreEvents:Array<Dynamic> = Reflect.field(partSong, 'events');
					if (moreEvents != null && moreEvents.length > 0)
					{
						var mergedEvents:Array<Dynamic> = Reflect.field(song, 'events');
						if (mergedEvents == null) { mergedEvents = []; Reflect.setField(song, 'events', mergedEvents); }
						for (event in moreEvents) mergedEvents.push(event);
					}
				}
				Reflect.setField(song, 'notes', mergedSections);
			}

			if (Reflect.field(song, '__hscSplitJson') == true)
			{
				var partIndex:Int = 2;
				while (partIndex <= 100000)
				{
					var partPath:String = resolveNumberedJsonPart(path, partIndex);
					if (partPath == null) break;
					var partReader = new ChartJsonStream(partPath);
					reader.flushSidecarOutput();
					partReader.sidecarOutput = reader.sidecarOutput;
					partReader.sidecarOutputPath = outputPath;
					var partSong:Dynamic = partReader.parseRootSong();
					partReader.flushSidecarOutput();
					reader.sidecarOutput = partReader.sidecarOutput;
					partReader.sidecarOutput = null;
					partReader.close();
					var moreEvents:Array<Dynamic> = Reflect.field(partSong, 'events');
					if (moreEvents != null && moreEvents.length > 0)
					{
						var mergedEvents:Array<Dynamic> = Reflect.field(song, 'events');
						if (mergedEvents == null) { mergedEvents = []; Reflect.setField(song, 'events', mergedEvents); }
						for (event in moreEvents) mergedEvents.push(event);
					}
					partIndex++;
				}
				var metadataSections:Array<Dynamic> = Reflect.field(song, '__hscSectionMetadata');
				if (metadataSections == null) throw 'Split JSON chart is missing section metadata';
				Reflect.setField(song, 'notes', metadataSections);
			}

			reader.flushSidecarOutput();
			reader.sidecarOutput.close();
			reader.sidecarOutput = null;
			reader.close();

			// Publish a reusable cache only after the complete sidecar has been
			// written. The metadata file is renamed last, so incomplete caches
			// are never treated as valid on the next launch.
			if (cacheIdentity != null && cachePath != null && cacheMetadataPath != null)
			{
				try
				{
					cacheMetadataTempPath = cacheMetadataPath + '.tmp_' + Std.string(Std.random(1000000000));
					var envelope:Dynamic = {
						version: 1,
						sourcePath: cacheIdentity.path,
						sourceSize: cacheIdentity.size,
						sourceMtime: cacheIdentity.mtime,
						song: song
					};
					File.saveContent(cacheMetadataTempPath, Json.stringify(envelope));
					if (sys.FileSystem.exists(cacheMetadataPath)) sys.FileSystem.deleteFile(cacheMetadataPath);
					if (sys.FileSystem.exists(cachePath)) sys.FileSystem.deleteFile(cachePath);
					sys.FileSystem.rename(outputPath, cachePath);
					outputPath = cachePath;
					sys.FileSystem.rename(cacheMetadataTempPath, cacheMetadataPath);
					cacheMetadataTempPath = null;
					cachePublished = true;
				}
				catch (cacheError:Dynamic)
				{
					if (cacheMetadataTempPath != null && sys.FileSystem.exists(cacheMetadataTempPath))
						try sys.FileSystem.deleteFile(cacheMetadataTempPath) catch (cleanupError:Dynamic) {}
					// Persistent caching is optional; use the completed temporary file.
					if (outputPath == null || !sys.FileSystem.exists(outputPath))
						throw 'Chart parsed successfully but could not publish its persistent cache: ' + Std.string(cacheError);
				}
			}

			outputPath = normalizeSidecarPath(outputPath);
			if (!sys.FileSystem.exists(outputPath))
				throw 'Chart stream sidecar was not created. Check that the cache directory is writable and has enough free space: ' + outputPath;
			preparedReader = new ChartJsonStream(outputPath);
			preparedReaders.set(outputPath, preparedReader);
			deletePreparedOnDiscard.set(outputPath, !cachePublished);
			currentSidecarPath = outputPath;
			currentSidecarReader = preparedReader;
			Reflect.setField(song, '__chartStreamPath', outputPath);
			Reflect.setField(song, '__chartSourcePath', normalizeSidecarPath(path));
			return song;
		}
		catch (error:Dynamic)
		{
			if (reader != null)
				try reader.close() catch (closeError:Dynamic) {}
			if (preparedReader != null)
			{
				try
				{
					preparedReader.close();
				}
				catch (closeError:Dynamic) {}
			}
			if (cacheMetadataTempPath != null && sys.FileSystem.exists(cacheMetadataTempPath))
				try sys.FileSystem.deleteFile(cacheMetadataTempPath) catch (cleanupError:Dynamic) {}
			if (outputPath != null && outputPath.length > 0 && sys.FileSystem.exists(outputPath)
				&& (cachePublished == false || outputPath != cachePath))
				try sys.FileSystem.deleteFile(outputPath) catch (cleanupError:Dynamic) {}
			throw error;
		}
	}


	/**
	 * Parse a JSON/H-Slice split chart into ordinary Psych sectionNotes arrays.
	 * This is intentionally used only when NoteForge is disabled: the standard
	 * Note renderer needs the complete in-memory arrays rather than a sidecar.
	 */
	private static function loadSongMaterialized(path:String):Dynamic
	{
		var reader:ChartJsonStream = new ChartJsonStream(path);
		reader.materializeNotesInMemory = true;
		var song:Dynamic = null;
		try
		{
			song = reader.parseRootSong();
			reader.close();
		}
		catch (error:Dynamic)
		{
			try reader.close() catch (closeError:Dynamic) {}
			throw error;
		}

		if (Reflect.field(song, '__hscBinarySplit') == true)
		{
			// The manifest contains section metadata; rebuild the ordinary row arrays
			// by consuming the HSCB record stream directly.
			var partCount:Int = Std.int(Reflect.field(song, '__hscBinaryPartCount'));
			if (partCount < 1) throw 'Invalid H-Slice binary chart manifest: no data parts were recorded';
			var base:String = Path.withoutExtension(path);
			var firstPart:String = base + '.bin';
			var additional:Array<String> = [];
			for (partIndex in 2...(partCount + 1)) additional.push(base + '-' + partIndex + '.bin');
			var binaryReader:ChartJsonStream = new ChartJsonStream(firstPart, additional, true);
			try
			{
				var sections:Array<Dynamic> = cast Reflect.field(song, 'notes');
				if (sections == null) throw 'H-Slice binary chart manifest has no section metadata';
				for (section in sections)
				{
					if (section != null && Reflect.field(section, 'sectionNotes') == null)
						Reflect.setField(section, 'sectionNotes', []);
				}
				while (true)
				{
					var record:Dynamic = binaryReader.readNextRecord();
					if (record == null) break;
					var sectionIndex:Int = Std.int(Reflect.field(record, 'sectionIndex'));
					if (sectionIndex < 0 || sectionIndex >= sections.length)
						throw 'H-Slice binary chart record references invalid section ' + sectionIndex;
					var section:Dynamic = sections[sectionIndex];
					if (section == null)
					{
						section = {sectionNotes: []};
						sections[sectionIndex] = section;
					}
					var rows:Array<Dynamic> = cast Reflect.field(section, 'sectionNotes');
					if (rows == null) { rows = []; Reflect.setField(section, 'sectionNotes', rows); }
					rows.push(Reflect.field(record, 'row'));
				}
				Reflect.setField(song, 'notes', sections);
			}
			catch (error:Dynamic)
			{
				try binaryReader.close() catch (closeError:Dynamic) {}
				throw error;
			}
			binaryReader.close();
			return song;
		}

		var namedParts:Array<String> = resolveNamedMultipartParts(path);
		if (namedParts != null && namedParts.length > 1)
		{
			var mergedSections:Array<Dynamic> = cast Reflect.field(song, 'notes');
			if (mergedSections == null) throw 'Multipart chart has no notes/sections array: ' + path;
			for (partNumber in 1...namedParts.length)
			{
				var partReader:ChartJsonStream = new ChartJsonStream(namedParts[partNumber]);
				partReader.materializeNotesInMemory = true;
				var partSong:Dynamic = null;
				try
				{
					partSong = partReader.parseRootSong();
					partReader.close();
				}
				catch (error:Dynamic)
				{
					try partReader.close() catch (closeError:Dynamic) {}
					throw error;
				}
				var moreSections:Array<Dynamic> = cast Reflect.field(partSong, 'notes');
				if (moreSections == null) throw 'Multipart chart part has no notes/sections array: ' + namedParts[partNumber];
				for (section in moreSections) mergedSections.push(section);
				appendEvents(song, partSong);
			}
			Reflect.setField(song, 'notes', mergedSections);
			return song;
		}

		if (Reflect.field(song, '__hscSplitJson') == true)
		{
			var metadataSections:Array<Dynamic> = cast Reflect.field(song, '__hscSectionMetadata');
			if (metadataSections == null) throw 'Split JSON chart is missing section metadata';
			var fragments:Array<Dynamic> = cast Reflect.field(song, 'notes');
			if (fragments == null) fragments = [];
			var partIndex:Int = 2;
			while (partIndex <= 100000)
			{
				var partPath:String = resolveNumberedJsonPart(path, partIndex);
				if (partPath == null) break;
				var partReader:ChartJsonStream = new ChartJsonStream(partPath);
				partReader.materializeNotesInMemory = true;
				var partSong:Dynamic = null;
				try
				{
					partSong = partReader.parseRootSong();
					partReader.close();
				}
				catch (error:Dynamic)
				{
					try partReader.close() catch (closeError:Dynamic) {}
					throw error;
				}
				var moreFragments:Array<Dynamic> = cast Reflect.field(partSong, 'notes');
				if (moreFragments != null)
					for (fragment in moreFragments) fragments.push(fragment);
				appendEvents(song, partSong);
				partIndex++;
			}

			var rowsBySection:Map<Int, Array<Dynamic>> = new Map();
			for (fragmentIndex in 0...fragments.length)
			{
				var fragment:Dynamic = fragments[fragmentIndex];
				if (fragment == null) continue;
				var rawIndex:Dynamic = Reflect.field(fragment, '__hscSectionIndex');
				if (rawIndex == null) throw 'Split JSON chart fragment is missing its section index';
				var sectionIndex:Int = Std.int(rawIndex);
				if (sectionIndex < 0 || sectionIndex >= metadataSections.length)
					throw 'Split JSON chart fragment references invalid section ' + sectionIndex;
				var rows:Array<Dynamic> = rowsBySection.get(sectionIndex);
				if (rows == null) { rows = []; rowsBySection.set(sectionIndex, rows); }
				var fragmentRows:Array<Dynamic> = cast Reflect.field(fragment, 'sectionNotes');
				if (fragmentRows != null) for (row in fragmentRows) rows.push(row);
			}
			for (sectionIndex in 0...metadataSections.length)
			{
				var section:Dynamic = metadataSections[sectionIndex];
				if (section == null) { section = {}; metadataSections[sectionIndex] = section; }
				var rows:Array<Dynamic> = rowsBySection.get(sectionIndex);
				Reflect.setField(section, 'sectionNotes', rows == null ? [] : rows);
			}
			Reflect.setField(song, 'notes', metadataSections);
		}
		return song;
	}

	private static function appendEvents(target:Dynamic, source:Dynamic):Void
	{
		var moreEvents:Array<Dynamic> = null;
		if (source != null) moreEvents = cast Reflect.field(source, 'events');
		if (moreEvents == null || moreEvents.length == 0) return;
		var events:Array<Dynamic> = cast Reflect.field(target, 'events');
		if (events == null) { events = []; Reflect.setField(target, 'events', events); }
		for (event in moreEvents) events.push(event);
	}

	private static function createSidecarPath():String
	{
		// Try persistent user cache locations first, then OS temp and the launch
		// directory. Do not canonicalize the not-yet-created filename: on C++,
		// FileSystem.fullPath() can return null for a missing file, which used to
		// turn the next File.write(null) into the reported [file_open,null] error.
		var roots:Array<String> = [];
		// Optional override for users whose home/cache filesystem is too small.
		var customRoot:String = Sys.getEnv('ANDRES_JSON_CACHE_ROOT');
		if (customRoot != null && customRoot.length > 0 && !roots.contains(customRoot)) roots.push(customRoot);
		var xdg:String = Sys.getEnv('XDG_CACHE_HOME');
		if (xdg != null && xdg.length > 0 && !roots.contains(xdg)) roots.push(xdg);

		var home:String = Sys.getEnv('HOME');
		if (home != null && home.length > 0)
		{
			var homeCache:String = Path.join([home, '.cache']);
			if (homeCache != null && homeCache.length > 0 && !roots.contains(homeCache)) roots.push(homeCache);
		}

		var temp:String = Sys.getEnv('TMPDIR');
		if (temp != null && temp.length > 0 && !roots.contains(temp)) roots.push(temp);
		#if windows
		var winTemp:String = Sys.getEnv('TEMP');
		if (winTemp != null && winTemp.length > 0 && !roots.contains(winTemp)) roots.push(winTemp);
		var winTmp:String = Sys.getEnv('TMP');
		if (winTmp != null && winTmp.length > 0 && !roots.contains(winTmp)) roots.push(winTmp);
		#else
		if (!roots.contains('/tmp')) roots.push('/tmp');
		#end
		var cwd:String = Sys.getCwd();
		if (cwd != null && cwd.length > 0 && !roots.contains(cwd)) roots.push(cwd);

		var lastError:String = 'No candidate cache or temporary directory was available';
		for (root in roots)
		{
			var probePath:String = null;
			try
			{
				if (root == null || root.length == 0)
					throw 'Empty cache root';

				var directory:String = Path.join([root, 'hslice', 'chart-streams']);
				if (directory == null || directory.length == 0)
					throw 'Could not construct sidecar directory from root: ' + root;
				ensureDirectory(directory);
				if (!sys.FileSystem.exists(directory) || !sys.FileSystem.isDirectory(directory))
					throw 'Sidecar cache path is not a directory: ' + directory;

				// The directory exists, so resolving it is safe. Join the filename only
				// after that; never call fullPath() on a file that does not exist yet.
				var absoluteDirectory:String = normalizeSidecarPath(directory);
				if (absoluteDirectory == null || absoluteDirectory.length == 0)
					absoluteDirectory = directory;
				var unique:String = Std.string(Date.now().getTime()) + '_' + Std.string(Std.random(1000000));
				probePath = Path.join([absoluteDirectory, 'hslice_chart_stream_' + unique + '.bin']);
				if (probePath == null || probePath.length == 0)
					throw 'Could not construct chart-stream filename in: ' + absoluteDirectory;

				var probe:FileOutput = File.write(probePath, true);
				probe.close();
				if (!sys.FileSystem.exists(probePath) || sys.FileSystem.isDirectory(probePath))
					throw 'Sidecar write probe did not create a regular file: ' + probePath;

				// Keep the empty file. loadSong() will reopen and truncate this exact
				// path for the real stream, avoiding a delete/recreate race.
				var resolvedPath:String = normalizeSidecarPath(probePath);
				return (resolvedPath != null && resolvedPath.length > 0) ? resolvedPath : probePath;
			}
			catch (error:Dynamic)
			{
				lastError = Std.string(error) + ' (candidate: ' + (probePath == null ? '<null>' : probePath) + ')';
				if (probePath != null && probePath.length > 0 && sys.FileSystem.exists(probePath) && !sys.FileSystem.isDirectory(probePath))
				{
					try
					{
						sys.FileSystem.deleteFile(probePath);
					}
					catch (cleanupError:Dynamic) {}
				}
			}
		}
		throw 'Unable to create a chart-stream sidecar. Checked ' + roots.length + ' locations. Last error: ' + lastError;
	}

	private static function ensureDirectory(path:String):Void
	{
		if (path == null || path.length == 0)
			throw 'Cannot create an empty chart-stream directory path';
		if (sys.FileSystem.exists(path))
		{
			if (!sys.FileSystem.isDirectory(path))
				throw 'Chart-stream path exists but is not a directory: ' + path;
			return;
		}
		var parent:String = Path.directory(path);
		if (parent != null && parent.length > 0 && parent != path && !sys.FileSystem.exists(parent))
			ensureDirectory(parent);
		sys.FileSystem.createDirectory(path);
		if (!sys.FileSystem.exists(path) || !sys.FileSystem.isDirectory(path))
			throw 'Unable to create chart-stream directory: ' + path;
	}

	/** Read one sequential sidecar record. HSCB v1 is JSON-row based; v2 uses direct packed fields and JSON fallback records. */
	public function readNextRecord():Dynamic
	{
		try
		{
			while (true)
			{
				if (binaryPartFiles && binaryVersion >= 2)
				{
					var marker:Int = readBufferedByte();
					if (marker == 0)
					{
						currentSectionIndex = readBufferedInt32LE();
						continue;
					}
					if (marker == 1)
					{
						var time:Float = readBufferedDoubleLE();
						var lane:Int = readBufferedInt32LE();
						var sustain:Float = readBufferedDoubleLE();
						var typeLength:Int = readVarUInt();
						var packedRow:Array<Dynamic> = [time, lane, sustain];
						if (typeLength > 0) packedRow.push(Json.parse(readBufferedBytes(typeLength).toString()));
						return {sectionIndex: currentSectionIndex, row: packedRow};
					}
					if (marker == 2)
					{
						var fallbackLength:Int = readVarUInt();
						if (fallbackLength <= 0) throw 'Invalid HSCB v2 fallback row length';
						return {sectionIndex: currentSectionIndex, row: Json.parse(readBufferedBytes(fallbackLength).toString())};
					}
					throw 'Invalid HSCB v2 record marker: ' + marker;
				}

				var byteLength:Int = readVarUInt();
				if (byteLength == 0)
				{
					currentSectionIndex = readBufferedInt32();
					continue;
				}
				if (byteLength < 0) throw 'Invalid chart stream record length';
				var raw:Bytes = readBufferedBytes(byteLength);
				return {sectionIndex: currentSectionIndex, row: Json.parse(raw.toString())};
			}
		}
		catch (error:Eof)
		{
			if (advancePart()) return readNextRecord();
			return null;
		}
	}

	private function readVarUInt():Int
	{
		var value:Int = 0;
		var shift:Int = 0;
		while (true)
		{
			var byte:Int = readBufferedByte();
			value |= (byte & 0x7F) << shift;
			if ((byte & 0x80) == 0) return value;
			shift += 7;
			if (shift > 28) throw 'Invalid chart stream variable-length integer';
		}
		return value;
	}

	/** Append one byte to the buffered sidecar writer. */
	private function writeSidecarByte(value:Int):Void
	{
		if (sidecarOutput == null) throw 'Chart sidecar writer is not open';
		if (sidecarWritePosition >= sidecarWriteBuffer.length) flushSidecarOutput();
		sidecarWriteBuffer.set(sidecarWritePosition++, value & 0xFF);
	}

	/** Append a big-endian 32-bit integer, matching FileOutput.bigEndian = true. */
	private function writeSidecarInt32(value:Int):Void
	{
		writeSidecarByte(value >>> 24);
		writeSidecarByte(value >>> 16);
		writeSidecarByte(value >>> 8);
		writeSidecarByte(value);
	}

	/** Copy bytes into the 1 MiB output buffer and flush in large blocks. */
	private function writeSidecarBytes(source:Bytes, sourcePosition:Int, length:Int):Void
	{
		var remaining:Int = length;
		var offset:Int = sourcePosition;
		while (remaining > 0)
		{
			if (sidecarWritePosition >= sidecarWriteBuffer.length) flushSidecarOutput();
			var available:Int = sidecarWriteBuffer.length - sidecarWritePosition;
			var count:Int = remaining < available ? remaining : available;
			sidecarWriteBuffer.blit(sidecarWritePosition, source, offset, count);
			sidecarWritePosition += count;
			offset += count;
			remaining -= count;
		}
	}

	/** Flush pending bytes; include the cache path and byte count in failures. */
	private function flushSidecarOutput():Void
	{
		if (sidecarOutput == null || sidecarWritePosition <= 0) return;
		var pending:Int = sidecarWritePosition;
		try
		{
			sidecarOutput.writeFullBytes(sidecarWriteBuffer, 0, pending);
			sidecarBytesWritten += pending;
			sidecarWritePosition = 0;
		}
		catch (error:Dynamic)
		{
			throw 'Chart cache write failed at ' + (sidecarOutputPath == null ? '<unknown path>' : sidecarOutputPath)
				+ ' after ' + Std.string(sidecarBytesWritten) + ' bytes (+ ' + pending + ' buffered): '
				+ Std.string(error) + '. Check free disk space, filesystem limits, and write permissions.';
		}
	}

	private function writeVarUInt(value:Int):Void
	{
		var remaining:Int = value;
		while (remaining >= 0x80)
		{
			writeSidecarByte((remaining & 0x7F) | 0x80);
			remaining = remaining >>> 7;
		}
		writeSidecarByte(remaining);
	}

	public function close():Void
	{
		if (sidecarOutput != null)
		{
			flushSidecarOutput();
			sidecarOutput.close();
			sidecarOutput = null;
		}
		if (file != null)
		{
			file.close();
			file = null;
		}
		// Closing a PlayState reader does not delete its sidecar: a reset may
		// immediately create another PlayState for the same SONG. The path is
		// cleared only by discardPreparedReader() after EOF or chart replacement.
		if (currentSidecarReader == this) currentSidecarReader = null;
	}

	private function parseRootSong():Dynamic
	{
		skipWhitespace();
		// Accept an optional UTF-8 BOM produced by some Windows chart editors.
		if (peekByte() == 239)
		{
			var bom1 = readByte();
			var bom2 = readByte();
			var bom3 = readByte();
			if (bom1 != 239 || bom2 != 187 || bom3 != 191)
				throw 'Invalid UTF-8 BOM at start of chart JSON';
			skipWhitespace();
		}

		// Some exporters wrap the actual chart in `chart`, `data`, `payload`,
		// `songData`, or another object. Parse object containers recursively,
		// intercepting every `notes` array so note rows still go to the sidecar.
		// This avoids materializing a multi-gigabyte nested `notes` collection.
		var root:Dynamic;
		if (peekByte() == 91)
		{
			root = {};
			Reflect.setField(root, 'notes', parseNotesArray());
		}
		else if (peekByte() == 123)
			root = parseContainerObject();
		else
			throw 'Invalid chart JSON: expected a JSON object or section array at the root';

		skipWhitespace();
		if (peekByte() != -1)
			throw 'Invalid chart JSON: unexpected data after the root value';

		var song:Dynamic = findChartPayload(root, 0);
		if (song == null)
			throw 'Invalid chart JSON: no `notes` array was found. Root keys: ' + Reflect.fields(root).join(', ');
		// Split-chart writers put manifest metadata inside the `song` wrapper while
		// storing section fragments beside it. Inherit those fields onto the notes payload.
		var wrapper:Dynamic = Reflect.field(root, 'song');
		if (wrapper != null && song != wrapper && Reflect.isObject(wrapper) && !Std.isOfType(wrapper, Array))
			inheritChartMetadata(wrapper, song);
		return song;
	}

	/** Recursively parse object containers while streaming any `notes` arrays. */
	private function parseContainerObject():Dynamic
	{
		expect(123);
		var value:Dynamic = {};
		skipWhitespace();
		while (peekByte() != 125)
		{
			var key:String = readString();
			expect(58);
			var normalized:String = key.toLowerCase();
			skipWhitespace();
			var child:Dynamic;
			if ((normalized == 'notes' || normalized == 'sections' || normalized == 'chartsections' || normalized == 'songnotes') && peekByte() == 91)
				child = parseNotesArray();
			else if (peekByte() == 123)
				child = parseContainerObject();
			else
				child = parseValue();
			// Normalize structural keys only. Preserve other exporter metadata names.
			var outputKey:String = (normalized == 'notes' || normalized == 'sections' || normalized == 'chartsections' || normalized == 'songnotes') ? 'notes' : (normalized == 'song' ? 'song' : key);
			Reflect.setField(value, outputKey, child);
			skipWhitespace();
			if (peekByte() == 44)
			{
				readByte();
				skipWhitespace();
			}
			else break;
		}
		expect(125);
		return value;
	}

	private function isPreferredChartContainerKey(key:String):Bool
	{
		switch (key.toLowerCase())
		{
			case 'song', 'chart', 'data', 'chartdata', 'songdata', 'payload', 'content', 'level', 'chartinfo':
				return true;
			default:
				return false;
		}
	}

	/** Find the nearest object containing `notes`, preferring conventional wrappers. */
	private function findChartPayload(value:Dynamic, depth:Int):Dynamic
	{
		if (value == null || depth > 16 || !Reflect.isObject(value) || Std.isOfType(value, Array)) return null;
		var notes:Dynamic = Reflect.field(value, 'notes');
		if (notes != null && Std.isOfType(notes, Array)) return value;

		var fields:Array<String> = Reflect.fields(value);
		// Prefer chart-related wrappers before considering arbitrary nested metadata.
		for (field in fields)
		{
			if (!isPreferredChartContainerKey(field)) continue;
			var child:Dynamic = Reflect.field(value, field);
			if (child == null || !Reflect.isObject(child) || Std.isOfType(child, Array)) continue;
			var found:Dynamic = findChartPayload(child, depth + 1);
			if (found != null)
			{
				inheritChartMetadata(value, found);
				return found;
			}
		}
		for (field in fields)
		{
			var child:Dynamic = Reflect.field(value, field);
			if (child == null || !Reflect.isObject(child) || Std.isOfType(child, Array)) continue;
			var found:Dynamic = findChartPayload(child, depth + 1);
			if (found != null)
			{
				inheritChartMetadata(value, found);
				return found;
			}
		}
		return null;
	}

	/** Copy scalar metadata from wrapper objects without overwriting chart fields. */
	private function inheritChartMetadata(parent:Dynamic, child:Dynamic):Void
	{
		for (field in Reflect.fields(parent))
		{
			if (Reflect.hasField(child, field)) continue;
			var item:Dynamic = Reflect.field(parent, field);
			// Keep H-Slice manifest arrays (notably __hscSectionMetadata) intact.
			if (StringTools.startsWith(field.toLowerCase(), '__hsc')
				|| item == null || (!Reflect.isObject(item) && !Std.isOfType(item, Array)) || field.toLowerCase() == 'events')
				Reflect.setField(child, field, item);
		}
	}

	private function peekNextValueIsObject():Bool
	{
		skipWhitespace();
		return peekByte() == 123;
	}

	private function parseSongObject():Dynamic
	{
		expect(123);
		var song:Dynamic = {};
		skipWhitespace();
		while (peekByte() != 125)
		{
			var key:String = readString();
			expect(58);
			var structuralKey:String = key.toLowerCase();
			var isNotesKey:Bool = structuralKey == 'notes' || structuralKey == 'sections' || structuralKey == 'chartsections' || structuralKey == 'songnotes';
			var value:Dynamic = isNotesKey ? parseNotesArray() : parseValue();
			Reflect.setField(song, isNotesKey ? 'notes' : key, value);
			skipWhitespace();
			if (peekByte() == 44)
			{
				readByte();
				skipWhitespace();
			}
			else break;
		}
		expect(125);
		return song;
	}

	private function parseNotesArray():Dynamic
	{
		skipWhitespace();
		if (peekByte() != 91) return parseValue();
		expect(91);
		var sections:Array<Dynamic> = [];
		skipWhitespace();
		while (peekByte() != 93)
		{
			var sectionIndex:Int = sectionIndexOffset + sections.length;
			var value:Dynamic = peekByte() == 123 ? parseSectionObject(sectionIndex) : parseValue();
			sections.push(value);
			skipWhitespace();
			if (peekByte() == 44)
			{
				readByte();
				skipWhitespace();
			}
			else break;
		}
		expect(93);
		return sections;
	}

	private function parseSectionObject(sectionIndex:Int):Dynamic
	{
		expect(123);
		var section:Dynamic = {};
		var foundNotes:Bool = false;
		var actualSectionIndex:Int = sectionIndex;
		skipWhitespace();
		while (peekByte() != 125)
		{
			var key:String = readString();
			expect(58);
			var value:Dynamic;
			if (key.toLowerCase() == '__hscsectionindex')
			{
				value = parseValue();
				actualSectionIndex = Std.int(value);
				Reflect.setField(section, '__hscSectionIndex', actualSectionIndex);
			}
			else if (key.toLowerCase() == 'sectionnotes' || key.toLowerCase() == 'notes')
			{
				foundNotes = true;
				value = streamSectionNotes(actualSectionIndex);
				Reflect.setField(section, 'sectionNotes', value);
			}
			else
			{
				value = parseValue();
				Reflect.setField(section, key, value);
			}
			skipWhitespace();
			if (peekByte() == 44)
			{
				readByte();
				skipWhitespace();
			}
			else break;
		}
		expect(125);
		if (!foundNotes) Reflect.setField(section, 'sectionNotes', []);
		return section;
	}

	/** Copy each note row directly to disk; never keep the section array in RAM. */
	private function streamSectionNotes(sectionIndex:Int):Dynamic
	{
		if (materializeNotesInMemory) return parseGenericArray();
		skipWhitespace();
		if (peekByte() != 91) return parseValue();
		expect(91);
		writeSidecarByte(0); // Section marker; zero-length rows are invalid JSON.
		writeSidecarInt32(sectionIndex);
		skipWhitespace();
		while (peekByte() != 93)
		{
			var rowLength:Int = readNoteRowIntoBuffer();
			writeVarUInt(rowLength);
			writeSidecarBytes(noteRowBuffer, 0, rowLength);
			skipWhitespace();
			if (peekByte() == 44)
			{
				readByte();
				skipWhitespace();
			}
			else break;
		}
		expect(93);
		return [];
	}

	private function parseValue():Dynamic
	{
		skipWhitespace();
		var next = peekByte();
		if (next == 123) return parseGenericObject();
		if (next == 91) return parseGenericArray();
		if (next == 34) return readString();
		return parseScalar();
	}

	private function parseGenericObject():Dynamic
	{
		expect(123);
		var value:Dynamic = {};
		skipWhitespace();
		while (peekByte() != 125)
		{
			var key:String = readString();
			expect(58);
			Reflect.setField(value, key, parseValue());
			skipWhitespace();
			if (peekByte() == 44)
			{
				readByte();
				skipWhitespace();
			}
			else break;
		}
		expect(125);
		return value;
	}

	private function parseGenericArray():Dynamic
	{
		expect(91);
		var value:Array<Dynamic> = [];
		skipWhitespace();
		while (peekByte() != 93)
		{
			value.push(parseValue());
			skipWhitespace();
			if (peekByte() == 44)
			{
				readByte();
				skipWhitespace();
			}
			else break;
		}
		expect(93);
		return value;
	}

	private function parseScalar():Dynamic
	{
		return Json.parse(readRawJsonValue().toString());
	}

	private function readString():String
	{
		return cast Json.parse(readRawJsonValue().toString());
	}

	/** Capture one note-row value into a reusable buffer to avoid per-row allocations. */
	private function readNoteRowIntoBuffer():Int
	{
		skipWhitespace();
		var length:Int = 0;
		var first:Int = readByte();
		if (first < 0) throw new Eof();
		length = appendNoteByte(length, first);
		if (first == 34)
		{
			var escaped:Bool = false;
			while (true)
			{
				var c = readByte();
				if (c < 0) throw new Eof();
				length = appendNoteByte(length, c);
				if (escaped) escaped = false;
				else if (c == 92) escaped = true;
				else if (c == 34) break;
			}
		}
		else if (first == 123 || first == 91)
		{
			var depth:Int = 1;
			var inString:Bool = false;
			var escaped:Bool = false;
			while (depth > 0)
			{
				var c = readByte();
				if (c < 0) throw new Eof();
				length = appendNoteByte(length, c);
				if (inString)
				{
					if (escaped) escaped = false;
					else if (c == 92) escaped = true;
					else if (c == 34) inString = false;
				}
				else if (c == 34) inString = true;
				else if (c == 123 || c == 91) depth++;
				else if (c == 125 || c == 93) depth--;
			}
		}
		else
		{
			while (true)
			{
				var c = peekByte();
				if (c < 0 || c <= 32 || c == 44 || c == 93 || c == 125) break;
				length = appendNoteByte(length, readByte());
			}
		}
		return length;
	}

	private function appendNoteByte(length:Int, value:Int):Int
	{
		if (length >= noteRowBuffer.length)
		{
			var expanded = Bytes.alloc(noteRowBuffer.length * 2);
			expanded.blit(0, noteRowBuffer, 0, noteRowBuffer.length);
			noteRowBuffer = expanded;
		}
		noteRowBuffer.set(length, value);
		return length + 1;
	}

	private function readRawJsonValue():Bytes
	{
		skipWhitespace();
		var output = new BytesBuffer();
		var first:Int = readByte();
		if (first < 0) throw new Eof();
		output.addByte(first);

		if (first == 34)
		{
			var escaped:Bool = false;
			while (true)
			{
				var c = readByte();
				if (c < 0) throw new Eof();
				output.addByte(c);
				if (escaped) escaped = false;
				else if (c == 92) escaped = true;
				else if (c == 34) break;
			}
		}
		else if (first == 123 || first == 91)
		{
			var depth:Int = 1;
			var inString:Bool = false;
			var escaped:Bool = false;
			while (depth > 0)
			{
				var c = readByte();
				if (c < 0) throw new Eof();
				output.addByte(c);
				if (inString)
				{
					if (escaped) escaped = false;
					else if (c == 92) escaped = true;
					else if (c == 34) inString = false;
				}
				else if (c == 34) inString = true;
				else if (c == 123 || c == 91) depth++;
				else if (c == 125 || c == 93) depth--;
			}
		}
		else
		{
			while (true)
			{
				var c = peekByte();
				if (c < 0 || c <= 32 || c == 44 || c == 93 || c == 125) break;
				output.addByte(readByte());
			}
		}
		return output.getBytes();
	}

	private function skipWhitespace():Void
	{
		while (true)
		{
			var c = peekByte();
			if (c == 32 || c == 9 || c == 10 || c == 13) readByte();
			else break;
		}
	}

	private function expect(character:Int):Void
	{
		skipWhitespace();
		var actual = readByte();
		if (actual != character) throw 'Invalid chart JSON: expected "' + String.fromCharCode(character) + '"';
	}

	/** Refill a bounded 64 KiB input buffer from the file. */
	private function readBufferedByte():Int
	{
		if (bufferPosition >= bufferLength)
		{
			try
			{
				bufferLength = file.readBytes(byteBuffer, 0, byteBuffer.length);
			}
			catch (error:Eof)
			{
				bufferLength = 0;
			}
			bufferPosition = 0;
			if (bufferLength <= 0) throw new Eof();
		}
		return byteBuffer.get(bufferPosition++);
	}

	private function readBufferedInt32():Int
	{
		var b0 = readBufferedByte();
		var b1 = readBufferedByte();
		var b2 = readBufferedByte();
		var b3 = readBufferedByte();
		return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3;
	}

	private function readBufferedInt32LE():Int
	{
		var b0 = readBufferedByte();
		var b1 = readBufferedByte();
		var b2 = readBufferedByte();
		var b3 = readBufferedByte();
		return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
	}

	private function readBufferedDoubleLE():Float
	{
		return readBufferedBytes(8).getDouble(0);
	}

	private function readBufferedBytes(length:Int):Bytes
	{
		var result = Bytes.alloc(length);
		var written:Int = 0;
		while (written < length)
		{
			if (bufferPosition >= bufferLength)
			{
				try
				{
					bufferLength = file.readBytes(byteBuffer, 0, byteBuffer.length);
				}
				catch (error:Eof)
				{
					bufferLength = 0;
				}
				bufferPosition = 0;
				if (bufferLength <= 0) throw new Eof();
			}
			var available:Int = bufferLength - bufferPosition;
			var amount:Int = length - written;
			if (amount > available) amount = available;
			result.blit(written, byteBuffer, bufferPosition, amount);
			bufferPosition += amount;
			written += amount;
		}
		return result;
	}

	private function peekByte():Int
	{
		if (lookahead == -2)
		{
			try
			{
				lookahead = readBufferedByte();
			}
			catch (e:Eof)
			{
				lookahead = -1;
			}
		}
		return lookahead;
	}

	private function readByte():Int
	{
		var value:Int;
		if (lookahead != -2)
		{
			value = lookahead;
			lookahead = -2;
		}
		else
		{
			try
			{
				value = readBufferedByte();
			}
			catch (e:Eof)
			{
				value = -1;
			}
		}
		if (value >= 0) logicalPosition += 1;
		return value;
	}
}
