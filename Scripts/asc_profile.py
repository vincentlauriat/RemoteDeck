#!/usr/bin/env python3
"""Find or create the iOS App Store provisioning profile for RemoteDeck (T10.10).

Used by release-ios.sh. The Xcode account is not reachable from a script, and the App Store Connect API
key is not given cloud-managed distribution certificates, so automatic export finds no App Store profile.
This helper does what Xcode would: through the API it picks the newest "Apple Distribution" certificate
whose private key is in the login keychain, reuses an active IOS_APP_STORE profile for the bundle id that
contains it (or creates one), and installs it where Xcode looks for profiles.

    asc_profile.py <bundle id> <profile name>

Reads NOTARY_KEY_ID, NOTARY_ISSUER_ID and NOTARY_KEY_PATH from the environment. Prints one line:
"<profile UUID> <certificate SHA-1>". Never deletes or edits an existing profile.
"""
import base64
import hashlib
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.appstoreconnect.apple.com/v1"
PROFILE_DIR = os.path.expanduser("~/Library/Developer/Xcode/UserData/Provisioning Profiles")


def log(message):
    print(message, file=sys.stderr)


def jwt():
    out = subprocess.run(
        ["xcrun", "altool", "--generate-jwt",
         "--api-key", os.environ["NOTARY_KEY_ID"], "--api-issuer", os.environ["NOTARY_ISSUER_ID"],
         "--p8-file-path", os.path.expanduser(os.environ["NOTARY_KEY_PATH"])],
        capture_output=True, text=True)
    match = re.search(r"eyJ[A-Za-z0-9._-]+", out.stdout + out.stderr)
    if not match:
        sys.exit("could not generate an App Store Connect token with altool")
    return match.group(0)


TOKEN = None


def call(method, path, query=None, body=None):
    url = API + path + ("?" + urllib.parse.urlencode(query) if query else "")
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request(url, data=data, method=method)
    request.add_header("Authorization", "Bearer " + TOKEN)
    if data is not None:
        request.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            return json.load(response)
    except urllib.error.HTTPError as error:
        detail = error.read().decode(errors="replace")
        sys.exit(f"App Store Connect API {method} {path}: HTTP {error.code}\n{detail}")


def local_distribution_sha1s():
    out = subprocess.run(["security", "find-identity", "-v", "-p", "codesigning"],
                         capture_output=True, text=True, check=True).stdout
    return {m.group(1).upper() for m in re.finditer(r"\)\s+([0-9A-Fa-f]{40})\s+\"Apple Distribution:", out)}


def main():
    global TOKEN
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    bundle_identifier, profile_name = sys.argv[1:]
    TOKEN = jwt()

    bundles = call("GET", "/bundleIds", {"filter[identifier]": bundle_identifier,
                                         "fields[bundleIds]": "identifier"})["data"]
    bundle = next((b for b in bundles if b["attributes"]["identifier"] == bundle_identifier), None)
    if bundle is None:
        sys.exit(f"no App ID {bundle_identifier} in the developer account")

    local = local_distribution_sha1s()
    certificates = {}
    for cert in call("GET", "/certificates", {"filter[certificateType]": "DISTRIBUTION",
                                               "fields[certificates]": "certificateContent,expirationDate",
                                               "limit": "200"})["data"]:
        sha1 = hashlib.sha1(base64.b64decode(cert["attributes"]["certificateContent"])).hexdigest().upper()
        if sha1 in local:
            certificates[cert["id"]] = (cert["attributes"]["expirationDate"], sha1)
    if not certificates:
        sys.exit("no Apple Distribution certificate of the account has its private key in this keychain")

    # Any active App Store profile for the bundle id that holds a certificate we can sign with.
    profile, cert_sha1 = None, None
    for candidate in call("GET", "/profiles", {"filter[profileType]": "IOS_APP_STORE",
                                               "filter[profileState]": "ACTIVE",
                                               "include": "bundleId,certificates",
                                               "fields[profiles]": "name,profileContent,uuid,bundleId,certificates",
                                               "limit": "200"})["data"]:
        rel = candidate["relationships"]
        if rel["bundleId"]["data"]["id"] != bundle["id"]:
            continue
        usable = [certificates[c["id"]] for c in rel["certificates"]["data"] if c["id"] in certificates]
        if usable:
            profile, cert_sha1 = candidate, max(usable)[1]
            log(f"reusing App Store profile \"{candidate['attributes']['name']}\"")
            break
    if profile is None:
        # Creating a distribution profile needs an Admin key; with a Developer key this is refused (403)
        # and the profile is made once by hand (developer.apple.com › Profiles, "App Store Connect").
        cert_id = max(certificates, key=lambda key: certificates[key])
        cert_sha1 = certificates[cert_id][1]
        log(f"creating App Store profile \"{profile_name}\"")
        profile = call("POST", "/profiles", body={"data": {
            "type": "profiles",
            "attributes": {"name": profile_name, "profileType": "IOS_APP_STORE"},
            "relationships": {
                "bundleId": {"data": {"type": "bundleIds", "id": bundle["id"]}},
                "certificates": {"data": [{"type": "certificates", "id": cert_id}]},
            },
        }})["data"]

    uuid = profile["attributes"]["uuid"]
    os.makedirs(PROFILE_DIR, exist_ok=True)
    with open(os.path.join(PROFILE_DIR, uuid + ".mobileprovision"), "wb") as file:
        file.write(base64.b64decode(profile["attributes"]["profileContent"]))
    print(uuid, cert_sha1)


if __name__ == "__main__":
    main()
