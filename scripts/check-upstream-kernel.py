#!/usr/bin/env python3
"""Check kernel.org releases.json against kernel/VERSION for newer upstream Linux releases.

Prints JSON describing:
  - current_tag / current_series / current_pkgver
  - series_update: newer tag within KERNEL_SERIES (e.g. v7.4-rc7 -> v7.4 or v7.4.1 -> v7.4.2)
  - major_update: newer major mainline/stable series (e.g. 7.5)
"""

from __future__ import annotations

import json
import re
import sys
import urllib.request
from pathlib import Path

RELEASES_URL = "https://www.kernel.org/releases.json"


def parse_version_file(path: Path) -> dict[str, str]:
    out: dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        out[k.strip()] = v.strip().strip('"').strip("'")
    return out


def parse_kernel_ver(ver: str) -> tuple[int, int, int, int, int]:
    """Return sortable tuple (major, minor, patch, is_final, rc_num)."""
    v = ver.lstrip("v")
    m = re.match(r"^(\d+)\.(\d+)(?:\.(\d+))?(?:-rc(\d+))?$", v)
    if not m:
        return (0, 0, 0, 0, 0)
    major = int(m.group(1))
    minor = int(m.group(2))
    patch = int(m.group(3) or 0)
    rc = m.group(4)
    if rc is not None:
        return (major, minor, patch, 0, int(rc))
    return (major, minor, patch, 1, 0)


def to_arch_pkgver(tag: str) -> str:
    """Convert git tag (v7.4-rc7, v7.4, v7.4.1) to Arch pkgver without '+' or '-'."""
    v = tag.lstrip("v")
    m = re.match(r"^(\d+)\.(\d+)-rc(\d+)$", v)
    if m:
        return f"{m.group(1)}.{m.group(2)}rc{m.group(3)}"
    m = re.match(r"^(\d+)\.(\d+)$", v)
    if m:
        return f"{m.group(1)}.{m.group(2)}.0"
    return v.replace("-", ".")


def main() -> int:
    repo_root = Path(__file__).resolve().parent.parent
    ver_file = Path(sys.argv[1]) if len(sys.argv) > 1 else repo_root / "kernel" / "VERSION"
    cfg = parse_version_file(ver_file)

    cur_tag = cfg["KERNEL_TAG"]
    cur_series = cfg["KERNEL_SERIES"]
    cur_tuple = parse_kernel_ver(cur_tag)

    req = urllib.request.Request(RELEASES_URL, headers={"User-Agent": "tw220-kernel-checker/1.0"})
    with urllib.request.urlopen(req, timeout=20) as resp:
        data = json.loads(resp.read().decode("utf-8"))

    series_candidates: list[tuple[tuple[int, int, int, int, int], str]] = []
    major_candidates: list[tuple[tuple[int, int, int, int, int], str]] = []

    for rel in data.get("releases", []):
        if rel.get("moniker") not in {"mainline", "stable"}:
            continue
        ver = rel.get("version", "")
        parsed = parse_kernel_ver(ver)
        if parsed == (0, 0, 0, 0, 0):
            continue
        tag = f"v{ver}"
        rel_series = f"{parsed[0]}.{parsed[1]}"
        if rel_series == cur_series and parsed > cur_tuple:
            series_candidates.append((parsed, tag))
        elif (parsed[0], parsed[1]) > (cur_tuple[0], cur_tuple[1]):
            major_candidates.append((parsed, tag))

    series_candidates.sort()
    major_candidates.sort()

    series_tag = series_candidates[-1][1] if series_candidates else ""
    major_tag = major_candidates[-1][1] if major_candidates else ""

    result = {
        "current_tag": cur_tag,
        "current_series": cur_series,
        "current_pkgver": cfg.get("KERNEL_PKGVER", to_arch_pkgver(cur_tag)),
        "series_update_tag": series_tag,
        "series_update_pkgver": to_arch_pkgver(series_tag) if series_tag else "",
        "major_update_tag": major_tag,
        "major_update_pkgver": to_arch_pkgver(major_tag) if major_tag else "",
    }
    print(json.dumps(result, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
