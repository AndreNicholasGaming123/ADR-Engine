package options;

class PerformanceSubState extends BaseOptionsMenu
{
	public function new()
	{
		title = 'Performance';
		rpcTitle = 'NoteForge Performance Settings';

		// Master switch: when off, gameplay uses the standard Psych note renderer.
		addOption(new Option('Enable NoteForge (Note Optimizer)',
			'Uses NoteForge for optimized note rendering, chart caching and streaming. Turn this off to completely bypass NoteForge and use the standard Psych Engine note renderer with full note arrays.',
			'enableNoteForge', BOOL));

		// The remaining NoteForge tuning values are read exclusively from noteforge-settings.json.

		addOption(new Option('Show Note Statistics',
			'Shows rendered/skipped note counts, cache timing and streaming status at the bottom of gameplay. Memory usage is shown separately at the bottom edge of the FPS overlay.',
			'showNoteStats', BOOL));

		// Popup controls ported from legacy ADR. The master toggle is positive and on by default.
		addOption(new Option('Enable Score Pop-Ups',
			'When enabled, rating images, combo labels and combo-number images can appear according to their individual toggles. Disabling this hides all popup graphics without changing judgement, score, accuracy or health.',
			'enablePopUpScore', BOOL));
		addOption(new Option('Show Rating Pop-Up',
			'Creates the rating sprite after a successful hit.', 'showRatingPopup', BOOL));
		addOption(new Option('Show Combo Number Pop-Up',
			'Creates the individual combo digits after a successful hit.', 'showNumPopup', BOOL));
		addOption(new Option('Show Combo Label Pop-Up',
			'Creates the combo label sprite after a successful hit.', 'showComboPopup', BOOL));
		addOption(new Option('Periodic Garbage Collection',
			'On C++ builds, requests a garbage-collection pass every five seconds. This may replace irregular collections with predictable pauses, but it is not guaranteed to improve performance.',
			'disableGCLag', BOOL));

		// Legacy ADR script callback suppression. These options affect script hooks,
		// not built-in game logic. They can break mods that rely on those hooks.
		addOption(new Option('Disable Lua Scripts',
			'Completely skips Lua script callbacks. Built-in game logic remains active.', 'disableLuaScripts', BOOL));
		addOption(new Option('Disable HScript Scripts',
			'Completely skips HScript callbacks. Built-in game logic remains active.', 'disableHScriptScripts', BOOL));
		addOption(new Option('Disable Lua/HScript Calls',
			'Skips all Lua and HScript callbacks. Script-driven mod features will not run.', 'disableLuaHScriptCalls', BOOL));
		addOption(new Option('Disable Stage Script Calls',
			'Skips callbacks for scripts loaded from stage script paths. Other script callbacks remain enabled.', 'disableLuaHScriptStageCalls', BOOL));
		addOption(new Option('Disable Event Script Calls',
			'Skips callbacks for custom-event scripts and chart-event callback names. Built-in event handling continues.', 'disableLuaHScriptEventCalls', BOOL));
		addOption(new Option('Disable onUpdate Callbacks',
			'Skips onUpdate and onUpdatePost callbacks in scripts.', 'disableScriptUpdateEvents', BOOL));
		addOption(new Option('Disable Beat/Step Callbacks',
			'Skips countdown tick, step, beat and section callbacks in scripts. Engine timing and character dances continue.', 'disableBeatStepCallbacks', BOOL));
		addOption(new Option('Disable Note Hit Callbacks',
			'Skips goodNoteHit and opponentNoteHit script callbacks. Note judgement and score still work.', 'disableNoteHitEvents', BOOL));
		addOption(new Option('Disable Note Miss Callbacks',
			'Skips noteMiss and noteMissPress script callbacks. Miss judgement and health loss still work.', 'disableNoteMissEvents', BOOL));
		addOption(new Option('Disable Note Spawn Callbacks',
			'Skips onSpawnNote callbacks. Notes still spawn and remain judgeable.', 'disableNoteSpawnEvents', BOOL));
		addOption(new Option('Disable Chart Event Callbacks',
			'Skips eventEarlyTrigger, onEventPushed and onEvent script callbacks. Built-in chart events continue.', 'disableChartEventCallbacks', BOOL));
		addOption(new Option('Disable Input Callbacks',
			'Skips key press/release and ghost-tap callbacks. Keyboard input and note judgement continue.', 'disableInputCallbacks', BOOL));
		addOption(new Option('Disable Lifecycle Callbacks',
			'Skips script callbacks for countdown/song start, pause/resume, game over and song end.', 'disableLifecycleCallbacks', BOOL));
		addOption(new Option('Disable Camera Callbacks',
			'Skips onMoveCamera callbacks. Built-in camera movement continues.', 'disableCameraCallbacks', BOOL));
		addOption(new Option('Disable Dialogue Callbacks',
			'Skips dialogue next/skip callbacks in scripts. Dialogue itself remains available.', 'disableDialogueCallbacks', BOOL));
		addOption(new Option('Disable Score Callbacks',
			'Skips score and rating callbacks in scripts. Built-in score and accuracy calculations continue.', 'disableScoreCallbacks', BOOL));
		addOption(new Option('Disable Custom Substate Callbacks',
			'Skips callbacks when custom substates are created, updated or destroyed. Custom substates still run.', 'disableCustomSubstateCallbacks', BOOL));
		addOption(new Option('Disable Per-Frame Script Variable Sync',
			'Stops synchronizing high-frequency gameplay variables to scripts every frame. Scripts that read these values may behave differently.', 'disableScriptVariableSync', BOOL));

		super();
	}
}
