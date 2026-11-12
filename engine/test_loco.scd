// Headless-Test Dampflok: Anfahren mit offenen Zylinderhähnen, Beschleunigen, Pfeife, Bremsen
(
s.options.numOutputBusChannels = 16; s.options.numInputBusChannels = 12;
s.options.sampleRate = 48000; s.options.blockSize = 64; s.options.protocol = \tcp; s.options.memSize = 2 ** 19;   // 512 MB: Laufzeit-Speicher je Objekt ~2 MB
s.recHeaderFormat = "wav"; s.recSampleFormat = "float";
s.waitForBoot {
	var n = NetAddr.localAddr, lc = { |k, v| n.sendMsg("/obj/lok/loco", k, v) };
	"engine.scd".loadRelative; "loco.scd".loadRelative; s.sync;
	~engineInit.(); ~locoInstall.(); ~locoLoadSamples.(); s.sync;
	~addObj.(\lok, \src_loco, -6 @ -8, 0, nil, 0.1);
	s.record("../renders/test_loco_14ch.wav".resolveRelative, bus: 0, numChannels: ~nSpk);
	1.wait;
	lc.(\cocks, 1); lc.(\reg, 0.0); 2.wait;
	lc.(\reg, 0.85); lc.(\cutoff, 0.9);           // Anfahren, volle Füllung
	8.wait; lc.(\cocks, 0);
	6.wait; lc.(\cutoff, 0.35); lc.(\reg, 0.6);    // Füllung zurück
	n.sendMsg("/obj/lok/whistle", 1); 1.5.wait; n.sendMsg("/obj/lok/whistle", 0);
	10.wait; "Tempo: % km/h".format((~objects[\lok].loco.speed * 3.6).round(0.1)).postln;
	lc.(\reg, 0); lc.(\brake, 0.35); lc.(\injector, 1);
	12.wait; "Tempo: % km/h".format((~objects[\lok].loco.speed * 3.6).round(0.1)).postln;
	lc.(\safety, 1); 3.wait;
	s.stopRecording; 1.wait; "CPU avg % peak %".format(s.avgCPU, s.peakCPU).postln; 0.exit;
};
)
