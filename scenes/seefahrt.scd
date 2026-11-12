// Szene „Seefahrt“ – an Deck eines Raddampfers auf offener See
~scenes[\seefahrt] = { |fade = 3|
	~setRoom.(\open);
	~addObj.(\wellenBug, \src_waves, 0 @ -20, 2, [density: 0.8], fade);
	~addObj.(\wellenBB, \src_waves, -30 @ 10, -1, [density: 0.6], fade);
	~addObj.(\wellenSB, \src_waves, 30 @ 10, -1, [density: 0.6], fade);
	~addObj.(\maschine, \src_engine, 0 @ 8, -4, [density: 0.6], fade);
	~addObj.(\moewe, \src_gulls, 10 @ -60, -6, [density: 0.1], fade);
	~addObj.(\pfeife, \src_whistle, 0 @ -6, 4, nil, fade);
	~addObj.(\glasen, \src_bell, -6 @ -4, 0, nil, fade);
};
