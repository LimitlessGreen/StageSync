// Headless-Test Audio-Graph (zweite, stumme Instanz auf Port 57190): renders/test_audiograph.wav
(
s = Server(\agtest, NetAddr("127.0.0.1", 57190)); Server.default = s;
s.options.numOutputBusChannels = 24; s.options.numInputBusChannels = 12;
s.options.sampleRate = 48000; s.options.blockSize = 64; s.options.memSize = 2 ** 19;
s.recHeaderFormat = "wav"; s.recSampleFormat = "float";
s.waitForBoot {
	var n = NetAddr.localAddr, doc, tree;
	"engine.scd".loadRelative; s.sync; ~engineInit.(); s.sync;
	~graphTask.reset.play(SystemClock);
	s.record("../renders/test_audiograph.wav".resolveRelative, numChannels: ~nSpk);
	~addObj.(\wellen, \src_waves, -8 @ 5, 0, [density: 0.6], 0.1);
	~addObj.(\glocke, \src_bell, 6 @ 8, 0, nil, 0.1);
	1.wait;
	// Phase A (1–4 s): nur trocken
	3.wait;
	// Phase B: wellen → Hall → diffus;  glocke → Filter → glocke (Insert) + glocke → Echo → Raumhall
	doc = "{\"len\":60,\"nodes\":[{\"id\":\"n1\",\"type\":\"verb\",\"p\":{\"t60\":3,\"mix\":1}},{\"id\":\"n2\",\"type\":\"filter\",\"p\":{\"lpf\":800,\"gain\":-6}},{\"id\":\"n3\",\"type\":\"echo\",\"p\":{}},{\"id\":\"n4\",\"type\":\"lfo\",\"p\":{\"period\":2,\"min\":0.5,\"max\":6}},{\"id\":\"n5\",\"type\":\"fxchain\",\"p\":{}}],"
	"\"links\":[{\"from\":[\"obj:wellen\",\"snd\"],\"to\":[\"n1\",\"snd\"]},{\"from\":[\"n1\",\"snd\"],\"to\":[\"out\",\"snd\"]},"
	"{\"from\":[\"obj:glocke\",\"snd\"],\"to\":[\"n2\",\"snd\"]},{\"from\":[\"n2\",\"snd\"],\"to\":[\"obj:glocke\",\"snd\"]},"
	"{\"from\":[\"obj:glocke\",\"snd\"],\"to\":[\"n5\",\"snd\"]},{\"from\":[\"n5\",\"snd\"],\"to\":[\"n3\",\"snd\"]},{\"from\":[\"n3\",\"snd\"],\"to\":[\"room\",\"snd\"]},"
	"{\"from\":[\"n4\",\"val\"],\"to\":[\"n1\",\"t60\"]}],\"ui\":{}}";
	n.sendMsg("/graph/set", doc, "t1");
	0.5.wait;
	"-- Knoten %  Verbindungen %  glocke.agIn % spat %".format(~ag[\nodes].keys.asArray.sort, ~ag[\patches].size, ~objects[\glocke][\agIn], ~objects[\glocke].spatDef).postln;
	"-- Hall-Regler (LFO): %".format(~ag[\nodes][\n1][\last]).postln;
	~objects[\glocke].src.set(\t_trig, 1);
	3.5.wait;
	"-- Hall-Regler später: %".format(~ag[\nodes][\n1][\last][\t60]).postln;
	// Szene speichern / anderes laden / zurück
	n.sendMsg("/scene/save", "test_ag"); 0.5.wait;
	n.sendMsg("/graph/set", "{\"len\":60,\"nodes\":[],\"links\":[]}", "t2"); 0.5.wait;
	"-- leer: Knoten %  Verbindungen %  glocke.agIn %".format(~ag[\nodes].size, ~ag[\patches].size, ~objects[\glocke][\agIn]).postln;
	n.sendMsg("/scene/load", "test_ag", 0.5); 2.wait;
	"-- geladen: Knoten %  Verbindungen %  glocke.agIn %".format(~ag[\nodes].keys.asArray.sort, ~ag[\patches].size, ~objects[\glocke].notNil.and { ~objects[\glocke][\agIn].notNil }).postln;
	"-- fxState-Schlüssel: %".format(~fxState.().keys).postln;
	1.wait;
	s.stopRecording; 0.5.wait;
	"CPU avg % peak %".format(s.avgCPU, s.peakCPU).postln;
	File.delete(~sceneFile.(\test_ag));
	s.quit; 0.5.wait; 0.exit;
};
)
