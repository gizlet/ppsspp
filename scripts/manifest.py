import json
from pathlib import Path, PurePosixPath
import shutil
import sys
import tomllib


source, output = (Path(arg) for arg in sys.argv[1:])
gizlet = tomllib.loads(source.read_text(encoding="utf-8"))
packages = gizlet["packages"]
if len(packages) != 1:
    sys.exit(f"{source}: expected one [[packages]] entry, found {len(packages)}")

manifest = {"schema": 1}
for key in ("id", "name", "names", "version", "description", "descriptions", "category", "color"):
    if key in gizlet:
        manifest[key] = gizlet[key]
manifest["runtime"] = gizlet.get("runtime", 1)
for key in ("target", "tier", "entry"):
    manifest[key] = packages[0][key]
# The SquashFS image a Gizlet OS that runs apps as their own users mounts at
# $GIZLET_ROOTFS before starting the entry. pack.py checks that it is there.
if "rootfs" in packages[0]:
    rootfs = PurePosixPath(packages[0]["rootfs"])
    if rootfs.is_absolute() or ".." in rootfs.parts or str(rootfs) == ".":
        sys.exit(f"{source}: rootfs must be a file in the package, relative to it")
    manifest["rootfs"] = str(rootfs)
if "icon" in gizlet:
    icon = source.parent / gizlet["icon"]
    manifest["icon"] = f"icon{icon.suffix}"
    shutil.copyfile(icon, output.parent / manifest["icon"])
output.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
