#!/usr/bin/env python3
"""Checks the Enable Banking key works and lists the UK banks it can reach.

    python3 tools/eb_check.py [search words...]
"""
import base64, glob, json, os, subprocess, sys, time, urllib.request, urllib.error

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
pem = glob.glob(os.path.join(ROOT, "enablebanking", "*.pem"))[0]
app_id = os.path.basename(pem)[:-4]


def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def token():
    now = int(time.time())
    head = b64(json.dumps({"typ": "JWT", "alg": "RS256", "kid": app_id}).encode())
    body = b64(json.dumps({"iss": "enablebanking.com", "aud": "api.enablebanking.com", "iat": now, "exp": now + 600}).encode())
    signed = subprocess.run(["openssl", "dgst", "-sha256", "-sign", pem], input=f"{head}.{body}".encode(),
                            capture_output=True, check=True).stdout
    return f"{head}.{body}.{b64(signed)}"


def get(path):
    request = urllib.request.Request("https://api.enablebanking.com" + path, headers={"Authorization": "Bearer " + token()})
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            return response.status, json.load(response)
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()[:500]


status, app = get("/application")
print("application:", status, {k: app.get(k) for k in ("name", "environment", "active", "redirect_urls")} if isinstance(app, dict) else app)
status, data = get("/aspsps?country=GB")
if status != 200:
    sys.exit(f"aspsps: {status} {data}")
banks = data.get("aspsps", [])
print(f"{len(banks)} UK banks")
words = [w.lower() for w in sys.argv[1:]] or ["barclay", "revolut"]
for bank in banks:
    if any(w in bank["name"].lower() for w in words):
        print("  ", bank["name"], "| consent days:", (bank.get("maximum_consent_validity") or 0) // 86400,
              "| personal:", "personal" in (bank.get("psu_types") or []), "| beta:", bank.get("beta"))
