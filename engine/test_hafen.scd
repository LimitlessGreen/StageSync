// Headless-Test: bootet Server, lädt Engine, spielt Ablauf per OSC, nimmt 14 Kanäle auf
(
s.options.numOutputBusChannels = 14;
s.options.numInputBusChannels = 12;
s.options.sampleRate = 48000;
s.options.blockSize = 64;
s.options.protocol = \tcp;   // UDP verlor beim Laden SynthDefs (WSL) – TCP ist zuverlässig
s.options.memSize = 2 ** 17;
s.recHeaderFormat = "wav";
s.recSampleFormat = "float";
s.waitForBoot {
	var n = NetAddr.localAddr;
	"engine.scd".loadRelative;
	s.sync;
	~engineInit.();
	s.sync;
	s.record("../renders/test_hafen_14ch.wav".resolveRelative, numChannels: 14);
	1.wait;
	n.sendMsg("/room/preset", "open");
	n.sendMsg("/scene/load", "hafen", 2);
	n.sendMsg("/mic/1/on", -1);
	n.sendMsg("/mic/1/pos", -8, -3);
	4.wait;  n.sendMsg("/obj/glocke/trigger");
	3.wait;  n.sendMsg("/obj/horn/trigger");
	3.wait;  n.sendMsg("/mic/1/move", 8, -4, 8);                 // Darsteller geht über die Bühne
	         n.sendMsg("/obj/dampfer/move", 20, -35, 18);        // Dampfer läuft ein
	         n.sendMsg("/obj/dampfer/density", 0.8);
	10.wait; n.sendMsg("/obj/moewen1/density", 1.0);
	8.wait;  n.sendMsg("/obj/dampfer/trigger");
	         n.sendMsg("/obj/glocke/trigger");
	3.wait;  n.sendMsg("/room/preset", "salon");                  // Wechsel in den Salon
	         n.sendMsg("/obj/wellenL/gain", -18, 3); n.sendMsg("/obj/wellenR/gain", -18, 3);
	         n.sendMsg("/obj/moewen1/gain", -30, 3); n.sendMsg("/obj/moewen2/gain", -30, 3);
	8.wait;
	n.sendMsg("/status");
	s.stopRecording;
	1.wait;
	"CPU avg % peak %".format(s.avgCPU, s.peakCPU).postln;
	0.exit;
};
)
