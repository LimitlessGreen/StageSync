// Szene „Zug“ – Vorbeifahrt hinter dem Park (Strecke quer, 60 m hinter der Bühne)
~scenes[\zug] = { |fade = 3|
	~setRoom.(\open);
	~addObj.(\lok, \src_loco, -450 @ -60, 6, nil, fade);
	SystemClock.sched(0.5, {
		var o = ~objects[\lok];
		o !? { o.loco = ~locoDefaults.(); o.loco.putAll((reg: 0.7, cutoff: 0.45, speed: 16, track: 1, trackY: -60)) };
		nil
	});
};
// Szene „Bahnhof“ – Lok steht abfahrbereit links hinter der Bühne, Sicherheitsventil bläst ab
~scenes[\bahnhof] = { |fade = 3|
	~setRoom.(\bahnhof);
	~addObj.(\lok, \src_loco, -8 @ -15, 0, nil, fade);
	SystemClock.sched(0.5, {
		var o = ~objects[\lok];
		o !? { o.loco = ~locoDefaults.(); o.loco.putAll((safety: 1, trackY: -15)) };
		nil
	});
};
