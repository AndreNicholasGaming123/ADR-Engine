package options;

class VideoRenderingSubState extends BaseOptionsMenu
{
	public function new()
	{
		title = 'Video Rendering';
		rpcTitle = 'ADR Video Rendering';

		#if desktop
		addOption(new Option('Game Renderer',
			'Records a silent MP4 at 1x playback speed. Heavy sections render more slowly in real time so every frame is preserved. Desktop only; FFmpeg must be installed and available on PATH.',
			'gameRenderer', BOOL));

		var fps:Option = new Option('Record FPS',
			'Frame rate of the final video. Higher values take more processing power and produce more frames.',
			'videoRenderFPS', INT);
		fps.minValue = 24;
		fps.maxValue = 240;
		fps.changeValue = 1;
		fps.scrollSpeed = 30;
		fps.decimals = 0;
		fps.displayFormat = '%v FPS';
		addOption(fps);

		var bitrate:Option = new Option('Video Bitrate',
			'Target video bitrate from 0.01 to 100 Mbps. Higher values generally produce larger, clearer videos.',
			'videoRenderBitrate', FLOAT);
		bitrate.minValue = 0.01;
		bitrate.maxValue = 100.0;
		bitrate.changeValue = 0.01;
		bitrate.scrollSpeed = 5.0;
		bitrate.decimals = 2;
		bitrate.displayFormat = '%v Mbps';
		addOption(bitrate);
		#end

		super();
	}
}
