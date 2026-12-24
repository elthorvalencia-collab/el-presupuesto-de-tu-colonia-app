#!/usr/bin/env python3
"""Decodifica iconos/APK guardados como texto base64 en el repo.
El conector de subida solo acepta texto UTF-8; GitHub Actions restaura
los binarios antes de publicar Pages/Release. © 2026 Héctor Valencia.
"""
import base64, hashlib, json, pathlib, sys
root = pathlib.Path(__file__).resolve().parent.parent
site = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else root / "_site"
site.mkdir(parents=True, exist_ok=True)
manifest = {}
for part in sorted(root.glob("assets*.b64.json")):
    manifest.update(json.loads(part.read_text(encoding="utf-8")))
    print("parte", part.name)
for rel, encoded in manifest.items():
    target = site / rel
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(base64.b64decode(encoded))
    print("asset", rel, target.stat().st_size)
apk_parts = [root / "apk.b64"] + sorted(root.glob("apk-*.b64"))
apk_parts = [p for p in apk_parts if p.exists()]
APK_SHA256 = "34706b094f1391fb0dc898d4be70f6be7acc3b2a3dc9b0dcc287e971bb98c5ae"
if apk_parts:
    encoded = "".join(p.read_text(encoding="utf-8").strip() for p in apk_parts)
    data = base64.b64decode(encoded)
    assert hashlib.sha256(data).hexdigest() == APK_SHA256, "SHA-256 del APK no coincide"
    apk = root / "el-presupuesto-de-tu-colonia.apk"
    apk.write_bytes(data)
    print("apk", apk.stat().st_size, "sha256 ok")
