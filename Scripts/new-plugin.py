#!/usr/bin/env python3
"""Create an SDK-only plugin target and add it to the shared Hanji catalog."""
import argparse
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]


def insert(source, marker, line):
    if source.count(marker) != 1:
        raise ValueError(f"Expected exactly one {marker.strip()} marker")
    return source.replace(marker, line + "\n" + marker)


def generate(name, identifier):
    if not re.fullmatch(r"[A-Z][A-Za-z0-9]*Plugin", name):
        raise ValueError("Use a Swift module name like ReadingTimePlugin")
    if not re.fullmatch(r"[a-z][a-z0-9-]*(?:\.[a-z][a-z0-9-]*){2,}", identifier):
        raise ValueError("Use a lowercase reverse-DNS ID like org.example.reading-time")

    sources = ROOT / "Sources"
    target = sources / name
    manifest = ROOT / "Package.swift"
    catalog = sources / "PluginCatalog/PluginCatalog.swift"
    package = manifest.read_text()
    roster = catalog.read_text()
    if target.exists() or f'"{name}"' in package or f"import {name}\n" in roster:
        raise ValueError(f"Module {name} already exists")
    for file in sources.glob("*Plugin/*.swift"):
        if re.search(r'\bstatic\s+let\s+id\s*=\s*"' + re.escape(identifier) + '"', file.read_text()):
            raise ValueError(f"ID {identifier} already used in {file.relative_to(ROOT)}")

    template = (sources / "StarterPlugin/StarterPlugin.swift").read_text()
    title = re.sub(r"(?<=[a-z0-9])(?=[A-Z])", " ", name[:-6])
    plugin = template.replace("StarterPlugin", name).replace("org.example.hanji.starter", identifier)
    plugin = plugin.replace("Jump to Top", title)
    updated_package = insert(package, "        // New plugin targets",
                             f'        .target(name: "{name}", dependencies: ["ExtensionSDK"]),')
    updated_package = insert(updated_package, "            // New plugin dependencies",
                             f'            "{name}",')
    updated_roster = insert(roster, "// New plugin imports", f"import {name}")
    updated_roster = insert(updated_roster, "            // New plugin instances", f"            {name}(),")

    # Validate both insertion points and all inputs before creating any files.
    target.mkdir()
    output = target / (name + ".swift")
    try:
        output.write_text(plugin)
        manifest.write_text(updated_package)
        catalog.write_text(updated_roster)
    except OSError:
        if manifest.read_text() != package:
            manifest.write_text(package)
        if catalog.read_text() != roster:
            catalog.write_text(roster)
        if output.exists():
            output.unlink()
        target.rmdir()
        raise
    print(f"Created {output.relative_to(ROOT)} and registered {identifier}.")
    print("Run swift run Checks PluginCatalog, then swift run hanji.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("name")
    parser.add_argument("identifier")
    args = parser.parse_args()
    try:
        generate(args.name, args.identifier)
    except (OSError, ValueError) as error:
        sys.exit(str(error))
