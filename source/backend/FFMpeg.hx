package backend;

#if desktop

import flixel.FlxG;
import haxe.io.Bytes;
import lime.graphics.Image;
import lime.math.Rectangle;
import lime.ui.Window;
import sys.FileSystem;
import sys.io.Process;

import states.PlayState;

class FFMpeg
{
	public static var instance:FFMpeg;

	public var target:String = "render_video";
	public var fileName:String = "";
	public var fileExts:String = ".mp4";

	var window:Window;
	var buffer:Rectangle;
	var image:Image;
	var bytes:Bytes;
	var process:Process;
	var outputPath:String;
	public var framesWritten:Int = 0;

	public function new() {}

	public function init():Void
	{
		if (FileSystem.exists(target))
		{
			if (!FileSystem.isDirectory(target))
			{
				FileSystem.deleteFile(target);
				FileSystem.createDirectory(target);
			}
		}
		else
		{
			FileSystem.createDirectory(target);
		}

		window = FlxG.stage.application.window;
		buffer = new Rectangle(0, 0, window.width, window.height);
	}

	public function setup(testMode:Bool = false):Void
	{
		var executable:String = #if windows "ffmpeg.exe" #else "ffmpeg" #end;

		if (!FFmpegUtil.exists())
			throw '"' + executable + '" was not found on PATH. Install FFmpeg and try again.';

		var safeSong:String = Paths.formatToSongPath(PlayState.SONG.song);
		if (safeSong == null || safeSong.length < 1)
			safeSong = "song";

		outputPath = target + '/' + safeSong;
		if (!testMode && FileSystem.exists(outputPath + fileExts))
		{
			var millis = Std.int(haxe.Timer.stamp() * 1000.0) % 1000;
			outputPath += "-" + DateTools.format(Date.now(), "%Y-%m-%d_%H-%M-%S-") + millis;
		}

		var fps:Int = Std.int(Math.max(24, Math.min(240, ClientPrefs.data.videoRenderFPS)));

		var bitrateMbps:Float = ClientPrefs.data.videoRenderBitrate;
		if (Math.isNaN(bitrateMbps)) bitrateMbps = 12.0;
		bitrateMbps = Math.max(0.01, Math.min(100.0, bitrateMbps));
		var bitrate:String = Std.string(Math.round(bitrateMbps * 100.0) / 100.0) + 'M';
		var bufferSize:String = Std.string(Math.round(bitrateMbps * 200.0) / 100.0) + 'M';

		var args:Array<String> = [
			'-y',
			'-loglevel', 'error',
			'-nostats',
			'-f', 'rawvideo',
			'-pix_fmt', 'rgba',
			'-s', window.width + 'x' + window.height,
			'-framerate', Std.string(fps),
			'-i', '-',
			'-an',
			'-c:v', 'libx264',
			'-preset', 'veryfast',
			'-b:v', bitrate,
			'-maxrate', bitrate,
			'-bufsize', bufferSize,
			'-pix_fmt', 'yuv420p',
			'-movflags', '+faststart',
			outputPath + fileExts
		];

		framesWritten = 0;
		process = new Process(executable, args);
		FlxG.autoPause = false;
	}

	public function pipeFrame():Void
	{
		// A missing capture must stop the render instead of silently dropping a frame,
		// which would make the resulting video shorter/faster than the simulated song.
		if (process == null || process.stdin == null || window == null)
			throw 'FFmpeg capture is not initialized.';

		image = window.readPixels();
		if (image == null)
			throw 'The game window did not return a frame.';

		bytes = image.getPixels(buffer);
		if (bytes == null || bytes.length <= 0)
			throw 'The captured frame was empty.';

		process.stdin.write(bytes);
		framesWritten++;
	}

	public function destroy():Void
	{
		if (process != null)
		{
			try
			{
				if (process.stdin != null)
					process.stdin.close();
				// Closing stdin sends EOF; FFmpeg finalizes the MP4 before close returns.
				process.close();
			}
			catch (e:Dynamic) {}

			process = null;
		}

		FlxG.autoPause = ClientPrefs.data.autoPause;
	}
}
#end
