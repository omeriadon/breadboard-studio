#!/usr/bin/env python3
"""Prints "<identity SHA-1>\t<profile path>" if this Mac can sign Breadboard Studio with iCloud.

That needs an unexpired macOS development profile for the app which includes this Mac, plus the
private key of one of its certificates. Prints nothing otherwise.
"""
import datetime
import hashlib
import pathlib
import plistlib
import re
import subprocess

APP_ID = "P6PV2R9443.com.breadboardstudio.app"
PROFILE_DIRS = (
    "Library/Developer/Xcode/UserData/Provisioning Profiles",
    "Library/MobileDevice/Provisioning Profiles",
)


def output(*command):
    return subprocess.run(command, capture_output=True, check=False).stdout


identities = set(re.findall(r'\b([0-9A-F]{40}) "Apple Development: ',
                            output("security", "find-identity", "-v", "-p", "codesigning").decode()))
udid = re.search(r"Provisioning UDID: (\S+)", output("system_profiler", "SPHardwareDataType").decode())
now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
matches = []
for directory in PROFILE_DIRS:
    for path in (pathlib.Path.home() / directory).glob("*.provisionprofile"):
        try:
            profile = plistlib.loads(output("security", "cms", "-D", "-i", str(path)))
        except plistlib.InvalidFileException:
            continue
        entitlements = profile.get("Entitlements", {})
        if (entitlements.get("com.apple.application-identifier") != APP_ID
                or "com.apple.developer.ubiquity-kvstore-identifier" not in entitlements
                or profile["ExpirationDate"] <= now
                or not udid or udid[1] not in profile.get("ProvisionedDevices", [])):
            continue
        certificates = {hashlib.sha1(der).hexdigest().upper() for der in profile["DeveloperCertificates"]}
        for identity in sorted(certificates & identities):
            matches.append((profile["ExpirationDate"], identity, str(path)))

if matches:
    _, identity, path = max(matches)
    print(f"{identity}\t{path}")
