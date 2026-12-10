#!/usr/bin/env python3
"""Writes the Flarestore source (AltStore source format, which Flarestore, SideStore, Feather and ESign read).

usage: update_source.py <source.json> <repo> <version> <build> <tag> <main size> <check size> <date ISO> <notes file>

Newest version first, 20 kept. Every build has a new version (major.minor.run) and build number (run),
so Flarestore offers it as an update on the next refresh. Download links point at the release assets.
"""
import json, os, sys

def main():
    path, repo, version, build, tag, main_size, check_size, date, notes_file = sys.argv[1:10]
    raw = f"https://raw.githubusercontent.com/{repo}/source"
    notes = ""
    try:
        notes = open(notes_file, encoding="utf-8").read().strip()
    except OSError:
        pass
    notes = notes[:1500] or f"NexUtility {version}"
    try:
        old = json.load(open(path, encoding="utf-8"))
    except (OSError, ValueError):
        old = {}
    old_apps = {a.get("bundleIdentifier"): a for a in old.get("apps", [])}

    def app(bundle, name, subtitle, description, ipa, size, keep):
        entry = {
            "version": version,
            "buildVersion": build,
            "date": date,
            "localizedDescription": notes,
            "downloadURL": f"https://github.com/{repo}/releases/download/{tag}/{ipa}",
            "size": int(size),
            "minOSVersion": "27.0",
        }
        previous = [v for v in old_apps.get(bundle, {}).get("versions", []) if v.get("buildVersion") != build]
        versions = ([entry] + previous)[:keep]
        return {
            "name": name,
            "bundleIdentifier": bundle,
            "developerName": "Diam0ndNEX",
            "subtitle": subtitle,
            "localizedDescription": description,
            "iconURL": f"{raw}/icon.png",
            "tintColor": "#22D3EE",
            "category": "utilities",
            # Older readers use these top-level fields.
            "version": entry["version"],
            "versionDate": date,
            "versionDescription": notes,
            "downloadURL": entry["downloadURL"],
            "size": entry["size"],
            "versions": versions,
            "appPermissions": {"entitlements": [], "privacy": {}},
            "screenshots": [],
        }

    source = {
        "name": "NexUtility",
        "identifier": "com.nexutility.source",
        "subtitle": "Every utility in one app",
        "description": "Builds of NexUtility for iPhone and iPad, updated automatically after every change.",
        "sourceURL": f"{raw}/source.json",
        "iconURL": f"{raw}/icon.png",
        "website": f"https://github.com/{repo}",
        "tintColor": "#22D3EE",
        "featuredApps": ["com.nexutility.app"],
        "apps": [
            app("com.nexutility.app", "NexUtility", "Every utility in one app",
                "Documents, archives, media, network, developer, everyday and device tools in one app for iPhone and iPad. "
                "Everything runs on the device.", "NexUtility.ipa", main_size, 20),
            app("com.nexutility.check", "NexUtility Check", "Capability check for signing",
                "Test build that asks for every capability (App Group, iCloud, Wi-Fi info, multicast, NFC). "
                "Install it next to NexUtility, open Settings › Capability Check, run all tests and send the report.",
                "NexUtility-Check.ipa", check_size, 3),
        ],
        "news": [],
    }
    with open(path + ".tmp", "w", encoding="utf-8") as f:
        json.dump(source, f, indent=2, ensure_ascii=False)
        f.write("\n")
    os.replace(path + ".tmp", path)
    print(f"source.json: NexUtility {version} ({build}) -> {source['apps'][0]['downloadURL']}")

if __name__ == "__main__":
    main()
