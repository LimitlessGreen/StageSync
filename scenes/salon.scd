// Szene „Salon“ – Dampfer-Salon unter Deck, See gedämpft von draußen
~scenes[\salon] = { |fade = 3|
	~setRoom.(\salon);
	~addObj.(\maschineUnten, \src_engine, 0 @ 30, -10, [density: 0.4], fade);
	~addObj.(\seeL, \src_waves, -40 @ 0, -16, [density: 0.3], fade);
	~addObj.(\seeR, \src_waves, 40 @ 0, -16, [density: 0.3], fade);
	~addObj.(\glocke, \src_bell, 15 @ -50, -8, nil, fade);
};
