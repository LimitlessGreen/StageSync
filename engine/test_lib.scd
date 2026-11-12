// Headless-Test Bibliothek/Breite/Szenen-Dateien: nimmt alle Lautsprecherkanäle auf (renders/test_lib.wav)
(
s.options.numOutputBusChannels = 24;
s.options.numInputBusChannels = 12;
s.options.sampleRate = 48000;
s.options.blockSize = 64;
s.options.protocol = \tcp;
s.options.memSize = 2 ** 19;   // 512 MB: Laufzeit-Speicher je Objekt ~2 MB
s.recHeaderFormat = "wav";
s.recSampleFormat = "float";
s.waitForBoot {
	var n = NetAddr.localAddr;
	"engine.scd".loadRelative;
	s.sync;
	~engineInit.();
	s.sync;
	s.record("../renders/test_lib.wav".resolveRelative, numChannels: ~nSpk);
	1.wait;
	"-- Quellen: %".format(~lib.keys.asArray.sort).postln;
	~addObj.(\brandung, 'lib:brandung_strand', 0 @ -15, 0, nil, 1);          // 0–8 s: schmal, vorn
	4.wait;  n.sendMsg("/obj/brandung/width", 25);                            // ab 5 s: breit
	4.wait;  ~addObj.(\moewen, 'lib:moewen', -10 @ 10, 0, [density: 1.0], 1);
	         n.sendMsg("/obj/moewen/width", 12);
	         ~addObj.(\teppich, 'lib:brandung_textur', 0 @ 60, -3, [density: 0.6], 1);   // hinten
	6.wait;  ~addObj.(\pfeife, 'lib:dampfpfeife_raddampfer', 200 @ -300, 20, nil, 0.1);
	0.3.wait; n.sendMsg("/obj/pfeife/trigger");
	         n.sendMsg("/obj/brandung/lpf", 1500); n.sendMsg("/obj/brandung/rev", 2);
	         n.sendMsg("/obj/moewen/pitch", 0.8);
	8.wait;  n.sendMsg("/scene/save", "test_auto");
	0.5.wait; n.sendMsg("/scene/load", "hafen", 1);
	3.wait;  n.sendMsg("/scene/load", "test_auto", 1);
	2.wait;
	"-- nach Laden: %".format(~objects.values.collect { |o| [o.id, o.srcDef, o.width, o.lpf, o.pitch, o.smode] }).postln;
	n.sendMsg("/spk/SL/test", 1);
	1.wait;  n.sendMsg("/spk/SL/test", 0); n.sendMsg("/panic");
	s.stopRecording;
	1.wait;
	"CPU avg % peak %".format(s.avgCPU, s.peakCPU).postln;
	0.exit;
};
)
