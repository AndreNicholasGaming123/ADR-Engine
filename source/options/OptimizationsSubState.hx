package options;

import backend.ClientPrefs;

class OptimizationsSubState extends BaseOptionsMenu
{
	private var presetOption:Option = null;
	private var applyingPreset:Bool = false;

	override public function addOption(option:Option):Option
	{
		var result:Option = super.addOption(option);
		if(presetOption != null && option != presetOption)
		{
			var previousChange:Void->Void = option.onChange;
			option.onChange = function():Void
			{
				if(previousChange != null) previousChange();
				markPresetCustom();
			};
		}
		return result;
	}

	private function markPresetCustom():Void
	{
		if(applyingPreset || presetOption == null) return;
		presetOption.setValue('Custom');
		presetOption.curOption = presetOption.options.indexOf('Custom');
		refreshOptionValues();
	}

	private function applyPerformancePreset(name:String):Void
	{
		if(name == 'Custom') return;
		applyingPreset = true;
		var data = ClientPrefs.data;
		switch(name)
		{
			case 'Default':
				data.noteStackMerge = 0;
				data.noteDrawSkip = 0;
				data.noteStreamMode = 'Off';
				data.noteStreamAhead = 8;
				data.noteLoadThreads = 0;
			case 'Maximum Performance':
				data.noteStackMerge = 2.5;
				data.noteDrawSkip = 2;
				data.noteStreamMode = 'On';
				data.noteStreamAhead = 16;
				data.noteLoadThreads = 0;
			default: // Optimized
				data.noteStackMerge = 1;
				data.noteDrawSkip = 1;
				data.noteStreamMode = 'Auto';
				data.noteStreamAhead = 8;
				data.noteLoadThreads = 0;
		}
		applyingPreset = false;
		refreshOptionValues();
	}

	public function new()
	{
		title = 'Optimizations';
		rpcTitle = 'ADR Optimizations';

		// A profile only changes controls that exist in this NoteOptimiser build.
		presetOption = new Option('Performance Preset',
			'Choose Default, Optimized, or Maximum Performance settings for NoteOptimiser. Manual edits to individual settings switch this to Custom.',
			'noteOptimiserPreset', STRING, ['Default', 'Optimized', 'Maximum Performance', 'Custom']);
		presetOption.onChange = function():Void applyPerformancePreset(Std.string(presetOption.getValue()));
		addOption(presetOption);

		// NoteOptimiser / chart cache controls.
		addOption(new Option('Characters & Background',
			'Hides the stage and characters during gameplay. Note judgement and game logic continue normally.',
			'charsAndBG', BOOL));

		var merge:Option = new Option('Note Stack Merge',
			'Merges nearby notes in the same lane while drawing. Higher values can reduce draw work on dense charts; 0 disables merging.',
			'noteStackMerge', FLOAT);
		merge.displayFormat = '%vpx';
		merge.scrollSpeed = 5;
		merge.minValue = 0;
		merge.maxValue = 10;
		merge.changeValue = 0.01;
		merge.decimals = 2;
		addOption(merge);

		var skip:Option = new Option('Note Draw Skip',
			'Skips drawing notes that are too close together on screen. 0 draws every note.',
			'noteDrawSkip', FLOAT);
		skip.displayFormat = '%vpx';
		skip.scrollSpeed = 2;
		skip.minValue = 0;
		skip.maxValue = 4;
		skip.changeValue = 0.25;
		skip.decimals = 2;
		addOption(skip);

		var laneOffset:Option = new Option('Note Lane X Offset',
			'Fine-adjust NoteOptimiser lanes horizontally to line up with the animated StrumNote receptors. 0 uses Psych Engine 1.0 positions exactly.',
			'noteOptimiserXOffset', FLOAT);
		laneOffset.displayFormat = '%vpx';
		laneOffset.minValue = -16;
		laneOffset.maxValue = 16;
		laneOffset.changeValue = 0.5;
		laneOffset.decimals = 1;
		addOption(laneOffset);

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

		addOption(new Option('Run Split Charts / JSON Streaming',
			'Loads numbered JSON chart parts as one logical chart, then lets NoteOptimiser cache and stream the resulting note blocks. The files must follow the supported split-chart naming convention.',
			'runSplitCharts', BOOL));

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
