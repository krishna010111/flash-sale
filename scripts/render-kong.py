#!/usr/bin/env python3
"""Render Kong's declarative config (kong/kong.yml) for this lab.

Kong OSS's jwt plugin picks a credential by the token's "iss" claim (key_claim_name) and checks
the signature with that credential's PEM. So each token issuer is one consumer with one key:

  shop-users     key "order-api", order-api's ACCESS public key (keys/access.pub.pem). order-api
                 signs ID tokens with a different key Kong never sees -> ID tokens get 401.
  cognito-users  key = the pool's issuer URL, the JWKS key that signed a real Cognito ACCESS token
                 (Cognito signs ID and access tokens with different keys; we match the access
                 token's "kid"). Skipped with a warning if no staff token exists yet.

Output is JSON, which Kong's YAML parser reads as-is (JSON is valid YAML).

Usage (make kong runs this):
  render-kong.py --shop-pubkey keys/access.pub.pem --cors-origins http://a,http://b \
      [--cognito-issuer URL --cognito-token .logs/token-staff] [--rate-per-second 50] \
      [--limit-by ip|header] [--policy redis|local] [--out kong/kong.yml]
Needs the 'cryptography' package only for the Cognito key (it's in the toolbox).
"""
import argparse
import base64
import json
import os
import sys
import urllib.request


def b64url_decode(s: str) -> bytes:
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def cognito_pem(issuer: str, token_file: str) -> str:
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric.rsa import RSAPublicNumbers

    token = open(token_file).read().strip()
    header = json.loads(b64url_decode(token.split(".")[0]))
    claims = json.loads(b64url_decode(token.split(".")[1]))
    if claims.get("token_use") != "access":
        sys.exit(f"{token_file} holds a {claims.get('token_use')} token; it must be an ACCESS token")
    with urllib.request.urlopen(f"{issuer}/.well-known/jwks.json", timeout=10) as resp:
        keys = json.load(resp)["keys"]
    jwk = next((k for k in keys if k["kid"] == header["kid"]), None)
    if jwk is None:
        sys.exit(f"no key with kid {header['kid']} in {issuer}/.well-known/jwks.json")
    n = int.from_bytes(b64url_decode(jwk["n"]), "big")
    e = int.from_bytes(b64url_decode(jwk["e"]), "big")
    return RSAPublicNumbers(e, n).public_key().public_bytes(
        serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo).decode()


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--shop-pubkey", required=True)
    ap.add_argument("--cors-origins", required=True, help="comma-separated")
    ap.add_argument("--cognito-issuer", default="")
    ap.add_argument("--cognito-token", default="")
    ap.add_argument("--upstream", default="http://api.flashsale.internal:80")
    ap.add_argument("--redis-host", default="data.flashsale.internal")
    ap.add_argument("--rate-per-second", type=int, default=50)
    ap.add_argument("--limit-by", choices=["ip", "header"], default="ip")
    ap.add_argument("--policy", choices=["redis", "local"], default="redis")
    ap.add_argument("--out", default="kong/kong.yml")
    a = ap.parse_args()

    consumers = [{
        "username": "shop-users",
        "jwt_secrets": [{"key": "order-api", "algorithm": "RS256",
                         "rsa_public_key": open(a.shop_pubkey).read()}],
    }]
    if a.cognito_issuer and a.cognito_token and os.path.exists(a.cognito_token):
        consumers.append({
            "username": "cognito-users",
            "jwt_secrets": [{"key": a.cognito_issuer, "algorithm": "RS256",
                             "rsa_public_key": cognito_pem(a.cognito_issuer, a.cognito_token)}],
        })
    else:
        print("warning: no Cognito staff token yet (make staff): only shop accounts can order", file=sys.stderr)

    rate = {
        "second": a.rate_per_second,
        "limit_by": a.limit_by,
        "policy": a.policy,
        "fault_tolerant": True,            # Redis down -> let traffic through, don't fail requests
    }
    if a.limit_by == "header":
        # Spoofable (any client can send any value); fine for the "one bot user" simulation.
        # Limiting by a token claim needs a custom plugin in Kong OSS.
        rate["header_name"] = "X-User-Id"
    if a.policy == "redis":
        rate["redis"] = {"host": a.redis_host, "port": 6379}

    config = {
        "_format_version": "3.0",
        "services": [{
            "name": "order-api",
            "url": a.upstream,
            "connect_timeout": 5000,
            "read_timeout": 30000,
            "write_timeout": 30000,
            "routes": [
                # No token needed: you can't need a token to get a token, or to browse.
                {"name": "public", "paths": ["/auth", "/products"], "strip_path": False,
                 "methods": ["GET", "POST", "OPTIONS"]},
                {"name": "orders", "paths": ["/orders"], "strip_path": False,
                 "methods": ["GET", "POST", "OPTIONS"],
                 "plugins": [{"name": "jwt", "config": {
                     "key_claim_name": "iss",          # which credential: by issuer
                     "claims_to_verify": ["exp"],
                     "run_on_preflight": False,
                 }}]},
            ],
        }],
        "consumers": consumers,
        "plugins": [
            {"name": "cors", "config": {
                "origins": [o for o in a.cors_origins.split(",") if o],
                "methods": ["GET", "POST", "OPTIONS"],
                "headers": ["Authorization", "Content-Type", "X-User-Id"],
                "exposed_headers": ["RateLimit-Remaining", "Retry-After"],
                "max_age": 600,
                "credentials": False,
            }},
            {"name": "rate-limiting", "config": rate},
        ],
    }
    os.makedirs(os.path.dirname(a.out) or ".", exist_ok=True)
    with open(a.out, "w") as f:
        json.dump(config, f, indent=2)
        f.write("\n")
    print(f"wrote {a.out}: consumers {[c['username'] for c in consumers]}, "
          f"rate {a.rate_per_second}/s by {a.limit_by} ({a.policy})", file=sys.stderr)


if __name__ == "__main__":
    main()
