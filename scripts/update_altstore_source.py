#!/usr/bin/env python3
"""Generate and validate an AltStore / SideStore source JSON from an unsigned IPA."""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import plistlib
import sys
from typing import Any
import zipfile

SOURCE_IDENTIFIER = "com.himadash.source"
SOURCE_NAME = "HimaDash Source"
SOURCE_URL = "https://raw.githubusercontent.com/fmederos1989/HimaDash/main/apps.json"
ICON_URL = "https://raw.githubusercontent.com/fmederos1989/HimaDash/main/HimaDash/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
WEBSITE_URL = "https://github.com/fmederos1989/HimaDash"
TINT_COLOR = "#D9A441"

SOURCE_SUBTITLE = "Navegador, radares y Tripper Dash para Royal Enfield Himalayan 450"
SOURCE_DESCRIPTION = (
    "Repositorio oficial de HimaDash para instalar y actualizar la app desde "
    "SideStore o AltStore con un solo toque, sin perder rutas, radares ni configuraciones."
)
APP_SUBTITLE = "Navegación, radares y proyección Tripper Dash"
APP_DESCRIPTION = (
    "Compañera nativa iOS para la Royal Enfield Himalayan 450: proyección K1G/H.264 "
    "en el tablero Tripper Dash, alertas de radares por voz, grabación de rutas GPX, "
    "clima, SOS y registro de mantenimiento y combustible."
)
DEVELOPER_NAME = "fmederos1989"


def compute_sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            digest.update(chunk)
    return digest.hexdigest().lower()


def read_ipa_metadata(ipa_path: Path) -> dict[str, Any]:
    if not ipa_path.is_file():
        raise FileNotFoundError(f"IPA file not found: {ipa_path}")

    with zipfile.ZipFile(ipa_path, "r") as zf:
        candidates = [
            name
            for name in zf.namelist()
            if (
                len(parts := name.split("/")) == 3
                and parts[0] == "Payload"
                and parts[1].endswith(".app")
                and parts[2] == "Info.plist"
            )
        ]
        if not candidates:
            raise ValueError(f"No Payload/<App>.app/Info.plist found in {ipa_path}")
        candidates.sort()
        plist_data = zf.read(candidates[0])

    info = plistlib.loads(plist_data)
    bundle_id = str(info.get("CFBundleIdentifier") or "").strip()
    version = str(info.get("CFBundleShortVersionString") or "").strip()
    build_version = str(info.get("CFBundleVersion") or "").strip()
    if not bundle_id:
        raise ValueError("CFBundleIdentifier missing in IPA Info.plist")
    if not version:
        raise ValueError("CFBundleShortVersionString missing in IPA Info.plist")
    if not build_version:
        raise ValueError("CFBundleVersion missing in IPA Info.plist")

    name = str(info.get("CFBundleDisplayName") or info.get("CFBundleName") or "HimaDash").strip()
    min_os = str(info.get("MinimumOSVersion") or "17.0").strip()

    privacy = {
        key: value
        for key, value in sorted(info.items())
        if isinstance(key, str)
        and key.endswith("UsageDescription")
        and isinstance(value, str)
        and value.strip()
    }

    return {
        "name": name,
        "bundleIdentifier": bundle_id,
        "version": version,
        "buildVersion": build_version,
        "minOSVersion": min_os,
        "privacy": privacy,
        "size": ipa_path.stat().st_size,
        "sha256": compute_sha256(ipa_path),
    }


def _check_expected(meta: dict[str, Any], expected_version: str | None, expected_build: str | None) -> None:
    if expected_version is not None and meta["version"] != expected_version:
        raise ValueError(
            f"IPA version mismatch: expected {expected_version!r}, got {meta['version']!r}"
        )
    if expected_build is not None and meta["buildVersion"] != expected_build:
        raise ValueError(
            f"IPA buildVersion mismatch: expected {expected_build!r}, got {meta['buildVersion']!r}"
        )


def _contains_key_recursive(obj: Any, target: str) -> bool:
    if isinstance(obj, dict):
        if target in obj:
            return True
        return any(_contains_key_recursive(v, target) for v in obj.values())
    if isinstance(obj, list):
        return any(_contains_key_recursive(item, target) for item in obj)
    return False


def _news_caption(notes: str, version: str, build_version: str) -> str:
    for line in notes.splitlines():
        cleaned = line.strip().lstrip("-*•").strip()
        if cleaned:
            return cleaned if len(cleaned) <= 160 else cleaned[:157].rstrip() + "..."
    return f"Nueva versión {version} (build {build_version}) disponible."


def _default_date_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def update_source(
    ipa_path: Path,
    download_url: str,
    release_url: str,
    source_path: Path,
    notes: str = "",
    date_iso: str | None = None,
    max_versions: int = 15,
    expected_version: str | None = None,
    expected_build: str | None = None,
) -> dict[str, Any]:
    if max_versions < 1:
        raise ValueError("max_versions must be >= 1")

    meta = read_ipa_metadata(ipa_path)
    _check_expected(meta, expected_version, expected_build)

    release_date = date_iso.strip() if date_iso and date_iso.strip() else _default_date_iso()
    clean_notes = notes.strip() or f"HimaDash {meta['version']} (build {meta['buildVersion']})."

    existing: dict[str, Any] = {}
    if source_path.is_file():
        existing = json.loads(source_path.read_text(encoding="utf-8"))

    existing_versions: list[dict[str, Any]] = []
    if isinstance(existing.get("apps"), list):
        for app_entry in existing["apps"]:
            if isinstance(app_entry, dict) and app_entry.get("bundleIdentifier") == meta["bundleIdentifier"]:
                if isinstance(app_entry.get("versions"), list):
                    existing_versions = [v for v in app_entry["versions"] if isinstance(v, dict)]
                break

    new_version_entry: dict[str, Any] = {
        "version": meta["version"],
        "buildVersion": meta["buildVersion"],
        "date": release_date,
        "localizedDescription": clean_notes,
        "downloadURL": download_url,
        "size": meta["size"],
        "sha256": meta["sha256"],
        "minOSVersion": meta["minOSVersion"],
    }

    filtered_versions = [
        entry
        for entry in existing_versions
        if not (
            str(entry.get("version", "")) == meta["version"]
            and str(entry.get("buildVersion", "")) == meta["buildVersion"]
        )
    ]
    versions = ([new_version_entry] + filtered_versions)[:max_versions]

    app_entry: dict[str, Any] = {
        "name": meta["name"],
        "bundleIdentifier": meta["bundleIdentifier"],
        "developerName": DEVELOPER_NAME,
        "subtitle": APP_SUBTITLE,
        "localizedDescription": APP_DESCRIPTION,
        "iconURL": ICON_URL,
        "tintColor": TINT_COLOR,
        "category": "utilities",
        # Legacy top-level keys kept in sync with versions[0] for SideStore 0.5.x compatibility.
        "version": new_version_entry["version"],
        "versionDate": new_version_entry["date"],
        "versionDescription": new_version_entry["localizedDescription"],
        "downloadURL": new_version_entry["downloadURL"],
        "size": new_version_entry["size"],
        "versions": versions,
        "appPermissions": {
            "entitlements": [],
            "privacy": meta["privacy"],
        },
    }

    existing_news: list[dict[str, Any]] = []
    if isinstance(existing.get("news"), list):
        existing_news = [item for item in existing["news"] if isinstance(item, dict)]

    news_id = f"himadash-{meta['version']}-b{meta['buildVersion']}"
    new_news_item: dict[str, Any] = {
        "title": f"HimaDash {meta['version']}",
        "identifier": news_id,
        "caption": _news_caption(clean_notes, meta["version"], meta["buildVersion"]),
        "date": release_date,
        "tintColor": TINT_COLOR,
        "imageURL": ICON_URL,
        "notify": True,
        "url": release_url,
        "appID": meta["bundleIdentifier"],
    }
    filtered_news = [item for item in existing_news if str(item.get("identifier", "")) != news_id]
    news = ([new_news_item] + filtered_news)[:max_versions]

    source: dict[str, Any] = {
        "name": SOURCE_NAME,
        "identifier": SOURCE_IDENTIFIER,
        "sourceURL": SOURCE_URL,
        "subtitle": SOURCE_SUBTITLE,
        "description": SOURCE_DESCRIPTION,
        "iconURL": ICON_URL,
        "headerURL": ICON_URL,
        "website": WEBSITE_URL,
        "tintColor": TINT_COLOR,
        "featuredApps": [meta["bundleIdentifier"]],
        "apps": [app_entry],
        "news": news,
    }

    source_path.parent.mkdir(parents=True, exist_ok=True)
    source_path.write_text(json.dumps(source, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    return source


def validate_source(
    source_path: Path,
    ipa_path: Path,
    expected_version: str | None = None,
    expected_build: str | None = None,
) -> None:
    if not source_path.is_file():
        raise FileNotFoundError(f"Source file not found: {source_path}")

    source = json.loads(source_path.read_text(encoding="utf-8"))
    meta = read_ipa_metadata(ipa_path)
    _check_expected(meta, expected_version, expected_build)

    if _contains_key_recursive(source, "marketplaceID"):
        raise ValueError("Source must NOT contain marketplaceID (SideStore rejects non-notarized sources with it)")

    apps = source.get("apps")
    if not isinstance(apps, list) or not apps or not isinstance(apps[0], dict):
        raise ValueError("Source apps[0] missing or invalid")
    app = apps[0]

    if app.get("bundleIdentifier") != meta["bundleIdentifier"]:
        raise ValueError(
            f"bundleIdentifier mismatch: source={app.get('bundleIdentifier')!r}, ipa={meta['bundleIdentifier']!r}"
        )

    versions = app.get("versions")
    if not isinstance(versions, list) or not versions or not isinstance(versions[0], dict):
        raise ValueError("apps[0].versions[0] missing or invalid")
    latest = versions[0]

    for field in ("version", "buildVersion", "size", "sha256", "minOSVersion"):
        if latest.get(field) != meta[field]:
            raise ValueError(
                f"versions[0].{field} mismatch: source={latest.get(field)!r}, ipa={meta[field]!r}"
            )

    legacy_checks = {
        "version": latest.get("version"),
        "versionDate": latest.get("date"),
        "versionDescription": latest.get("localizedDescription"),
        "downloadURL": latest.get("downloadURL"),
        "size": latest.get("size"),
    }
    for key, expected_val in legacy_checks.items():
        if app.get(key) != expected_val:
            raise ValueError(
                f"Legacy top-level app.{key} mismatch: {app.get(key)!r} != {expected_val!r}"
            )

    perms = app.get("appPermissions")
    if not isinstance(perms, dict):
        raise ValueError("apps[0].appPermissions missing or invalid")
    if perms.get("entitlements") != []:
        raise ValueError(f"Expected empty entitlements list, got {perms.get('entitlements')!r}")

    source_privacy = perms.get("privacy")
    if not isinstance(source_privacy, dict):
        raise ValueError("apps[0].appPermissions.privacy missing or invalid")
    for k, v in source_privacy.items():
        if not isinstance(k, str) or not isinstance(v, str) or not v.strip():
            raise ValueError(f"Invalid privacy entry: {k!r}: {v!r}")
    if source_privacy != meta["privacy"]:
        raise ValueError(
            f"appPermissions.privacy mismatch:\nsource={source_privacy!r}\nipa={meta['privacy']!r}"
        )

    news = source.get("news", [])
    if not isinstance(news, list):
        raise ValueError("Source news must be a list")
    seen_ids: set[str] = set()
    for item in news:
        if not isinstance(item, dict):
            raise ValueError("Invalid news item entry")
        ident = str(item.get("identifier") or "")
        if not ident:
            raise ValueError("News item missing identifier")
        if ident in seen_ids:
            raise ValueError(f"Duplicate news identifier: {ident!r}")
        seen_ids.add(ident)


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--validate", action="store_true", help="Validate source JSON against IPA metadata")
    parser.add_argument("--ipa", required=True, type=Path, help="Path to unsigned .ipa file")
    parser.add_argument("--source", default=Path("apps.json"), type=Path, help="Path to source JSON (default: apps.json)")
    parser.add_argument("--download-url", help="Public HTTPS download URL for the IPA (required in update mode)")
    parser.add_argument("--release-url", help="Public HTTPS GitHub Release URL (required in update mode)")
    parser.add_argument("--notes", default="", help="Release notes text")
    parser.add_argument("--notes-file", type=Path, help="Read release notes from UTF-8 file (overrides --notes)")
    parser.add_argument("--date", help="Optional ISO-8601 release timestamp")
    parser.add_argument("--max-versions", type=int, default=15, help="Maximum versions/news entries to retain")
    parser.add_argument("--expected-version", help="Fail if IPA CFBundleShortVersionString differs")
    parser.add_argument("--expected-build", help="Fail if IPA CFBundleVersion differs")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    if args.validate:
        validate_source(
            source_path=args.source,
            ipa_path=args.ipa,
            expected_version=args.expected_version,
            expected_build=args.expected_build,
        )
        print(f"OK: {args.source} validated against {args.ipa}")
        return 0

    if not args.download_url or not args.release_url:
        print("Error: --download-url and --release-url are required in update mode", file=sys.stderr)
        return 2

    notes = args.notes
    if args.notes_file is not None:
        notes = args.notes_file.read_text(encoding="utf-8")

    source = update_source(
        ipa_path=args.ipa,
        download_url=args.download_url,
        release_url=args.release_url,
        source_path=args.source,
        notes=notes,
        date_iso=args.date,
        max_versions=args.max_versions,
        expected_version=args.expected_version,
        expected_build=args.expected_build,
    )
    latest = source["apps"][0]["versions"][0]
    print(
        f"Updated {args.source}: {latest['version']} (build {latest['buildVersion']}), "
        f"size={latest['size']}, sha256={latest['sha256'][:12]}..."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
