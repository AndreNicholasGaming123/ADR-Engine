package debug;

import flixel.FlxG;
import openfl.display.Sprite;
import openfl.text.TextField;
import openfl.text.TextFormat;
import openfl.text.TextFieldAutoSize;
import openfl.text.Font;
import states.PlayState;

/** Combined FPS and memory counter in one top-left panel. */
class FPSCounter extends Sprite
{
	public var currentFPS(default, null):Int;
	public var memoryMegas(get, never):Float;
	public static var highestMemoryMegas:Float = 0;
	public var fpsText(default, null):TextField;
	public var memoryText(default, null):TextField;
	private var times:Array<Float> = [];
	private var deltaTimeout:Float = 0;
	private var fontLoaded:Bool = false;

	private static inline var BOX_PADDING_X:Float = 14;
	private static inline var BOX_PADDING_Y:Float = 10;
	private static inline var BRACKET:Float = 8;
	private static inline var THICKNESS:Int = 2;

	public function new(x:Float = 10, y:Float = 3, color:Int = 0xFFFFFF)
	{
		super();
		this.x = x;
		this.y = y;
		currentFPS = 0;
		mouseEnabled = false;
		mouseChildren = false;

		var format:TextFormat = new TextFormat('_sans', 14, color);
		#if sys
		try
		{
			var font:Font = Font.fromFile(backend.Paths.font('fps.ttf'));
			if (font != null)
			{
				fontLoaded = true;
				format = new TextFormat(font.fontName, 16, color);
			}
		}
		catch (e:Dynamic) {}
		#end
		fpsText = new TextField();
		fpsText.selectable = false;
		fpsText.mouseEnabled = false;
		fpsText.embedFonts = fontLoaded;
		fpsText.defaultTextFormat = format;
		fpsText.autoSize = TextFieldAutoSize.LEFT;
		fpsText.multiline = false;
		fpsText.x = BOX_PADDING_X;
		fpsText.y = BOX_PADDING_Y;
		addChild(fpsText);

		memoryText = new TextField();
		memoryText.selectable = false;
		memoryText.mouseEnabled = false;
		memoryText.embedFonts = fontLoaded;
		memoryText.defaultTextFormat = format;
		memoryText.autoSize = TextFieldAutoSize.LEFT;
		memoryText.multiline = false;
		memoryText.x = BOX_PADDING_X;
		memoryText.y = BOX_PADDING_Y;
		addChild(memoryText);
		updateMemoryText();
		updateText();
	}

	private function redrawBox():Void
	{
		var w:Float = Math.max(Math.max(fpsText.textWidth, memoryText.textWidth), 150) + BOX_PADDING_X * 2;
		var h:Float = BOX_PADDING_Y + fpsText.height + 2 + memoryText.height + BOX_PADDING_Y + 6;
		memoryText.y = fpsText.y + fpsText.height + 2;

		// One shared panel contains both lines: FPS first, memory directly below.
		graphics.clear();
		graphics.beginFill(0x000000, 0.60);
		graphics.drawRect(0, 0, w, h);
		graphics.endFill();
		graphics.beginFill(0xFFFFFF, 1);
		graphics.drawRect(12, h - 10, Math.max(0, w - 24), THICKNESS);
		graphics.endFill();
		graphics.lineStyle(THICKNESS, 0xFFFFFF, 1, true);
		graphics.moveTo(0, BRACKET); graphics.lineTo(0, 0); graphics.lineTo(BRACKET, 0);
		graphics.moveTo(w - BRACKET, 0); graphics.lineTo(w, 0); graphics.lineTo(w, BRACKET);
		graphics.moveTo(0, h - BRACKET); graphics.lineTo(0, h); graphics.lineTo(BRACKET, h);
		graphics.moveTo(w - BRACKET, h); graphics.lineTo(w, h); graphics.lineTo(w, h - BRACKET);
		graphics.lineStyle();
	}

	private override function __enterFrame(deltaTime:Float):Void
	{
		var now:Float = haxe.Timer.stamp() * 1000;
		times.push(now);
		while (times.length > 0 && times[0] < now - 1000) times.shift();
		if (deltaTimeout < 50)
		{
			deltaTimeout += deltaTime;
			return;
		}
		currentFPS = times.length < FlxG.updateFramerate ? times.length : FlxG.updateFramerate;
		var current:Float = memoryMegas;
		if (current > highestMemoryMegas) highestMemoryMegas = current;
		updateText();
		deltaTimeout = 0;
	}

	public dynamic function updateText():Void
	{
		var fpsLine:String = 'FPS: ' + currentFPS;
		#if desktop
		if (PlayState.instance != null && PlayState.instance.isRendering)
			fpsLine = 'FPS: ' + PlayState.instance.renderFPS + ' (RENDERING MODE)';
		#end
		fpsText.text = fpsLine;
		updateMemoryText();
		if (fontLoaded)
		{
			if (currentFPS >= 60) fpsText.textColor = 0xFFFFFF;
			else if (currentFPS >= 30) fpsText.textColor = 0xFFFF00 + Std.int(255 * ((currentFPS - 30) / 30));
			else if (currentFPS >= 15) fpsText.textColor = 0xFF0000 + (Std.int(255 * ((currentFPS - 15) / 15)) << 8);
			else fpsText.textColor = 0xFF0000;
			memoryText.textColor = 0xFFFFFF;
		}
		redrawBox();
	}

	private function updateMemoryText():Void
	{
		if (memoryText == null) return;
		var currentBytes:Float = memoryMegas * 1024 * 1024;
		var peakBytes:Float = highestMemoryMegas * 1024 * 1024;
		memoryText.text = 'MEM: ' + formatMem(currentBytes) + ' / ' + formatMem(peakBytes);
	}

	public static function formatMem(bytes:Float):String
	{
		if (bytes <= 0) return '0B';
		if (bytes < 1024) return Math.floor(bytes) + 'B';
		if (bytes < 1024 * 1024) return (Math.floor(bytes / 102.4) / 10) + 'KB';
		if (bytes < 1024 * 1024 * 1024) return (Math.floor(bytes / (1024 * 1024) * 100) / 100) + 'MB';
		return (Math.floor(bytes / (1024 * 1024 * 1024) * 100) / 100) + 'GB';
	}

	private function get_memoryMegas():Float
	{
		#if cpp
		return cpp.vm.Gc.memInfo64(cpp.vm.Gc.MEM_INFO_USAGE) / (1024 * 1024);
		#else
		return openfl.system.System.totalMemory / (1024 * 1024);
		#end
	}
}
