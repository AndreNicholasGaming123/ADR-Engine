package options;

class ADRPerformanceSubState extends BaseOptionsMenu
{
	public function new()
	{
		title = 'Performance';
		rpcTitle = 'ADR Performance Settings';

		// NoteForge tuning is configured in the external noteforge-settings.json file.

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
