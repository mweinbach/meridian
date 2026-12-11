"""Rebuild Mara from the local artist modules, original rig and shipped PNGs."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile


HERE = Path(__file__).resolve().parent
MARA = HERE.parents[1] / "Art/Models/Mara/Mara.control.glb"
ORIGINALS = {
    "vitruvian_head.glb": "54efb42e9f3dd7e7cf3c3e86ed5298f3ba26e341d5743245cbe2621c547c5f1f",
    "vitruvian_body.glb": "e9e002e2443672285c2d4306804addbba654c41953022865e4342b1bfad05b2a",
    "vit_face_bc.png": "7f5314694e267a7fb7270eab6159bb4a988220e13060cfabd7194df14a164a6d",
    "vit_face_n.png": "4223812ccc96211f6aa3ad61da314d2295ee459e4751081c9e35a45b0c0fd6b3",
}


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def extract_maps(reference, sources, stage):
    """Copy PNG buffer views verbatim to the filenames expected by the artist code."""
    cotton = stage / "Cotton"
    cotton.mkdir(parents=True)
    paths = [sources / "vit_face_bc.png", sources / "vit_face_n.png",
             stage / "complexion-orm.png", stage / "Sea-iris.png"]
    for channel in ("color", "normal", "orm"):
        paths.append(cotton / f"{channel}.png")
        paths.extend(stage / f"{name}-{channel}.png" for name in ("Madder", "Brass", "Hide"))
    with reference.open("rb") as stream:
        magic, version, _, size, kind = struct.unpack("<4sIII4s", stream.read(20))
        if (magic, version, kind) != (b"glTF", 2, b"JSON"):
            raise ValueError("Expected a glTF 2.0 binary reference")
        model = json.loads(stream.read(size))
        length, kind = struct.unpack("<I4s", stream.read(8))
        if kind != b"BIN\0":
            raise ValueError("Missing GLB binary chunk")
        start = stream.tell()
        images = {image["name"]: image for image in model["images"]}
        for path in paths:
            image = images[path.stem]
            view = model["bufferViews"][image["bufferView"]]
            offset, count = view.get("byteOffset", 0), view["byteLength"]
            if image["mimeType"] != "image/png" or view["buffer"] != 0 or not 0 <= offset < offset + count <= length:
                raise ValueError(f"Invalid embedded PNG view for {path.name}")
            stream.seek(start + offset)
            data = stream.read(count)
            if len(data) != count or not data.startswith(b"\x89PNG\r\n\x1a\n"):
                raise ValueError(f"Invalid PNG payload for {path.name}")
            path.write_bytes(data)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", required=True, type=Path, help="folder containing the original Vitruvian head and body GLBs")
    parser.add_argument("--output", required=True, type=Path, help="new .glb file, never overwritten")
    parser.add_argument("--reference", type=Path, default=MARA, help="Mara.control.glb containing the original PNGs")
    parser.add_argument("--check", action="store_true", help="fail if the result differs from the reference")
    args = parser.parse_args()
    if args.output.suffix.lower() != ".glb" or args.output.exists():
        parser.error("--output must name a new .glb file")

    with tempfile.TemporaryDirectory(prefix="mara-") as tmp:
        work = Path(tmp)
        sources, stage = work / "sources", work / "stage"
        sources.mkdir()
        for module in HERE.glob("*.py"):
            if module.name != "rebuild.py":
                shutil.copyfile(module, work / module.name)
        extract_maps(args.reference, sources, stage)
        for name, expected in ORIGINALS.items():
            if name.endswith(".glb"):
                shutil.copyfile(args.source / name, sources / name)
            actual = digest(sources / name)
            if actual != expected:
                raise ValueError(f"{name} SHA-256 mismatch. Expected {expected}, got {actual}")
        subprocess.run([sys.executable, "-B", "keeper.py", "-all", "-fitted"], cwd=work, check=True)
        result = stage / "Fitted.glb"
        actual, reference = digest(result), digest(args.reference)
        args.output.parent.mkdir(parents=True, exist_ok=True)
        with result.open("rb") as src, args.output.open("xb") as dest:
            shutil.copyfileobj(src, dest)
        print(f"{actual}  {args.output}")
        if actual == reference:
            print("Byte-identical to the reference.")
        else:
            print(f"Different from the reference ({reference}).")
            if args.check:
                return 1
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, struct.error, subprocess.CalledProcessError) as error:
        sys.exit(f"Cannot rebuild Mara: {error}")
