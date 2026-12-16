"""Guard proof evidence against an older executable and mid-run source edits."""
import hashlib
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
WORK = ROOT / ".build/e2ee/proof"
RECORD = WORK / "inputs.sha256"


def source_digest():
    # Include the target and its actual inputs, including symlinks into the
    # app. A newly added glob match also invalidates an existing build.
    paths = set((ROOT / "backend/convex").rglob("*.ts"))
    paths.update((ROOT / "ios/PaeoniaShared/Encryption").glob("*.swift"))
    paths.update(p for p in (ROOT / "ios/PairingCrypto").rglob("*") if p.is_file())
    paths.update(p for p in (ROOT / "scripts/pairing-crypto").iterdir() if p.is_file())
    paths.update((ROOT / "ios/PaeoniaApp/Features/PrivacySafety/DataExport").glob("DataExportRows*.swift"))
    paths.update(WORK.glob("Sources/Proof/*.swift"))
    paths.update(p for p in HERE.iterdir() if p.is_file())
    paths.update(p for p in (HERE / "upgrade").iterdir() if p.is_file())
    paths.update([WORK / "Package.swift", ROOT / "backend/package-lock.json", ROOT / "scripts/test-couple",
                  ROOT / "scripts/check-restore-inventory"])
    digest = hashlib.sha256()
    for path in sorted(paths):
        digest.update(str(path.relative_to(ROOT)).encode() + b"\0")
        digest.update(hashlib.sha256(path.read_bytes()).digest())
    return digest.hexdigest()


def verify(stage):
    built = RECORD.read_text().split()
    current = source_digest()
    binary = hashlib.sha256((WORK / ".build/debug/Proof").read_bytes()).hexdigest()
    if built != [current, binary]:
        raise SystemExit("Proof inputs or executable changed. Rebuild with scripts/encryption-proof/build.")
    print(f"{stage} inputs={current} executable={binary}", flush=True)
    return current


if __name__ == "__main__":
    print(source_digest())
