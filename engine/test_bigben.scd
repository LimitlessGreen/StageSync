// Headless-Test Big Ben (trocken, mono, ohne Verräumlichung): Glockenprobe, Dreiviertel, volle Stunde 3 Uhr,
// gedämpfter Schlag, Abdämpfen.   BB_MODE=sampler|hybrid|synth  BB_OUT=name
// jackd -d dummy -r 48000 -p 256 &   dann   sclang engine/test_bigben.scd   → renders/test_bigben.wav
(
s = Server(\bbtest, NetAddr("127.0.0.1", 57191)); Server.default = s;
s.options.numOutputBusChannels = 2; s.options.sampleRate = 48000; s.options.protocol = \tcp;
s.recHeaderFormat = "wav"; s.recSampleFormat = "float";
s.waitForBoot {
	var o;
	"bigben.scd".loadRelative; s.sync;
	~objects = (); ~objCmd = { |id, cmd, a| "kein Big Ben: %".format(cmd).postln };
	~bigbenInstall.();
	~bbLoadSamples.(); s.sync;
	o = (id: \bb, bus: 0, srcDef: \src_bigben, src: Synth(\src_bigben, [\out, 0])); ~objects[\bb] = o;
	s.record(("../renders/" ++ ("BB_OUT".getenv ? "test_bigben") ++ ".wav").resolveRelative, bus: 0, numChannels: 1);
	0.5.wait;
	~objCmd.(\bb, "bigben", [\mode, "BB_MODE".getenv ? "sampler"]);
	~objCmd.(\bb, "bigben", [\play, \probe]); 22.wait;
	~objCmd.(\bb, "bigben", [\play, \dreiviertel]); 18.wait;
	~objCmd.(\bb, "bigben", [\play, \voll, 3]); 44.wait;
	~objCmd.(\bb, "bigben", [\damp]); 3.wait;
	~objCmd.(\bb, "bigben", [\muffle, 1]); ~objCmd.(\bb, "bigben", [\play, \einzel]); 8.wait;
	s.stopRecording; 1.wait; "CPU avg % peak %".format(s.avgCPU, s.peakCPU).postln; 0.exit;
};
)
