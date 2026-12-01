package adr.noteoptimiser.chart;

// the chart editor reads charts through this instead of making a million little arrays
interface NoteSink
{
	// raw lane, like note[1] in the json before any converting
	function note(sec:Int, time:Float, lane:Int, len:Float, type:Dynamic):Void;
	// anything weird (events in sectionNotes, extra fields), the whole note as is
	function odd(sec:Int, data:Array<Dynamic>):Void;
}
