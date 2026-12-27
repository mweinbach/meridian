# Interchange reference files

`smile.fbx` is a hand-authored ASCII fixture in metre units. One sparse
shape moves the second point of a triangle by two metres, with a 25% rest
weight and a linear 0…100% take over one second. A second take begins at one
second and reverses the motion in half the time. The two ancestor
translations give an independent world-space reference.

The test target reads these unmodified binary files as Base64 so the fixtures survive text-only patch transport.

* [Maya FBX 7.5 with the wiggle take](https://github.com/ufbx/ufbx/blob/v0.23.1/data/maya_game_sausage_7500_binary_wiggle.fbx) from ufbx v0.23.1. Git blob 82712549b422a6b15e2506680db51e6a85bcad25. Copyright © 2020 Samuli Raivio, under the [ufbx MIT license](../../../Sources/CUFBX/LICENSE). The expected frame-10 vertex comes from [the separate OBJ reference](https://github.com/ufbx/ufbx/blob/v0.23.1/data/maya_game_sausage_wiggle_10.obj).
* [cloth.abc](https://github.com/windoliver/deepbuild/blob/84bb8e7709ad21171581bc51c2b444eb8e8a7005/packages/jobs/asset-tools/fixtures/convert/cloth.abc) from DeepBuild. Git blob 4016d51c2adbf5d43488fd02ce05eb5767cc39ab. Copyright © 2026 The DeepBuild authors, under [Apache 2.0](LICENSE-Apache-2.0.txt). Independent Ogawa writer, nested cloth mesh with UVs, plus curves and points for testing omission diagnostics.

The ASCII axis test in GeometryInterchangeTests uses a handwritten FBX triangle. The other tests write fresh files through the same exports used by the application.
