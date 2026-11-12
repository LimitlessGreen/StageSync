// Baut die Klangdefinitionen der Probe als .scsyndef (nur Standard-UGens, damit sie auch in SuperSonic laufen).
// Aufruf: QT_QPA_PLATFORM=offscreen sclang probe/defs/build.scd
(
var dir = thisProcess.nowExecutingPath.dirname;
var revBus = 16;
SynthDef(\pr_loop, { |buf, amp = 0, pan = 0, lpf = 20000, rev = 0, gate = 1|
	var env = EnvGen.kr(Env.asr(2, 1, 2), gate, doneAction: 2);
	var sig = PlayBuf.ar(1, buf, BufRateScale.kr(buf), loop: 1);
	sig = LPF.ar(sig, lpf.lag(0.3)) * env * amp.lag(0.3);
	Out.ar(0, Pan2.ar(sig, pan.lag(0.3)));
	Out.ar(revBus, sig * rev.lag(0.3));
}).writeDefFile(dir);
SynthDef(\pr_shot, { |buf, amp = 0, pan = 0, lpf = 20000, rev = 0, rate = 1|
	var sig = PlayBuf.ar(1, buf, BufRateScale.kr(buf) * rate, doneAction: 2);
	sig = LPF.ar(sig, lpf) * amp;
	Out.ar(0, Pan2.ar(sig, pan));
	Out.ar(revBus, sig * rev);
}).writeDefFile(dir);
SynthDef(\pr_room, { |mix = 0.5, size = 0.8, damp = 0.4|
	var in = In.ar(revBus, 1);
	var wet = FreeVerb2.ar(in, DelayN.ar(in, 0.03, 0.017), 1, size, damp);
	Out.ar(0, wet * mix.lag(0.3));
}).writeDefFile(dir);
"defs ok".postln;
0.exit;
)
