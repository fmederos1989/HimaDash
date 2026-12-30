#!/usr/bin/env python3
"""Unit tests for scripts/update_altstore_source.py."""

from __future__ import annotations

import json
from pathlib import Path
import plistlib
import tempfile
import unittest
import zipfile

import sys

SCRIPTS_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPTS_DIR.parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import update_altstore_source as updater  # noqa: E402


def build_synthetic_ipa(
    target_path: Path,
    *,
    version: str,
    build: str,
    bundle_id: str = "com.himadash.app",
    min_os: str = "17.0",
    privacy: dict[str, str] | None = None,
    extra_payload: bytes = b"binary-data",
) -> Path:
    plist: dict[str, object] = {
        "CFBundleIdentifier": bundle_id,
        "CFBundleDisplayName": "HimaDash",
        "CFBundleName": "HimaDash",
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build,
        "MinimumOSVersion": min_os,
    }
    if privacy is not None:
        plist.update(privacy)

    binary_plist = plistlib.dumps(plist, fmt=plistlib.FMT_BINARY)
    nested_plist = plistlib.dumps(
        {
            "CFBundleIdentifier": "com.himadash.app.embedded",
            "CFBundleShortVersionString": "9.9.9",
            "NSCameraUsageDescription": "Should be ignored",
        },
        fmt=plistlib.FMT_BINARY,
    )

    with zipfile.ZipFile(target_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("Payload/HimaDash.app/Info.plist", binary_plist)
        zf.writestr("Payload/HimaDash.app/HimaDash", extra_payload)
        zf.writestr("Payload/HimaDash.app/Frameworks/Helper.framework/Info.plist", nested_plist)
    return target_path


class UpdateAltStoreSourceTests(unittest.TestCase):
    def test_initial_generation_prepend_dedupe_and_cap(self) -> None:
        real_plist = plistlib.loads((REPO_ROOT / "HimaDash/Resources/Info.plist").read_bytes())
        real_privacy = {
            k: v
            for k, v in sorted(real_plist.items())
            if k.endswith("UsageDescription") and isinstance(v, str) and v.strip()
        }
        self.assertTrue(real_privacy)

        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            source_path = tmp_dir / "apps.json"

            ipa1 = build_synthetic_ipa(
                tmp_dir / "HimaDash-1.0.1.ipa",
                version="1.0.1",
                build="1",
                privacy=real_privacy,
                extra_payload=b"v1",
            )
            updater.update_source(
                ipa_path=ipa1,
                download_url="https://example.com/HimaDash-1.0.1.ipa",
                release_url="https://example.com/releases/v1.0.1",
                source_path=source_path,
                notes="- Primera versión con SideStore\n- Detalle extra",
                date_iso="2026-12-30T10:00:00Z",
                max_versions=2,
            )
            updater.validate_source(source_path, ipa1, expected_version="1.0.1", expected_build="1")

            data1 = json.loads(source_path.read_text(encoding="utf-8"))
            self.assertNotIn("marketplaceID", source_path.read_text(encoding="utf-8"))
            self.assertEqual(data1["apps"][0]["appPermissions"]["privacy"], real_privacy)
            self.assertEqual(data1["apps"][0]["appPermissions"]["entitlements"], [])
            self.assertEqual(data1["apps"][0]["versions"][0]["sha256"], updater.compute_sha256(ipa1))
            self.assertEqual(data1["apps"][0]["versions"][0]["size"], ipa1.stat().st_size)

            # Re-run same version/build is idempotent (no duplicate entry or news item)
            updater.update_source(
                ipa_path=ipa1,
                download_url="https://example.com/HimaDash-1.0.1.ipa",
                release_url="https://example.com/releases/v1.0.1",
                source_path=source_path,
                notes="- Nota actualizada",
                date_iso="2026-12-30T10:05:00Z",
                max_versions=2,
            )
            data_dedup = json.loads(source_path.read_text(encoding="utf-8"))
            self.assertEqual(len(data_dedup["apps"][0]["versions"]), 1)
            self.assertEqual(len(data_dedup["news"]), 1)
            self.assertEqual(data_dedup["apps"][0]["versions"][0]["localizedDescription"], "- Nota actualizada")

            # Prepend v1.0.2 over v1.0.1 -> newest at index 0
            ipa2 = build_synthetic_ipa(
                tmp_dir / "HimaDash-1.0.2.ipa",
                version="1.0.2",
                build="2",
                privacy=real_privacy,
                extra_payload=b"v2-payload",
            )
            updater.update_source(
                ipa_path=ipa2,
                download_url="https://example.com/HimaDash-1.0.2.ipa",
                release_url="https://example.com/releases/v1.0.2",
                source_path=source_path,
                notes="- Segunda versión",
                date_iso="2026-12-30T11:00:00Z",
                max_versions=2,
            )
            updater.validate_source(source_path, ipa2, expected_version="1.0.2", expected_build="2")
            data2 = json.loads(source_path.read_text(encoding="utf-8"))
            self.assertEqual([v["version"] for v in data2["apps"][0]["versions"]], ["1.0.2", "1.0.1"])
            self.assertEqual(data2["apps"][0]["version"], "1.0.2")
            self.assertEqual(data2["apps"][0]["downloadURL"], "https://example.com/HimaDash-1.0.2.ipa")
            self.assertEqual(data2["apps"][0]["size"], ipa2.stat().st_size)

            # Adding v1.0.3 respects max_versions=2
            ipa3 = build_synthetic_ipa(
                tmp_dir / "HimaDash-1.0.3.ipa",
                version="1.0.3",
                build="3",
                privacy=real_privacy,
                extra_payload=b"v3-payload",
            )
            updater.update_source(
                ipa_path=ipa3,
                download_url="https://example.com/HimaDash-1.0.3.ipa",
                release_url="https://example.com/releases/v1.0.3",
                source_path=source_path,
                notes="- Tercera versión",
                date_iso="2026-12-30T12:00:00Z",
                max_versions=2,
            )
            data3 = json.loads(source_path.read_text(encoding="utf-8"))
            self.assertEqual([v["version"] for v in data3["apps"][0]["versions"]], ["1.0.3", "1.0.2"])
            self.assertEqual(len(data3["news"]), 2)

    def test_validate_rejects_mismatches_and_marketplace_id(self) -> None:
        privacy = {"NSLocationWhenInUseUsageDescription": "Ubicación GPS"}
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            source_path = tmp_dir / "apps.json"
            ipa = build_synthetic_ipa(tmp_dir / "app.ipa", version="1.0.5", build="5", privacy=privacy)
            updater.update_source(
                ipa_path=ipa,
                download_url="https://example.com/app.ipa",
                release_url="https://example.com/rel",
                source_path=source_path,
                notes="ok",
            )

            # Version mismatch
            with self.assertRaises(ValueError):
                updater.validate_source(source_path, ipa, expected_version="1.0.6")

            # Size mismatch
            corrupted = json.loads(source_path.read_text(encoding="utf-8"))
            corrupted["apps"][0]["versions"][0]["size"] += 1
            bad_size = tmp_dir / "bad_size.json"
            bad_size.write_text(json.dumps(corrupted), encoding="utf-8")
            with self.assertRaises(ValueError):
                updater.validate_source(bad_size, ipa)

            # Privacy mismatch
            corrupted_priv = json.loads(source_path.read_text(encoding="utf-8"))
            corrupted_priv["apps"][0]["appPermissions"]["privacy"] = {}
            bad_priv = tmp_dir / "bad_priv.json"
            bad_priv.write_text(json.dumps(corrupted_priv), encoding="utf-8")
            with self.assertRaises(ValueError):
                updater.validate_source(bad_priv, ipa)

            # marketplaceID forbidden
            corrupted_mp = json.loads(source_path.read_text(encoding="utf-8"))
            corrupted_mp["apps"][0]["marketplaceID"] = "123456"
            bad_mp = tmp_dir / "bad_mp.json"
            bad_mp.write_text(json.dumps(corrupted_mp), encoding="utf-8")
            with self.assertRaises(ValueError):
                updater.validate_source(bad_mp, ipa)

    def test_notes_file_cli_flag(self) -> None:
        privacy = {"NSLocalNetworkUsageDescription": "Wi-Fi local moto"}
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            ipa = build_synthetic_ipa(tmp_dir / "app.ipa", version="1.0.9", build="9", privacy=privacy)
            notes_file = tmp_dir / "notes.txt"
            notes_text = 'Fix "quotes", `backticks`, and $VAR in changelog'
            notes_file.write_text(notes_text, encoding="utf-8")
            source_path = tmp_dir / "apps.json"

            rc = updater.main([
                "--ipa", str(ipa),
                "--source", str(source_path),
                "--download-url", "https://example.com/app.ipa",
                "--release-url", "https://example.com/rel",
                "--notes-file", str(notes_file),
                "--expected-version", "1.0.9",
                "--expected-build", "9",
            ])
            self.assertEqual(rc, 0)
            data = json.loads(source_path.read_text(encoding="utf-8"))
            self.assertEqual(data["apps"][0]["versions"][0]["localizedDescription"], notes_text)


if __name__ == "__main__":
    unittest.main()
