package adr.noteoptimiser.play;

import backend.ClientPrefs;
import flixel.FlxG;
import objects.Note;
import states.PlayState;

class Lanes
{
	public static inline var LEFT = 0;
	inline public static var DOWN:Int = 1;
	public static inline var UP:Int = 2;
	public static inline var RIGHT = 3;
	public static inline var DIAMOND:Int = 4;
	public static inline var CIRCLE:Int = 5;

	public static var NOTE_ANIMS:Array<String> = ['purple', 'blue', 'green', 'red', 'rombus', 'circle'];
	public static var STRUM_ANIMS:Array<String> = ['arrowLEFT', 'arrowDOWN', 'arrowUP', 'arrowRIGHT', 'arrowROMBUS', 'arrowCIRCLE'];
	public static var PRESS_ANIMS:Array<String> = ['left', 'down', 'up', 'right', 'rombus', 'circle'];

	static inline var PURPLE:Int = 0;
	static inline var BLUE:Int = 1;
	static inline var GREEN:Int = 2;
	inline static var RED = 3;
	static inline var GREY = 4;
	inline static var YELLOW = 5;
	static inline var VIOLET = 6;
	inline static var DARK_RED:Int = 7;
	static inline var DARK_BLUE = 8;
	inline static var C_PURPLE:Int = 9;
	inline static var C_YELLOW:Int = 14;
	inline static var C_GREY:Int = 13;

	public static var RGB:Array<Array<Int>> = [
		[0xC24B99, 0xFFFFFF, 0x3C1F56], [0x00FFFF, 0xFFFFFF, 0x1542B7], [0x12FA05, 0xFFFFFF, 0x0A4447],
		[0xF9393F, 0xFFFFFF, 0x651038], [0x999999, 0xFFFFFF, 0x201E31], [0xFFFF00, 0xFFFFFF, 0x993300],
		[0x8B4AFF, 0xFFFFFF, 0x3B177D], [0xFF0000, 0xFFFFFF, 0x660000], [0x0033FF, 0xFFFFFF, 0x000066],
		[0xC24B99, 0xFFFFFF, 0x3C1F56], [0x00FFFF, 0xFFFFFF, 0x1542B7], [0x12FA05, 0xFFFFFF, 0x0A4447],
		[0xF9393F, 0xFFFFFF, 0x651038], [0xB8B8B8, 0xFFFFFF, 0x201E31], [0xFFFF00, 0xFFFFFF, 0x993300],
		[0x8B4AFF, 0xFFFFFF, 0x3B177D], [0xFF0000, 0xFFFFFF, 0x660000], [0x0033FF, 0xFFFFFF, 0x000066]
	];

	static var SHAPES:Array<Array<Int>> = [
		[DIAMOND],
		[LEFT, RIGHT],
		[LEFT, DIAMOND, RIGHT],
		[LEFT, DOWN, UP, RIGHT],
		[LEFT, DOWN, DIAMOND, UP, RIGHT],
		[LEFT, UP, RIGHT, LEFT, DOWN, RIGHT],
		[LEFT, UP, RIGHT, DIAMOND, LEFT, DOWN, RIGHT],
		[LEFT, DOWN, UP, RIGHT, LEFT, DOWN, UP, RIGHT],
		[LEFT, DOWN, UP, RIGHT, DIAMOND, LEFT, DOWN, UP, RIGHT]
	];

	static var COLORS:Array<Array<Int>> = [
		[GREY],
		[PURPLE, RED],
		[PURPLE, GREY, RED],
		[PURPLE, BLUE, GREEN, RED],
		[PURPLE, BLUE, GREY, GREEN, RED],
		[PURPLE, GREEN, RED, YELLOW, BLUE, DARK_BLUE],
		[PURPLE, GREEN, RED, GREY, YELLOW, BLUE, DARK_BLUE],
		[PURPLE, BLUE, GREEN, RED, YELLOW, VIOLET, DARK_RED, DARK_BLUE],
		[PURPLE, BLUE, GREEN, RED, GREY, YELLOW, VIOLET, DARK_RED, DARK_BLUE]
	];

	static inline var SIDE_WIDTH:Float = 600;
	public static inline var SWAG_WIDTH:Float = 160 * 0.7;

	public static function shape(keys:Int, lane:Int):Int
	{
		if (keys <= SHAPES.length) return SHAPES[keys - 1][lane];
		return big(keys, lane)[0];
	}

	public static function color(keys:Int, lane:Int):Int
	{
		if(keys <= COLORS.length) return COLORS[keys - 1][lane];
		return big(keys, lane)[1];
	}

	static function big(keys:Int, lane:Int):Array<Int>
	{
		var half:Int = keys >> 1;
		if(keys % 2 == 1 && lane == half) return [DIAMOND, GREY];
		var left:Bool = lane < half;
		var fromEdge:Int = left ? lane : keys - 1 - lane;
		var bands:Int = half >> 2;
		if(fromEdge >= bands * 4) return [CIRCLE, C_GREY];
		var band:Int = fromEdge >> 2;
		var pos:Int = left ? fromEdge % 4 : 3 - fromEdge % 4;
		var group:Int = band >> 1;
		if (band % 2 == 0) return [pos, (group % 2 == 1 ? YELLOW : PURPLE) + pos];
		return [CIRCLE, (group % 2 == 1 ? C_YELLOW : C_PURPLE) + pos];
	}

	public static function laneWidth(keys:Int):Float
	{
		var w:Float = SIDE_WIDTH / keys;
		return w < SWAG_WIDTH ? w : SWAG_WIDTH;
	}

	public static function scale(keys:Int):Float
	{
		var w:Float = SIDE_WIDTH / keys;
		return 0.7 * (w < SWAG_WIDTH ? w / SWAG_WIDTH : 1);
	}

	/**
	 * Match the X position used by PlayState.generateStaticArrows() and
	 * StrumNote.playerPosition(). Keeping one source of truth prevents the
	 * NoteOptimiser lanes from drifting a few pixels away from the receptors.
	 */
	public static function strumX(keys:Int, lane:Int, side:Int, middle:Bool):Float
	{
		var x:Float = middle ? PlayState.STRUM_X_MIDDLESCROLL : PlayState.STRUM_X;
		x += 50 + Note.swagWidth * lane;
		if (side == 1)
			x += FlxG.width / 2;
		else if (middle)
		{
			x += 310;
			if (lane > 1) x += FlxG.width / 2 + 25;
		}
		return x + ClientPrefs.data.noteOptimiserXOffset;
	}
}
