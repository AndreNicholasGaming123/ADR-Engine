package adr.noteforge;

/**
 * NoteForge configuration loaded from manifest/Settings.json.
 * Edit this file manually to change NoteForge behavior. Values are loaded at
 * startup; restart the game after editing the JSON file.
 */
class NoteForgeConfig
{
    public static inline var FILE_NAME:String = 'manifest/Settings.json';
    static var isLoading:Bool = false;

    /** Settings controlled exclusively by manifest/Settings.json. */
    public static function isJsonSetting(variable:String):Bool
    {
        return switch (variable)
        {
            case 'enableNoteForge', 'charsAndBG', 'noteForgeDensityPx', 'noteDrawSkip',
                'noteForgeLaneOffset', 'noteStreamMode', 'noteStreamAhead',
                'noteLoadThreads', 'jsonStreaming', 'disableNoteShaders': true;
            default: false;
        };
    }

    public static function exists():Bool
    {
        #if sys
        return sys.FileSystem.exists(FILE_NAME);
        #else
        return false;
        #end
    }

    public static function load(data:Dynamic):Void
    {
        #if sys
        if (isLoading || data == null) return;
        isLoading = true;
        try
        {
            var path:String = FILE_NAME;
            var directory:String = 'manifest';
            if (!sys.FileSystem.exists(directory)) sys.FileSystem.createDirectory(directory);

            if (!sys.FileSystem.exists(path))
            {
                // Seed the editable manifest with current defaults on first launch.
                writeDefaults(data);
                isLoading = false;
                return;
            }

            var root:Dynamic = haxe.Json.parse(sys.io.File.getContent(path));
            if (root == null || !Reflect.isObject(root))
                throw 'Settings.json root must be a JSON object';

            var settings:Dynamic = Reflect.field(root, 'NoteForge');
            if (settings == null || !Reflect.isObject(settings))
                throw 'Settings.json must contain a NoteForge object';

            Reflect.setField(data, 'enableNoteForge', readBool(settings, 'enabled', Reflect.field(data, 'enableNoteForge')));
            Reflect.setField(data, 'charsAndBG', readBool(settings, 'characterAndBackground', Reflect.field(data, 'charsAndBG')));
            Reflect.setField(data, 'noteForgeDensityPx', clamp(readNumber(settings, 'laneDensityCompaction', Reflect.field(data, 'noteForgeDensityPx')), 0, 10));
            Reflect.setField(data, 'noteDrawSkip', clamp(readNumber(settings, 'noteDrawSkip', Reflect.field(data, 'noteDrawSkip')), 0, 4));
            Reflect.setField(data, 'noteForgeLaneOffset', clamp(readNumber(settings, 'noteLaneXOffset', Reflect.field(data, 'noteForgeLaneOffset')), -16, 16));

            var streamMode:String = readString(settings, 'noteStreaming', Std.string(Reflect.field(data, 'noteStreamMode')));
            if (streamMode != 'Auto' && streamMode != 'On' && streamMode != 'Off') streamMode = 'Auto';
            Reflect.setField(data, 'noteStreamMode', streamMode);

            Reflect.setField(data, 'noteStreamAhead', Std.int(clamp(readNumber(settings, 'streamAhead', Reflect.field(data, 'noteStreamAhead')), 3, 30)));
            Reflect.setField(data, 'noteLoadThreads', Std.int(clamp(readNumber(settings, 'chartLoadThreads', Reflect.field(data, 'noteLoadThreads')), 0, 16)));
            Reflect.setField(data, 'jsonStreaming', readBool(settings, 'jsonStreaming', Reflect.field(data, 'jsonStreaming')));
            Reflect.setField(data, 'disableNoteShaders', readBool(settings, 'disableNoteShaders', Reflect.field(data, 'disableNoteShaders')));
        }
        catch (error:Dynamic)
        {
            trace('NoteForge manifest settings could not be loaded: ' + Std.string(error));
        }
        isLoading = false;
        #end
    }

    /** Persist JSON-authoritative settings after they are changed in the options menu. */
    public static function save(data:Dynamic):Void
    {
        #if sys
        if (data == null) return;
        var directory:String = 'manifest';
        if (!sys.FileSystem.exists(directory)) sys.FileSystem.createDirectory(directory);
        writeDefaults(data);
        #end
    }

    #if sys
    static function writeDefaults(data:Dynamic):Void
    {
        var settings:Dynamic = {
            version: 1,
            NoteForge: {
                enabled: Reflect.field(data, 'enableNoteForge'),
                characterAndBackground: Reflect.field(data, 'charsAndBG'),
                laneDensityCompaction: Reflect.field(data, 'noteForgeDensityPx'),
                noteDrawSkip: Reflect.field(data, 'noteDrawSkip'),
                noteLaneXOffset: Reflect.field(data, 'noteForgeLaneOffset'),
                noteStreaming: Reflect.field(data, 'noteStreamMode'),
                streamAhead: Reflect.field(data, 'noteStreamAhead'),
                chartLoadThreads: Reflect.field(data, 'noteLoadThreads'),
                jsonStreaming: Reflect.field(data, 'jsonStreaming'),
                disableNoteShaders: Reflect.field(data, 'disableNoteShaders')
            }
        };
        sys.io.File.saveContent(FILE_NAME, haxe.Json.stringify(settings, null, '\t') + '\n');
        trace('Created NoteForge settings: ' + FILE_NAME);
    }

    static function readBool(source:Dynamic, key:String, fallback:Dynamic):Bool
    {
        var value:Dynamic = Reflect.field(source, key);
        return Std.isOfType(value, Bool) ? cast value : (fallback == true);
    }

    static function readNumber(source:Dynamic, key:String, fallback:Dynamic):Float
    {
        var value:Dynamic = Reflect.field(source, key);
        if (Std.isOfType(value, Int) || Std.isOfType(value, Float)) return cast value;
        if (Std.isOfType(fallback, Int) || Std.isOfType(fallback, Float)) return cast fallback;
        return 0;
    }

    static function readString(source:Dynamic, key:String, fallback:String):String
    {
        var value:Dynamic = Reflect.field(source, key);
        return Std.isOfType(value, String) ? cast value : fallback;
    }

    static inline function clamp(value:Float, minimum:Float, maximum:Float):Float
        return Math.max(minimum, Math.min(maximum, value));
    #end
}
