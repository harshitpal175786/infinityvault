"""Prepare a clean Flutter test project whose Android identifiers are QA-only."""

import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
APP_ID = "dev.infinityvault.infinityvault"
QA_ID = APP_ID + ".uxqa"


def prepare(target):
    for name in ("android", "assets", "lib", "integration_test"):
        shutil.copytree(
            ROOT / name, target / name,
            ignore=shutil.ignore_patterns("build", ".gradle", ".kotlin", ".cxx"),
        )
    for name in ("pubspec.yaml", "pubspec.lock"):
        shutil.copy2(ROOT / name, target / name)

    # Flutter can resolve the source namespace before the first APK exists.
    # Keep that ID identical to the installed QA ID, even on a cold build.
    gradle = target / "android/app/build.gradle.kts"
    source = gradle.read_text()
    for field in ("namespace", "applicationId"):
        declaration = f'{field} = "{APP_ID}"'
        if source.count(declaration) != 1:
            raise RuntimeError(f"Unexpected Android {field}. Stopping before install.")
        source = source.replace(declaration, f'{field} = "{QA_ID}"')
    gradle.write_text(source)

    manifest = target / "android/app/src/main/AndroidManifest.xml"
    source = manifest.read_text()
    if 'package=' in source or 'android:name=".MainActivity"' not in source:
        raise RuntimeError("Unexpected manifest. Stopping before install.")
    # The Kotlin activity remains in its original Java package.
    source = source.replace('android:name=".MainActivity"',
                            f'android:name="{APP_ID}.MainActivity"')
    manifest.write_text(source.replace('android:label="InfinityVault"',
                                       'android:label="InfinityVault QA"'))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--check", action="store_true", help="Prepare only, no device access")
    mode.add_argument("--device", help="ADB serial for the QA run")
    parser.add_argument("suites", nargs="*", help="Test filenames inside integration_test")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="iv-qa-") as temp:
        target = Path(temp)
        prepare(target)
        suites = []
        for name in args.suites:
            path = Path("integration_test") / name
            if Path(name).name != name or not name.endswith("_test.dart") or not (target / path).is_file():
                parser.error(f"Unknown integration test filename: {name}")
            suites.append(str(path))
        print(f"QA namespace and application ID: {QA_ID}", flush=True)
        if args.check:
            return
        subprocess.run(["flutter", "pub", "get"], cwd=target, check=True)
        subprocess.run(
            ["flutter", "test", "--no-pub", "--no-uninstall", "-d", args.device,
             *(suites or ["integration_test"])],
            cwd=target, check=True,
        )


if __name__ == "__main__":
    main()
