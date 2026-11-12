// Szene „Hafen“ (Suez/Bombay, ~1872) – Positionen in Meter, siehe engine.scd
~scenes[\hafen] = { |fade = 3|
	~addObj.(\wellenL, \src_waves, -25 @ -12, 0, nil, fade);
	~addObj.(\wellenR, \src_waves, 25 @ -8, -2, [density: 0.7], fade);
	~addObj.(\wellenHinten, \src_waves, 5 @ 75, -8, [density: 0.2], fade);
	~addObj.(\moewen1, \src_gulls, -15 @ -30, 0, [density: 0.35], fade);
	~addObj.(\moewen2, \src_gulls, 22 @ 15, -4, [density: 0.2], fade);
	~addObj.(\glocke, \src_bell, -20 @ -40, 6, nil, fade);
	~addObj.(\dampfer, \src_engine, 80 @ -250, 14, [density: 0.4], fade);
	~addObj.(\horn, \src_whistle, -400 @ -700, 34, nil, fade);
};
