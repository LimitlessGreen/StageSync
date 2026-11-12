// =====================================================================
// Effekte: VST3-Plugins (über die SuperCollider-Erweiterung „VSTPlugin“ vom IEM) als Kette je Objekt
// (zwischen Quelle und Verräumlichung) und als Hall-Plugins im Raum (parallel zum eingebauten Hall).
// Ohne die Erweiterung läuft alles andere normal weiter (~fxAvailable = false).
// Installation: tools/install_vstplugin.sh
//
// OSC:  /obj/<id>/fx  add <plugin>            /room/fx add <plugin>
//       /obj/<id>/fx  remove <fid>            (ebenso für /room/fx)
//       /obj/<id>/fx  bypass <fid> 0|1  ·  mix <fid> 0..1  ·  param <fid> <nr> 0..1  ·  editor <fid> 0|1  ·  up <fid>
//       /vst/scan
// Geladen von engine.scd.
// =====================================================================
(
~fxAvailable = \VSTPlugin.asClass.notNil;
~plugins = [];  ~fxDirty = true;  ~fxCount = 0;  ~pluginsDirty = true;
~fxMaxParams = 64;   // so viele Regler je Plugin gehen ans Pult (der Rest über das Plugin-Fenster)

~fxList = { |o| o[\fx] ? [] };
~fxFind = { |o, fid| ~fxList.(o).detect { |f| f[\fid] == fid } };
~fxFreeAll = { |o|
	~fxList.(o).do { |f| f[\ctl] !? { |c| try { c.close } }; f[\synth] !? { |x| x.free } };
	o[\fx] = nil; o[\fxGrp] !? { |g| g.free }; o[\fxGrp] = nil; ~fxDirty = true;
};
// Beschreibung für Szenen-Datei/Sicherung; mit fxDir werden die Plugin-Zustände als Dateien abgelegt
~fxData = { |o, fxDir, force = false|
	~fxList.(o).collect { |f|
		var d = (fid: f[\fid], key: f[\key], mix: f[\mix], bypass: f[\bypass]), path;
		if(fxDir.notNil) {
			path = fxDir +/+ o[\id].asString ++ "_" ++ f[\fid] ++ ".vstpreset";
			if(f[\ready] == true and: { force or: { f[\dirty] == true } or: { File.exists(path).not } }) {
				File.mkdir(fxDir); f[\ctl].writeProgram(path); f[\dirty] = false };
			d[\preset] = path;
		};
		d
	}
};
~fxState = {   // alles fürs Pult (JSON)
	var one = { |o| ~fxList.(o).collect { |f|
		(fid: f[\fid], key: f[\key], name: f[\name] ? f[\key], mix: f[\mix], bypass: f[\bypass], ready: f[\ready] == true,
			failed: f[\failed] == true, editor: f[\hasEditor] == true, nparams: (f[\names] ? []).size,
			params: (f[\names] ? []).keep(~fxMaxParams).collect { |nm, i| [nm, (f[\vals] ? [])[i] ? 0] })
	} };
	var d = (room: one.(~roomHolder));
	~objects.do { |o| if(~fxList.(o).size > 0) { d[("obj:" ++ o.id).asSymbol] = one.(o) } };
	(~ag !? { ~ag[\nodes] } ? ()).do { |a| a[\holder] !? { |hd| d[("ag:" ++ a[\id]).asSymbol] = one.(hd) } };
	d
};

if(~fxAvailable.not) {
	"VST3: Erweiterung „VSTPlugin“ nicht installiert – Effekte abgeschaltet (tools/install_vstplugin.sh)".postln;
	~fxScan = { ~pluginsDirty = true };
	~fxCmd = { "VST3 nicht verfügbar".warn };
	~fxRestore = { };
	~fxParam = { };
} {
	(~engineDir +/+ "fx_vst.scd").load;
};
)
