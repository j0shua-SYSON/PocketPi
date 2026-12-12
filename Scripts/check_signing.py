"""Inspect the identity of the iOS app and its embedded extensions in a locally re-signed PocketPi IPA."""

import argparse
from datetime import datetime, timezone
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
from zipfile import BadZipFile, ZipFile


def profile_allows(pattern, identifier):
    if not isinstance(pattern, str) or not identifier or "*" in identifier:
        return False
    if "*" not in pattern:
        return pattern == identifier
    start = pattern[:-1]
    return pattern.endswith("*") and pattern.count("*") == 1 and identifier.startswith(start) and len(identifier) > len(start)


def check_identity(bundle, profile, signed, required_groups=()):
    allowed = profile.get("Entitlements", {})
    if not isinstance(allowed, dict):
        raise ValueError("The provisioning profile has no entitlement dictionary.")
    if "Platform" in profile and "iOS" not in profile["Platform"]:
        raise ValueError("The profile does not authorize iOS or iPadOS.")
    pattern = allowed.get("application-identifier", "")
    if not isinstance(pattern, str) or "." not in pattern:
        raise ValueError("The profile has no usable application-identifier.")
    prefix = pattern.split(".", 1)[0]
    expected = prefix + "." + bundle
    if not prefix or not profile_allows(pattern, expected):
        raise ValueError("The profile does not authorize this bundle ID.")
    expires = profile.get("ExpirationDate")
    if not isinstance(expires, datetime) or expires.replace(tzinfo=timezone.utc) <= datetime.now(timezone.utc):
        raise ValueError("The provisioning profile is expired or has no expiration date.")
    group_key = "com.apple.security.application-groups"
    authorized_groups = allowed.get(group_key, [])
    if not isinstance(authorized_groups, list) or any(group not in authorized_groups for group in required_groups):
        raise ValueError("The provisioning profile must authorize the PocketPi App Group for sharing.")
    if signed is not None:
        groups = signed.get(group_key, [])
        if not isinstance(groups, list) or any(group not in authorized_groups for group in groups) or any(group not in groups for group in required_groups):
            raise ValueError("The signed App Groups must include the required group and match the profile.")
        if signed.get("application-identifier") != expected:
            raise ValueError("The signed App ID does not match the profile prefix and bundle ID.")
        team = signed.get("com.apple.developer.team-identifier")
        if not team and (allowed.get("com.apple.developer.team-identifier") or profile.get("TeamIdentifier")):
            raise ValueError("Missing signed Team ID.")
        if team is not None and (team != allowed.get("com.apple.developer.team-identifier", team) or
                                 ("TeamIdentifier" in profile and team not in profile["TeamIdentifier"])):
            raise ValueError("The signed Team ID differs from the team authorized by the profile.")
        if signed.get("get-task-allow") and not allowed.get("get-task-allow"):
            raise ValueError("The signature requests debugging but the profile does not authorize it.")
    if profile.get("ProvisionsAllDevices") is True:
        return "In-house profile for enterprise distribution."
    if profile.get("ProvisionedDevices"):
        kind = "Development" if allowed.get("get-task-allow") else "Ad hoc distribution"
        return kind + " profile. The target device must be registered in this profile."
    raise ValueError("This profile has no registered devices or enterprise authorization for direct installation.")


def read_tool_plist(command, description, data=None):
    result = subprocess.run(command, input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if result.returncode or not result.stdout:
        raise ValueError(description)
    try:
        value = plistlib.loads(result.stdout)
    except (plistlib.InvalidFileException, ValueError) as error:
        raise ValueError(description) from error
    if not isinstance(value, dict):
        raise ValueError(description)
    return value


def decode_profile(data, folder):
    if sys.platform == "win32":
        powershell = Path(os.environ["SystemRoot"]) / "System32/WindowsPowerShell/v1.0/powershell.exe"
        decode = """
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Security
$inputBytes = New-Object IO.MemoryStream
[Console]::OpenStandardInput().CopyTo($inputBytes)
$cms = New-Object System.Security.Cryptography.Pkcs.SignedCms
$cms.Decode($inputBytes.ToArray())
$payload = $cms.ContentInfo.Content
[Console]::OpenStandardOutput().Write($payload, 0, $payload.Length)
"""
        return read_tool_plist([powershell, "-NoProfile", "-NonInteractive", "-Command", decode],
                               "Windows could not decode the embedded provisioning profile.", data)
    if sys.platform == "darwin":
        path = folder / "embedded.mobileprovision"
        path.write_bytes(data)
        return read_tool_plist(["/usr/bin/security", "cms", "-D", "-i", path],
                               "macOS could not decode the embedded provisioning profile.")
    raise ValueError("Run this check on Windows or macOS.")


def inspect_bundle(archive, members, folder, info_path, ldid, expected_bundle=None, required_groups=()):
    info = plistlib.loads(archive.read(info_path))
    if not isinstance(info, dict):
        raise ValueError("The bundle has an invalid Info.plist.")
    root = info_path.rsplit("/", 1)[0]
    bundle = info.get("CFBundleIdentifier", "")
    binary = info.get("CFBundleExecutable", "")
    if not isinstance(bundle, str) or not re.fullmatch(r"[A-Za-z0-9.-]+", bundle):
        raise ValueError("The bundle has an invalid bundle ID.")
    if not isinstance(binary, str) or not binary or "/" in binary or "\\" in binary or members.count(root + "/" + binary) != 1:
        raise ValueError("The bundle has no unique executable matching its Info.plist.")
    if expected_bundle is not None and bundle != expected_bundle:
        raise ValueError("An extension bundle ID does not match its containing app.")
    print("Bundle ID:", bundle)
    member = root + "/embedded.mobileprovision"
    if member not in members:
        raise ValueError("No embedded provisioning profile. Check the re-signed IPA from your signer.")
    if members.count(member) != 1:
        raise ValueError("The bundle contains multiple embedded profiles.")
    profile = decode_profile(archive.read(member), folder)
    signed = None
    if ldid or sys.platform == "darwin":
        executable = folder / "executable"
        with archive.open(root + "/" + binary) as src, executable.open("wb") as dst:
            shutil.copyfileobj(src, dst)
        command = [ldid.resolve(), "-e"] if ldid else ["/usr/bin/codesign", "--display", "--entitlements", "-", "--xml"]
        signed = read_tool_plist([*command, executable], "Could not read signed entitlements from the executable.")
    distribution = check_identity(bundle, profile, signed, required_groups)
    print(distribution)
    team = profile["Entitlements"].get("com.apple.developer.team-identifier")
    teams = profile.get("TeamIdentifier", [])
    if team and teams and team not in teams:
        raise ValueError("Profile team identifiers disagree.")
    return bundle, signed is not None, team or (teams[0] if len(teams) == 1 else None)


def inspect(ipa, ldid=None):
    scratch = Path(__file__).resolve().parents[1] / "work" / "tmp"
    scratch.mkdir(parents=True, exist_ok=True)
    with ZipFile(ipa) as archive, TemporaryDirectory(dir=scratch) as temp:
        folder = Path(temp)
        members = archive.namelist()
        infos = [name for name in members if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", name)]
        if len(infos) != 1:
            raise ValueError("Expected one main app in the IPA.")
        main = infos[0]
        group = ("group.com.j0shua.PocketPi",)
        bundle, signed, team = inspect_bundle(archive, members, folder, main, ldid, required_groups=group)
        plugins = main.rsplit("/", 1)[0] + "/PlugIns/"
        paths = [name for name in members if name.startswith(plugins) and re.fullmatch(r"[^/]+\.appex/Info\.plist",name[len(plugins):])]
        seen = set()
        for path in paths:
            extension_info = plistlib.loads(archive.read(path))
            kind = extension_info.get("NSExtension", {}).get("NSExtensionPointIdentifier")
            suffix = {"com.apple.share-services": ".Share", "com.apple.widgetkit-extension": ".Status"}.get(kind)
            if not suffix or suffix in seen:
                raise ValueError("Unexpected or duplicate extension in the IPA.")
            seen.add(suffix)
            _, checked, extension_team = inspect_bundle(archive,members,folder,path,ldid,bundle + suffix,group if suffix == ".Share" else ())
            if extension_team != team:
                raise ValueError("The extension and main app have different Team IDs.")
            signed = signed and checked
        if seen != {".Share", ".Status"}:
            raise ValueError("The IPA must include the Share and Live Activity extensions.")
        if not signed:
            print("Profile matches the bundle. To check the signed executable, pass --ldid PATH or run on macOS.")
            return 2
        print("The inspected signing identities match.")
        return 0


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=Path, help="your re-signed IPA")
    parser.add_argument("--ldid", type=Path, help="path to your existing trusted ldid executable")
    args = parser.parse_args()
    try:
        sys.exit(inspect(args.ipa, args.ldid))
    except (BadZipFile, KeyError, OSError, ValueError, plistlib.InvalidFileException) as error:
        sys.exit("Signing check: " + str(error))
