# NoteForge (ADR Engine)

NoteForge is the ADR Engine chart ingestion, packed-chart, cache, block-store, and note-rendering subsystem.

## Flat source layout

All Haxe modules and native compression sources live directly in this directory. Every Haxe module uses `package adr.noteforge;`.

- `NoteForge.hx` — gameplay coordinator and judgement/stat integration.
- `NoteForgeChartLoader.hx`, `NoteForgeJsonReader.hx`, `NoteForgePackedChart.hx`, `NoteForgePackedChartWriter.hx` — chart discovery, incremental JSON ingestion, packed bundles, and export.
- `NoteForgeBuilder.hx`, `NoteForgeChartMeta.hx`, `NoteForgeNoteSink.hx` — normalized chart build pipeline and editor sink.
- `NoteForgeCache.hx`, `NoteForgeCodec.hx` — disk-backed block cache and compact block encoding.
- `NoteForgeStore.hx`, `NoteForgeBlock.hx`, `NoteForgeLanes.hx` — lane-oriented block storage and time lookup.
- `NoteForgeRenderLayer.hx`, `NoteForgeNoteSkin.hx` — note rendering and skin/splash resources.
- `NoteForgeConfig.hx` — standalone JSON settings loader/writer.
- `NoteForgeNativeBridge.hx`, `NoteForgeNativeMacro.hx`, `build.xml` — native file I/O and LZMA/Zstandard support.

The redundant older Playfield/Layer pair was retired. `NoteForge.hx` is the single gameplay integration point and uses `NoteForgeRenderLayer`.

## Data flow

`chart file -> incremental reader -> builder -> cache blocks -> on-demand store -> render layer -> gameplay judgement`.

The reader still consumes JSON incrementally; gameplay does not create one Haxe `Note` object per chart note. The cache uses the new `NFORGE01` signature and `.nfcache` extension, so stale PulseNote cache files are not reused. The source chart and `.adr` packed-chart format are unchanged.

## Integration

ADR Engine integrations now reference `adr.noteforge.NoteForge` and the flattened `adr.noteforge.NoteForge*` modules. The gameplay preference is `enableNoteForge`; existing PulseNote preference keys are migrated when preferences load.

## JSON settings

NoteForge tuning is configured exclusively through `noteforge-settings.json` in Lime's application storage directory. The file is created automatically on first launch using the defaults below, then read during preference initialization. The full path is printed in the game log as `NoteForge JSON settings: ...`. Edit that JSON file and restart the game to apply changes. These controls are intentionally not exposed in the in-game Optimizations menu and are not written to the regular FlxSave preferences. The example schema is in `noteforge-settings.example.json`.

Supported fields are `charactersAndBackground`, `laneDensityCompactionPx`, `noteDrawSkip`, `noteLaneXOffset`, `noteStreaming`, `streamAheadSeconds`, `chartLoadThreads`, and `jsonStreaming`. Values are validated and clamped by the JSON loader. `noteStreaming` accepts `Auto`, `On`, or `Off`.

## Build status

This archive was structurally refactored and statically checked. A Lime/Haxe build was not run in the authoring environment because the Haxe/Lime toolchain is unavailable here. Build it from the ADR Engine root with the project's usual `lime build linux` command and report the first compiler error if one appears.
