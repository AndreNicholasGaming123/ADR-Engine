package options;

class ADRPerformanceSubState extends BaseOptionsMenu
{
	public function new()
	{
		title = 'ADR Performance';
		rpcTitle = 'ADR Performance Settings';

		var option:Option = new Option('Characters & Background',
			'Hides the stage and characters during gameplay. The game logic and note judgement continue normally.',
			'charsAndBG', BOOL);
		addOption(option);

		var option:Option = new Option('Note Stack Merge',
			'Merges nearby notes in the same lane when drawing. Higher values reduce draw work on dense charts; 0 disables merging.',
			'noteStackMerge', FLOAT);
		option.displayFormat = '%vpx';
		option.scrollSpeed = 5;
		option.minValue = 0;
		option.maxValue = 10;
		option.changeValue = 0.01;
		option.decimals = 2;
		addOption(option);

		var option:Option = new Option('Note Draw Skip',
			'Skips drawing notes that are too close together on screen. 0 draws every note.',
			'noteDrawSkip', FLOAT);
		option.displayFormat = '%vpx';
		option.scrollSpeed = 2;
		option.minValue = 0;
		option.maxValue = 4;
		option.changeValue = 0.25;
		option.decimals = 2;
		addOption(option);

		addOption(new Option('Note Streaming',
			'Loads distant chart blocks in the background. Auto enables streaming for multi-block charts.',
			'noteStreamMode', STRING, ['Auto', 'On', 'Off']));

		var ahead:Option = new Option('Stream Ahead',
			'How many seconds of notes to keep ready ahead of playback.',
			'noteStreamAhead', INT);
		ahead.minValue = 3;
		ahead.maxValue = 30;
		ahead.displayFormat = '%vs';
		addOption(ahead);

		var threads:Option = new Option('Chart Load Threads',
			'Worker threads used to build the note cache. 0 chooses a value from the available CPU count.',
			'noteLoadThreads', INT);
		threads.minValue = 0;
		threads.maxValue = 16;
		addOption(threads);

		addOption(new Option('Split Chart Files',
			'Loads numbered chart parts as a single layered chart when the chart folder uses split files.',
			'runSplitCharts', BOOL));

		addOption(new Option('Show Note Statistics',
			'Shows chart totals, rendered/skipped notes, cache time and streaming status during gameplay.',
			'showNoteStats', BOOL));

		addOption(new Option('Gameplay Info Display',
			'Shows notes-per-second in the FPS overlay. This is informational only.',
			'infoDisplay', STRING, ['Off', 'NPS']));

		addOption(new Option('Disable Score Pop-Ups',
			'Skips rating/combo popup sprites while preserving judgement, score, accuracy and health calculations.',
			'disablePopUpScore', BOOL));

		addOption(new Option('Periodic Garbage Collection',
			'On C++ builds, requests a garbage-collection pass every five seconds. This can replace irregular collections with periodic pauses; it is not guaranteed to improve performance.',
			'disableGCLag', BOOL));

		super();
	}
}
