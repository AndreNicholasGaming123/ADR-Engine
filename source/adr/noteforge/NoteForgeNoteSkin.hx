package adr.noteforge;

import haxe.io.Bytes;
import openfl.Vector;
import openfl.display.BitmapData;
import openfl.geom.Rectangle;
import openfl.utils.ByteArray;

typedef SubTex =
{
	name:String,
	x:Int,
	y:Int,
	w:Int,
	h:Int,
	rot:Bool,
	fx:Int,
	fy:Int,
	fw:Int,
	fh:Int
}

class Sparrow
{
	public var width(default, null):Int;
	public var height(default, null):Int;
	public var subs(default, null):Array<SubTex> = [];
	public var id(default, null):Int = nextId++;

	static var nextId:Int = 0;

	var px:ByteArray;

	public function new(bmp:BitmapData, xml:String)
	{
		width = bmp.width;
		height = bmp.height;
		px = bmp.getPixels(bmp.rect);
		if(xml.charCodeAt(0) == 0xFEFF) xml = xml.substr(1);
		for(node in Xml.parse(xml).firstElement().elementsNamed('SubTexture')) {
			inline function num(a:String, d:Int):Int
			{
				var v:String = node.get(a);
				return v == null ? d : Std.parseInt(v);
			}
			var w:Int = num('width', 0), h:Int = num('height', 0);
			var rot:Bool = node.get('rotated') == 'true';
			subs.push({
				name: node.get('name'),
				x: num('x', 0),
				y: num('y', 0),
				w: w,
				h: h,
				rot: rot,
				fx: num('frameX', 0),
				fy: num('frameY', 0),
				fw: num('frameWidth', rot ? h : w),
				fh: num('frameHeight', rot ? w : h)
			});
		}
	}

	public function frames(prefix:String):Array<SubTex>
	{
		var out:Array<SubTex> = [];
		for (s in subs) {
			if (!StringTools.startsWith(s.name, prefix)) continue;
			var rest:String = StringTools.trim(s.name.substr(prefix.length));
			if(rest.length > 0 && !~/^[0-9]+$/.match(rest)) continue;
			out.push(s);
		}
		out.sort((a, b) -> a.name < b.name ? -1 : a.name > b.name ? 1 : 0);
		return out;
	}

	public inline function argb(x:Int, y:Int):Int
	{
		var o:Int = (y * width + x) * 4;
		return (px[o] << 24) | (px[o + 1] << 16) | (px[o + 2] << 8) | px[o + 3];
	}

	public static function load(key:String):Sparrow
	{
		var png:String = Paths.getPath('images/$key.png', openfl.utils.AssetType.IMAGE);
		var xml:String = Paths.getPath('images/$key.xml', openfl.utils.AssetType.TEXT);
		try {
			if (sys.FileSystem.exists(png) && sys.FileSystem.exists(xml))
				return new Sparrow(BitmapData.fromFile(png), sys.io.File.getContent(xml));
			if (openfl.utils.Assets.exists(png) && openfl.utils.Assets.exists(xml))
				return new Sparrow(openfl.utils.Assets.getBitmapData(png, false), openfl.utils.Assets.getText(xml));
		} catch(e:Dynamic) {
			trace('$key not loaded: $e');
		}
		return null;
	}
}

class NoteForgeNoteSkin
{

	public var atlas(default, null):BitmapData;
	public var rects(default, null):Vector<Float> = new Vector<Float>();

	public var tileW(default, null):Array<Float> = [];
	public var tileH(default, null):Array<Float> = [];

	public var strum(default, null):Array<Int> = [];
	public var confirm(default, null):Array<Array<Int>> = [];
	public var press(default, null):Array<Array<Int>> = [];
	public var note(default, null):Array<Int> = [];

	public var holdPiece(default, null):Array<Int> = [];
	public var holdEnd(default, null):Array<Int> = [];

	public var splash(default, null):Array<Array<Array<Int>>> = [];

	public var splashOff(default, null):Array<Array<Array<Float>>> = [];
	public var splashFps(default, null):Array<Int> = [22, 26];

	public var scale(default, null):Float;
	public var keys(default, null):Int;

	var cells:Array<Cell> = [];
	var cellOf:Map<String, Int> = new Map();

	// whatever skin and splash you picked in visuals
	public function new(keys:Int, splashes:Bool)
	{
		this.keys = keys;
		scale = NoteForgeLanes.scale(keys);
		var fallback:Sparrow = Sparrow.load(objects.Note.defaultNoteSkin);
		var picked:Sparrow = Sparrow.load(objects.Note.defaultNoteSkin + objects.Note.getNoteSkinPostfix());
		var skin:Sparrow = picked != null ? picked : fallback;

		for (l in 0...keys) {
			var shape:Int = NoteForgeLanes.shape(keys, l);
			var own:Bool = skin.frames(NoteForgeLanes.STRUM_ANIMS[shape]).length > 0;
			var src:Sparrow = own || fallback == null ? skin : fallback;
			// NoteForge bakes lane RGB into its atlas. When disabled, do not
			// bake lane palettes into notes, sustains, or receptor animations.
			var disableRGB:Bool = ClientPrefs.data.disableNoteShaders
				|| (PlayState.SONG != null && PlayState.SONG.disableNoteRGB);
			var pal:Array<Int> = disableRGB ? null : colors(l);
			strum.push(first(src, NoteForgeLanes.STRUM_ANIMS[shape], null, 1));
			confirm.push(all(src, NoteForgeLanes.PRESS_ANIMS[shape] + ' confirm', pal, 1));
			press.push(all(src, NoteForgeLanes.PRESS_ANIMS[shape] + ' press', pal, 1));
			var na:String = NoteForgeLanes.NOTE_ANIMS[shape];
			note.push(first(src, na + '0', pal, 1, na));
			holdPiece.push(first(src, na + ' hold piece', pal, 0.6));
			var end:Int = first(src, na + ' hold end', pal, 0.6);
			if(end < 0 && shape == NoteForgeLanes.LEFT) end = first(src, 'pruple end hold', pal, 0.6);
			holdEnd.push(end);
		}

		if(splashes) loadSplashes();
		pack();
	}

	function colors(l:Int):Array<Int>
	{
		if(keys == 4) return [for(c in ClientPrefs.data.arrowRGB[l]) (c:Int)];
		return NoteForgeLanes.RGB[NoteForgeLanes.color(keys, l) % NoteForgeLanes.RGB.length];
	}

	function loadSplashes():Void
	{
		var key:String = objects.NoteSplash.defaultNoteSplash + objects.NoteSplash.getSplashSkinPostfix();
		var sp:Sparrow = Sparrow.load(key);
		if(sp == null) sp = Sparrow.load(key = objects.NoteSplash.defaultNoteSplash);
		if(sp == null) return;
		var raw:String = readText('images/$key.json');
		if(raw == null) return;
		var cfg:Dynamic = haxe.Json.parse(raw);
		// The batched splash atlas is pre-colored too; disable its palette
		// baking along with the runtime RGB shaders.
		var rgb:Bool = cfg.allowRGB != false
			&& !ClientPrefs.data.disableNoteShaders
			&& (PlayState.SONG == null || !PlayState.SONG.disableNoteRGB);
		var mult:Float = scale / 0.7 * (cfg.scale != null ? (cfg.scale : Float) : 1);
		var alpha:Float = ClientPrefs.data.splashAlpha;

		// psych json: 0-3 first set, 4-7 second set
		var byDir:Array<Array<Dynamic>> = [[], [], [], []];
		var anims:Dynamic = cfg.animations;
		if(anims != null) for(name in Reflect.fields(anims)) {
			var a:Dynamic = Reflect.field(anims, name);
			var d:Null<Int> = a.noteData;
			if(d != null && d >= 0 && a.prefix != null) byDir[d % 4].push(a);
		}
		for (list in byDir) list.sort((a, b) -> (a.noteData : Int) - (b.noteData : Int));

		for(list in byDir) if(list.length > 0 && list[0].fps != null) {
			var fps:Array<Int> = list[0].fps;
			if (fps.length > 1) splashFps = [fps[0], fps[1]];
			break;
		}

		for (l in 0...keys) {
			var shape:Int = NoteForgeLanes.shape(keys, l);
			var dir:Int = shape < 4 ? shape : NoteForgeLanes.UP;
			var pal:Array<Int> = rgb ? colors(l) : null;
			var out:Array<Array<Int>> = [];
			var where:Array<Array<Float>> = [];
			for (a in byDir[dir]) {
				var frames:Array<SubTex> = sp.frames(a.prefix);
				if(frames.length == 0) continue;
				out.push([for(f in frames) add(sp, f, pal, mult, alpha)]);
				var o:Array<Float> = a.offsets != null && a.offsets.length > 1 ? a.offsets : [0, 0];
				var f0:SubTex = frames[0];
				where.push([
					-NoteForgeLanes.SWAG_WIDTH * 0.95 - 10 - o[0] + f0.fw / 2 * (1 - mult),
					-NoteForgeLanes.SWAG_WIDTH - 10 - o[1] + f0.fh / 2 * (1 - mult)
				]);
			}
			splash.push(out);
			splashOff.push(where);
		}
	}

	static function readText(key:String):String
	{
		var p:String = Paths.getPath(key, openfl.utils.AssetType.TEXT);
		try {
			if (sys.FileSystem.exists(p)) return sys.io.File.getContent(p);
			if (openfl.utils.Assets.exists(p)) return openfl.utils.Assets.getText(p);
		} catch (e:Dynamic) {}
		return null;
	}

	function first(sp:Sparrow, prefix:String, pal:Array<Int>, alpha:Float, ?alt:String):Int
	{
		var f:Array<SubTex> = sp.frames(prefix);
		if (f.length == 0 && alt != null) f = sp.frames(alt);
		return f.length > 0 ? add(sp, f[0], pal, 1, alpha, true) : -1;
	}

	function all(sp:Sparrow, prefix:String, pal:Array<Int>, alpha:Float):Array<Int>
		return [for (f in sp.frames(prefix)) add(sp, f, pal, 1, alpha, true)];

	function add(sp:Sparrow, f:SubTex, pal:Array<Int>, mult:Float, alpha:Float, noteScale:Bool = false):Int
	{
		var s:Float = noteScale ? scale : mult;
		var key:String = sp.id + ':' + sp.subs.indexOf(f) + ':' + (pal == null ? 'raw' : pal.join(',')) + ':' + s + ':' + alpha;
		if (cellOf.exists(key)) return cellOf.get(key);
		var id:Int = cells.length;
		cells.push(new Cell(sp, f, pal, s, alpha));
		cellOf.set(key, id);
		return id;
	}

	function pack():Void
	{
		for (c in cells) c.bake();
		var order:Array<Cell> = cells.copy();
		order.sort((a, b) -> b.h - a.h);
		var W:Int = 4096, PAD:Int = 2;
		var x:Int = PAD, y:Int = PAD, rowH:Int = 0;
		for (c in order) {
			if(x + c.w + PAD > W) {
				x = PAD;
				y += rowH + PAD;
				rowH = 0;
			}
			c.ax = x;
			c.ay = y;
			x += c.w + PAD;
			if(c.h > rowH) rowH = c.h;
		}
		var H:Int = y + rowH + PAD;
		var buf:Bytes = Bytes.alloc(W * H * 4);
		buf.fill(0, buf.length, 0);
		for(c in cells) {
			for (row in 0...c.h) buf.blit(((c.ay + row) * W + c.ax) * 4, c.px, row * c.w * 4, c.w * 4);
			c.px = null;
		}
		atlas = new BitmapData(W, H, true, 0);
		var ba:ByteArray = ByteArray.fromBytes(buf);
		ba.endian = openfl.utils.Endian.BIG_ENDIAN;
		ba.position = 0;
		atlas.setPixels(new Rectangle(0, 0, W, H), ba);
		for(c in cells) {
			rects.push(c.ax);
			rects.push(c.ay);
			rects.push(c.w);
			rects.push(c.h);
			tileW.push(c.w);
			tileH.push(c.h);
		}

		for(l in 0...holdPiece.length) {
			var id:Int = holdPiece[l];
			if(id < 0) continue;
			var c:Cell = cells[id];
			var cut:Int = c.h > 4 ? 1 : 0;
			holdPiece[l] = Std.int(rects.length / 4);
			rects.push(c.ax);
			rects.push(c.ay + cut);
			rects.push(c.w);
			rects.push(c.h - cut * 2);
			tileW.push(c.w);
			tileH.push(c.h - cut * 2);
		}
		cells = null;
		cellOf = null;
	}

	public function dispose():Void
	{
		if(atlas != null) atlas.dispose();
		atlas = null;
	}
}

private class Cell
{
	public var w:Int;
	public var h:Int;
	public var ax:Int = 0;
	public var ay:Int = 0;

	public var px:Bytes;

	var sp:Sparrow;
	var f:SubTex;
	var pal:Array<Int>;
	var s:Float;
	var alpha:Float;

	public function new(sp:Sparrow, f:SubTex, pal:Array<Int>, s:Float, alpha:Float)
	{
		this.sp = sp;
		this.f = f;
		this.pal = pal;
		this.s = s;
		this.alpha = alpha;
		w = Std.int(Math.max(1, Math.ceil(f.fw * s)));
		h = Std.int(Math.max(1, Math.ceil(f.fh * s)));
	}

	public function bake():Void
	{
		px = Bytes.alloc(w * h * 4);

		var cw:Int = f.rot ? f.h : f.w;
		var ch:Int = f.rot ? f.w : f.h;
		var N:Int = s >= 0.99 ? 1 : 3;
		var inv:Float = 1 / (N * N);
		var rr:Float = 0, rg:Float = 0, rb:Float = 0, gr:Float = 0, gg:Float = 0, gb:Float = 0, br:Float = 0, bg:Float = 0, bb:Float = 0;
		if(pal != null) {
			rr = ((pal[0] >> 16) & 0xFF) / 255;
			rg = ((pal[0] >> 8) & 0xFF) / 255;
			rb = (pal[0] & 0xFF) / 255;
			gr = ((pal[1] >> 16) & 0xFF) / 255;
			gg = ((pal[1] >> 8) & 0xFF) / 255;
			gb = (pal[1] & 0xFF) / 255;
			br = ((pal[2] >> 16) & 0xFF) / 255;
			bg = ((pal[2] >> 8) & 0xFF) / 255;
			bb = (pal[2] & 0xFF) / 255;
		}
		for (oy in 0...h) {
			for (ox in 0...w) {
				var sa:Float = 0, sr:Float = 0, sg:Float = 0, sb:Float = 0;
				for (j in 0...N) {
					var cy:Int = Math.floor((oy + (j + 0.5) / N) / s) + f.fy;
					if(cy < 0 || cy >= ch) continue;
					for (i in 0...N) {
						var cx:Int = Math.floor((ox + (i + 0.5) / N) / s) + f.fx;
						if (cx < 0 || cx >= cw) continue;

						var c:Int = f.rot ? sp.argb(f.x + f.w - 1 - cy, f.y + cx) : sp.argb(f.x + cx, f.y + cy);
						var a:Float = ((c >>> 24) & 0xFF) / 255;
						if (a <= 0) continue;
						var r:Float = ((c >> 16) & 0xFF) / 255;
						var g:Float = ((c >> 8) & 0xFF) / 255;
						var b:Float = (c & 0xFF) / 255;
						if(pal != null) {
							var nr:Float = r * rr + g * gr + b * br;
							var ng:Float = r * rg + g * gg + b * bg;
							var nb:Float = r * rb + g * gb + b * bb;
							r = nr > 1 ? 1 : nr;
							g = ng > 1 ? 1 : ng;
							b = nb > 1 ? 1 : nb;
						}
						sa += a;
						sr += r * a;
						sg += g * a;
						sb += b * a;
					}
				}
				var o:Int = (oy * w + ox) * 4;
				if (sa <= 0) {
					px.setInt32(o, 0);
					continue;
				}
				var outA:Float = sa * inv * alpha;
				px.set(o, Math.round(outA * 255));
				px.set(o + 1, Math.round(sr / sa * 255));
				px.set(o + 2, Math.round(sg / sa * 255));
				px.set(o + 3, Math.round(sb / sa * 255));
			}
		}
		sp = null;
	}
}
