package backend;

import openfl.utils.AssetType;
import openfl.utils.Assets as OpenFlAssets;

#if (!flash && sys)
import sys.FileSystem;
import sys.io.File;
#end

/**
 * Shared runtime shader loader for PlayState, Lua and HScript.
 * Fragment shaders are required; a custom vertex shader is optional.
 * Supported locations (highest priority first): current mod, global mods,
 * mods/shaders, current asset level, then assets/shared/shaders.
 */
class ShaderLoader
{
	public static function normalizeName(name:String):String
	{
		if (name == null) return '';
		var clean:String = StringTools.trim(name).split('\\').join('/');
		if (StringTools.startsWith(clean, 'shaders/')) clean = clean.substr('shaders/'.length);
		if (StringTools.endsWith(clean, '.frag')) clean = clean.substr(0, clean.length - 5);
		else if (StringTools.endsWith(clean, '.vert')) clean = clean.substr(0, clean.length - 5);
		return clean;
	}

	#if (!flash && sys)
	public static function load(name:String):Array<String>
	{
		var shaderName:String = normalizeName(name);
		if (shaderName.length == 0) return null;

		var folders:Array<String> = [];
		function addFolder(path:String):Void
		{
			if (path == null || path.length == 0) return;
			if (!StringTools.endsWith(path, '/') && !StringTools.endsWith(path, '\\')) path += '/';
			if (!folders.contains(path)) folders.push(path);
		}

		#if MODS_ALLOWED
		if (Mods.currentModDirectory != null && Mods.currentModDirectory.length > 0)
			addFolder(Paths.mods(Mods.currentModDirectory + '/shaders/'));

		for (mod in Mods.getGlobalMods())
			addFolder(Paths.mods(mod + '/shaders/'));

		addFolder(Paths.mods('shaders/'));
		#end

		if (Paths.currentLevel != null && Paths.currentLevel != 'shared')
			addFolder(Paths.getFolderPath('shaders/', Paths.currentLevel));
		addFolder(Paths.getSharedPath('shaders/'));

		for (folder in folders)
		{
			var fragPath:String = folder + shaderName + '.frag';
			var vertPath:String = folder + shaderName + '.vert';
			var fragment:String = readText(fragPath);
			if (fragment == null || fragment.length == 0) continue;

			// FlxRuntimeShader supplies its default vertex shader when this is null.
			var vertex:String = readText(vertPath);
			return [fragment, vertex];
		}
		return null;
	}

	static function readText(path:String):String
	{
		if (FileSystem.exists(path) && !FileSystem.isDirectory(path))
		{
			try
			{
				return File.getContent(path);
			}
			catch (e:Dynamic)
			{
				return null;
			}
		}
		if (OpenFlAssets.exists(path, AssetType.TEXT))
		{
			try
			{
				return OpenFlAssets.getText(path);
			}
			catch (e:Dynamic)
			{
				return null;
			}
		}
		return null;
	}
	#else
	public static function load(name:String):Array<String>
		return null;
	#end
}
