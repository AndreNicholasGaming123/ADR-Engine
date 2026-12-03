package adr.noteoptimiser;

// Compatibility bridge: PlayState and Song still use the old ADR package/API.
// The implementation is the new merged module in package notefixer.

#if cpp
import notefixer.NoteFixer;

typedef NoteOptimiser = notefixer.NoteFixer;

typedef AdrChart = notefixer.AdrChart;
#end
