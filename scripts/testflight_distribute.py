#!/usr/bin/env python3
"""
Automate Jelly (iPad) TestFlight archive, upload, What-to-Test notes, and External Group distribution.

Reads credentials and target external groups from ~/.appstoreconnect/jelly_testflight.json.
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature

ASC_BASE = "https://api.appstoreconnect.apple.com/v1"
REPO_ROOT = Path(__file__).resolve().parent.parent
PBXPROJ_PATH = REPO_ROOT / "Jelly.xcodeproj" / "project.pbxproj"
CONFIG_PATH = Path.home() / ".appstoreconnect" / "jelly_testflight.json"


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def make_jwt(issuer_id: str, key_id: str, key_path: str) -> str:
    pem_bytes = Path(key_path).read_bytes()
    private_key = serialization.load_pem_private_key(pem_bytes, password=None)
    now = int(time.time())
    header = {"alg": "ES256", "kid": key_id, "typ": "JWT"}
    payload = {"iss": issuer_id, "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"}
    signing_input = f"{b64url(json.dumps(header, separators=(',', ':')).encode())}.{b64url(json.dumps(payload, separators=(',', ':')).encode())}"
    der_sig = private_key.sign(signing_input.encode("ascii"), ec.ECDSA(hashes.SHA256()))
    r, s = decode_dss_signature(der_sig)
    raw_sig = r.to_bytes(32, "big") + s.to_bytes(32, "big")
    return f"{signing_input}.{b64url(raw_sig)}"


def asc_request(method: str, path_or_url: str, token: str, body: dict | None = None) -> dict:
    url = path_or_url if path_or_url.startswith("http") else f"{ASC_BASE}{path_or_url}"
    data = json.dumps(body).encode("utf-8") if body is not None else None
    headers = {
        "Authorization": f"Bearer {token}",
        "Accept": "application/json",
    }
    if data is not None:
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            raw = resp.read()
            return json.loads(raw.decode("utf-8")) if raw else {}
    except urllib.error.HTTPError as e:
        err_body = e.read().decode("utf-8", errors="replace")
        raise RuntimeError(f"ASC API {method} {url} -> HTTP {e.code}: {err_body}") from e


def current_build_number() -> int:
    text = PBXPROJ_PATH.read_text(encoding="utf-8")
    m = re.search(r"CURRENT_PROJECT_VERSION = (\d+);", text)
    if not m:
        raise RuntimeError(f"Could not find CURRENT_PROJECT_VERSION in {PBXPROJ_PATH}")
    return int(m.group(1))


def bump_build_number(new_build: int) -> None:
    text = PBXPROJ_PATH.read_text(encoding="utf-8")
    updated, count = re.subn(
        r"CURRENT_PROJECT_VERSION = \d+;",
        f"CURRENT_PROJECT_VERSION = {new_build};",
        text,
    )
    if count == 0:
        raise RuntimeError("No CURRENT_PROJECT_VERSION entries replaced.")
    PBXPROJ_PATH.write_text(updated, encoding="utf-8")


def run_archive_and_upload(cfg: dict, build_number: int) -> None:
    with tempfile.TemporaryDirectory(prefix="jelly_tf_") as tmpdir:
        tmp = Path(tmpdir)
        archive_path = tmp / f"Jelly_Build{build_number}.xcarchive"
        plist_path = tmp / "ExportOptions.plist"
        plist_path.write_text(
            f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>app-store-connect</string>
  <key>destination</key>
  <string>export</string>
  <key>teamID</key>
  <string>{cfg['team_id']}</string>
  <key>signingStyle</key>
  <string>automatic</string>
  <key>uploadSymbols</key>
  <true/>
</dict>
</plist>
""",
            encoding="utf-8",
        )

        print(f"Archiving Jelly Build {build_number} (Release)...")
        subprocess.run(
            [
                "xcodebuild",
                "-project",
                str(REPO_ROOT / "Jelly.xcodeproj"),
                "-scheme",
                "Jelly",
                "-configuration",
                "Release",
                "-destination",
                "generic/platform=iOS",
                "-archivePath",
                str(archive_path),
                "-allowProvisioningUpdates",
                "archive",
            ],
            check=True,
        )

        export_dir = tmp / "export"
        print(f"Exporting signed IPA for Jelly Build {build_number}...")
        subprocess.run(
            [
                "xcodebuild",
                "-exportArchive",
                "-archivePath",
                str(archive_path),
                "-exportPath",
                str(export_dir),
                "-exportOptionsPlist",
                str(plist_path),
                "-allowProvisioningUpdates",
            ],
            check=True,
        )

        ipa_files = list(export_dir.glob("*.ipa"))
        if not ipa_files:
            raise RuntimeError(f"No .ipa produced in {export_dir}")
        ipa_path = ipa_files[0]

        print(f"Uploading {ipa_path.name} (Build {build_number}) to App Store Connect via altool...")
        subprocess.run(
            [
                "xcrun",
                "altool",
                "--upload-app",
                "--type",
                "ios",
                "--file",
                str(ipa_path),
                "--apiKey",
                cfg["key_id"],
                "--apiIssuer",
                cfg["issuer_id"],
            ],
            check=True,
        )


def wait_for_valid_build(token: str, app_id: str, build_number: str, timeout_sec: int = 900) -> dict:
    deadline = time.time() + timeout_sec
    query = urllib.parse.urlencode(
        {
            "filter[app]": app_id,
            "filter[version]": build_number,
            "sort": "-uploadedDate",
            "limit": "5",
        }
    )
    print(f"Waiting for Build {build_number} to finish processing in App Store Connect...")
    while time.time() < deadline:
        resp = asc_request("GET", f"/builds?{query}", token)
        builds = resp.get("data", [])
        if builds:
            build = builds[0]
            state = build.get("attributes", {}).get("processingState", "UNKNOWN")
            if state == "VALID":
                print(f"Build {build_number} is VALID (id={build['id']}).")
                return build
            if state in ("FAILED", "INVALID"):
                raise RuntimeError(f"Build {build_number} processing failed with state={state}")
            print(f"  processingState={state} — waiting 15s...")
        else:
            print("  Build not visible yet — waiting 15s...")
        time.sleep(15)
    raise TimeoutError(f"Timed out waiting for Build {build_number} to become VALID.")


def set_what_to_test(token: str, build_id: str, notes: str) -> None:
    if not notes.strip():
        return
    locs = asc_request("GET", f"/builds/{build_id}/betaBuildLocalizations", token).get("data", [])
    existing = next((l for l in locs if l.get("attributes", {}).get("locale") == "en-US"), None)
    if existing:
        asc_request(
            "PATCH",
            f"/betaBuildLocalizations/{existing['id']}",
            token,
            {
                "data": {
                    "type": "betaBuildLocalizations",
                    "id": existing["id"],
                    "attributes": {"whatsNew": notes},
                }
            },
        )
    else:
        asc_request(
            "POST",
            "/betaBuildLocalizations",
            token,
            {
                "data": {
                    "type": "betaBuildLocalizations",
                    "attributes": {"locale": "en-US", "whatsNew": notes},
                    "relationships": {"build": {"data": {"type": "builds", "id": build_id}}},
                }
            },
        )
    print("Updated 'What to Test' (en-US) notes.")


def assign_to_external_groups(token: str, app_id: str, build_id: str, group_names: list[str]) -> None:
    groups = asc_request("GET", f"/apps/{app_id}/betaGroups?limit=100", token).get("data", [])
    by_name = {g.get("attributes", {}).get("name", ""): g for g in groups}
    missing = [name for name in group_names if name not in by_name]
    if missing:
        available = [g.get("attributes", {}).get("name") for g in groups]
        raise RuntimeError(f"Beta group(s) not found: {missing}. Available groups: {available}")

    for name in group_names:
        group = by_name[name]
        group_id = group["id"]
        is_internal = group.get("attributes", {}).get("isInternalGroup", False)
        asc_request(
            "POST",
            f"/betaGroups/{group_id}/relationships/builds",
            token,
            {"data": [{"type": "builds", "id": build_id}]},
        )
        print(f"Added build to {'internal' if is_internal else 'external'} group: {name} (id={group_id})")

    # Submit for Beta App Review if needed (required for first build of a new version in external testing)
    try:
        asc_request(
            "POST",
            "/betaAppReviewSubmissions",
            token,
            {
                "data": {
                    "type": "betaAppReviewSubmissions",
                    "relationships": {"build": {"data": {"type": "builds", "id": build_id}}},
                }
            },
        )
        print("Submitted build for Beta App Review.")
    except RuntimeError as e:
        msg = str(e)
        if "HTTP 409" in msg or "INVALID_QC_STATE" in msg or "HTTP 422" in msg:
            print("Beta App Review not needed or already approved for this version.")
        else:
            raise


def main() -> int:
    parser = argparse.ArgumentParser(description="Upload Jelly and distribute to External TestFlight groups.")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--upload", action="store_true", help="Archive, upload, and assign to external TestFlight groups.")
    mode.add_argument("--assign-only", metavar="BUILD_NUM", help="Wait for an existing build number and assign to external groups.")
    parser.add_argument("--no-bump", action="store_true", help="With --upload, keep current CURRENT_PROJECT_VERSION.")
    parser.add_argument("--notes", default="", help="Optional 'What to Test' notes (en-US).")
    args = parser.parse_args()

    if not CONFIG_PATH.exists():
        print(f"Missing config file: {CONFIG_PATH}", file=sys.stderr)
        return 1

    cfg = json.loads(CONFIG_PATH.read_text(encoding="utf-8"))

    if args.upload:
        build_num = current_build_number()
        if not args.no_bump:
            build_num += 1
            bump_build_number(build_num)
            print(f"Bumped CURRENT_PROJECT_VERSION to {build_num}.")
        run_archive_and_upload(cfg, build_num)
        target_build = str(build_num)
    else:
        target_build = str(args.assign_only)

    token = make_jwt(cfg["issuer_id"], cfg["key_id"], cfg["key_path"])
    apps = asc_request("GET", f"/apps?filter[bundleId]={urllib.parse.quote(cfg['bundle_id'])}", token).get("data", [])
    if not apps:
        raise RuntimeError(f"App with bundleId {cfg['bundle_id']} not found in App Store Connect.")
    app_id = apps[0]["id"]

    build = wait_for_valid_build(token, app_id, target_build)
    build_id = build["id"]
    if args.notes:
        set_what_to_test(token, build_id, args.notes)
    assign_to_external_groups(token, app_id, build_id, cfg["external_groups"])
    print("Done! Build is distributed to TestFlight external group(s).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
