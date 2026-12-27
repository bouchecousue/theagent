#!/bin/sh
# Maintenance only. The application never runs this script.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
exec python3 - "$root" "$@" <<'PY'
import argparse
import csv
import datetime
import hashlib
import io
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
parser = argparse.ArgumentParser(
    prog="script/update_ieee_oui.sh",
    description="Regenerate the offline IEEE MAC prefix table from the three public CSV files.",
)
parser.add_argument("--from-dir", type=Path, help="read oui.csv, mam.csv and oui36.csv locally")
parser.add_argument("--output", type=Path, default=root / "Resources/IEEEOUI.tsv")
args = parser.parse_args(sys.argv[2:])

# Reject short responses, including plausible CSV fragments and error pages.
registries = [
    ("MA-L", 24, "oui/oui.csv", 35000),
    ("MA-M", 28, "oui28/mam.csv", 5000),
    ("MA-S", 36, "oui36/oui36.csv", 6000),
]
header = [
    "# IEEE Registration Authority public MAC assignment snapshot",
    "# format: prefix-length<TAB>hex-prefix<TAB>organization",
    "# snapshot-date: " + datetime.datetime.now(datetime.timezone.utc).date().isoformat(),
]
rows = {}


def load_registry(registry, bits, path, minimum):
    url = "https://standards-oui.ieee.org/" + path
    if args.from_dir:
        raw = (args.from_dir / Path(path).name).read_bytes()
    else:
        raw = subprocess.check_output([
            "curl", "--fail", "--silent", "--show-error", "--proto", "=https",
            "--connect-timeout", "15", "--max-time", "120", url,
        ])
    reader = csv.reader(io.StringIO(raw.decode("utf-8-sig"), newline=""), strict=True)
    if next(reader, None) != ["Registry", "Assignment", "Organization Name", "Organization Address"]:
        raise ValueError(f"{registry}: unexpected CSV header")
    entries = {}
    for fields in reader:
        if len(fields) != 4 or fields[0] != registry:
            raise ValueError(f"{registry}: invalid row at line {reader.line_num}")
        prefix = fields[1].strip().upper()
        name = " ".join(fields[2].split())
        if not re.fullmatch(r"[0-9A-F]{%d}" % (bits // 4), prefix) or not name or "\0" in name:
            raise ValueError(f"{registry}: invalid assignment at line {reader.line_num}")
        # A few historical prefixes (e.g. 080030) have multiple assignees.
        entries.setdefault(prefix, set()).add(name)
    if len(entries) < minimum:
        raise ValueError(f"{registry}: only {len(entries)} prefixes, expected at least {minimum}")
    header.append(f"# source {registry}: {url} sha256={hashlib.sha256(raw).hexdigest()}")
    rows[bits] = entries
    print(f"{registry}: {len(entries)} prefixes", file=sys.stderr)


def write_table(output):
    output.parent.mkdir(parents=True, exist_ok=True)
    tmp = tempfile.NamedTemporaryFile(dir=output.parent, delete=False, mode="w", encoding="utf-8")
    try:
        with tmp as f:
            for line in header:
                print(line, file=f)
            print("# generated-by: script/update_ieee_oui.sh", file=f)
            for bits in sorted(rows, reverse=True):
                for prefix, names in sorted(rows[bits].items()):
                    print(bits, prefix, " / ".join(sorted(names)), sep="\t", file=f)
        os.chmod(tmp.name, 0o644)
        os.replace(tmp.name, output)
    finally:
        Path(tmp.name).unlink(missing_ok=True)


try:
    for registry in registries:
        load_registry(*registry)
    write_table(args.output)
    print(f"{sum(map(len, rows.values()))} prefixes written to {args.output}")
except (OSError, ValueError, csv.Error, subprocess.CalledProcessError) as error:
    sys.exit(f"IEEE OUI update failed: {error}")
PY
