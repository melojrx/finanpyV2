"""Audit PyPI dependencies while Pillow uses its unpublished upstream fix."""

import importlib.metadata
import json
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

PILLOW_URL = (
    "https://codeload.github.com/python-pillow/Pillow/tar.gz/"
    "f1d7ae17507a9131ee5f7599dd045a6ef4d40e08"
)
PILLOW_SHA256 = "df52016021bf423b62e56a09d5feb303d3ff429c320df4b2dbe7dff6bff25e05"


def main():
    requirements = (Path(__file__).resolve().parents[1] / "requirements.txt").read_text()
    patched_pin = f"Pillow @ {PILLOW_URL}#sha256={PILLOW_SHA256}"
    if requirements.splitlines().count(patched_pin) != 1:
        raise SystemExit("Atualize a auditoria junto com o pin do Pillow.")

    installed = importlib.metadata.distribution("Pillow")
    source = json.loads(installed.read_text("direct_url.json") or "{}")
    hashes = source.get("archive_info", {}).get("hashes", {})
    if source.get("url") != PILLOW_URL or hashes.get("sha256") != PILLOW_SHA256:
        raise SystemExit("A auditoria exige o artefato corrigido do Pillow instalado.")

    # O feed do PyPI acompanha releases publicadas. Auditar a última release
    # conserva os demais avisos do Pillow até a publicação da versão corrigida.
    with TemporaryDirectory() as directory:
        audit_file = Path(directory) / "requirements.txt"
        audit_file.write_text(requirements.replace(patched_pin, "Pillow==13.0.0"))
        print("Pillow: correção oficial verificada para CVE-2026-137940.", flush=True)
        return subprocess.call([
            sys.executable, "-m", "pip_audit", "-r", str(audit_file),
            "--ignore-vuln", "CVE-2026-137940",
        ])


if __name__ == "__main__":
    sys.exit(main())
