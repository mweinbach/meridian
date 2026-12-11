# Breakwater credits

## Mara

Mara uses the CC0 Vitruvian character by Sean Buckley and Olaf Delgado-Friedrichs, derived from Antonia Polygon and distributed through CharMorph. The input files came from Agile Lens’s [VitruvianGodot release](https://github.com/ibrews/VitruvianGodot/blob/8b643c3e72f39cb2f775ddeeac1612f70a9e1606/README.md). See its [credit notice](https://github.com/ibrews/VitruvianGodot/blob/8b643c3e72f39cb2f775ddeeac1612f70a9e1606/NOTICE.md) for upstream contributors and the asset license.

The derived character uses the head mesh, facial shapes, mouth, complexion maps, hand and trouser geometry, and bind skeleton. Meridian’s version has its own weights, refractive eyes, brow and lash ribbons, hair guides, earring attachments, knitted scarf, waxed canvas coat, hardware, service patch, gloves and boots. The six motion tracks in `Mara.glb` were authored for Breakwater. No upstream animation files, add-on code or shaders are included.

## Harbor and lighting

The following assets use the [Poly Haven CC0 license](https://polyhaven.com/license).

| Source | Artists | Use |
| --- | --- | --- |
| [Tucker Wreck](https://polyhaven.com/a/tucker_wreck) | Greg Zaal | Overcast HDR sky and reflections |
| [The Sky Is On Fire](https://polyhaven.com/a/the_sky_is_on_fire) | Greg Zaal | Afterglow HDR sky and reflections |
| [Coast Rocks 01](https://polyhaven.com/a/coast_rocks_01) | Rob Tuytel and Rico Cilliers | Simplified, retiled coastal rock scan |
| [Weathered Planks](https://polyhaven.com/a/weathered_planks) | Dimitrios Savva and Dario Barresi | Pier surfaces |
| [Rock 3](https://polyhaven.com/a/rock_3) | Rob Tuytel | Coastal stone surfaces |

The pier, boathouse, boat, lighthouse, causeway, winch, pump, buoys, lamp, bell, logbook and their markings were built as scene geometry and materials for this project. The environment maps supply distant sky and illumination. Meridian renders the characters, foreground structures, moving water and weather. The camera studies use the live scene, including its wind waves, wet stone, foam, spray and cascading water. The visual references supplied during development are not included in the project.

## Sound

[HarborAudio.py](Scripts/HarborAudio.py) generates the original mono 48 kHz harbor effects. Seven clips remain in the playable levels. The two older buoy and pile loops remain in the source archive and are absent from both asset manifests and packaged games. The ocean, drained sheets, buoy wash and bell strikes use the engine’s pressure, contact and material solvers. See [the contact study](../../Docs/OceanContacts.md) for the clip-free films and source measurements.
