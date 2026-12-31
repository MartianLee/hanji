#!/usr/bin/env python3
"""Generate a module in a disposable checkout and exercise its real catalog."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="hanji-plugin-") as directory:
    work = Path(directory)
    for name in ("Package.swift", "Package.resolved"):
        shutil.copy2(root / name, work / name)
    shutil.copytree(root / "Sources", work / "Sources")
    (work / "Scripts").mkdir()
    generator = "Scripts/new-plugin.py"
    shutil.copy2(root / generator, work / generator)
    command = [sys.executable, generator]
    name = "DemoJumpPlugin"
    identifier = "org.example.hanji.demo"
    subprocess.run(command + [name, identifier], cwd=work, check=True)
    paths = [work / "Package.swift", work / "Sources/PluginCatalog/PluginCatalog.swift",
             work / f"Sources/{name}/{name}.swift"]
    generated = [file.read_bytes() for file in paths]
    for args in [(name, identifier), ("OtherPlugin", identifier), ("../BadPlugin", identifier),
                 ("OtherPlugin", "bad id")]:
        result = subprocess.run(command + list(args), cwd=work, capture_output=True)
        if result.returncode == 0 or generated != [file.read_bytes() for file in paths]:
            sys.exit(f"Unsafe generator behavior for {args}")
    subprocess.run(["swift", "run", "Checks", "PluginCatalog", "StarterPlugin"], cwd=work, check=True)
