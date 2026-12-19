"""Run the exact project-cache pin in a temporary Cargo package."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

pin = Path("repos/a71be8edcfd66b91eb9624f4/5385e265e6affb527d3bffe77d8fe6f24803195d")
root = Path(__file__).resolve().parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("cache", type=Path, help="Project cache root or token-cache.local.json")
parser.add_argument("--offline", action="store_true")
args = parser.parse_args()
cache = args.cache
if cache.is_file():
    cache = Path(json.loads(cache.read_text())["cache_root"])
repo = (cache / pin).resolve(strict=True)
with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    (work / "src").mkdir()
    shutil.copyfile(repo / "Cargo.lock", work / "Cargo.lock")
    manifest = ['[package]', 'name = "store-trace"', 'version = "0.1.0"',
                'edition = "2024"', '', '[dependencies]']
    for name in ("reactive_graph", "reactive_stores"):
        manifest.append(name + " = {path = " + json.dumps(str(repo / name)) + "}")
    (work / "Cargo.toml").write_text("\n".join(manifest) + "\n")
    env = os.environ.copy()
    if args.offline:
        env["CARGO_NET_OFFLINE"] = "true"
    shutil.copyfile(root / "trace.rs", work / "src/main.rs")
    subprocess.run(["cargo", "run", "--quiet"], cwd=work, env=env, check=True)
    shutil.copyfile(root / "retain.rs", work / "src/main.rs")
    result = subprocess.run(["cargo", "check", "--quiet"], cwd=work, env=env,
                            capture_output=True, text=True)
    if result.returncode == 0 or "E0505" not in result.stderr or "guard" not in result.stderr:
        raise RuntimeError("Unexpected guard lifetime result\n" + result.stderr)
    print("Rust rejected dropping the guard while its mutable borrow is still used (E0505)")
