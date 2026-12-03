#!/usr/bin/env python3
"""Minimal DigitalOcean Spaces (S3 API) client: AWS Signature V4 with the Python 3 standard library only.

Why this exists: neither the aws cli nor s3cmd is installed on the operator machine or on the Droplets, and the repository rule is "do not install
system packages". Spaces speaks the S3 API, so a small SigV4 signer is enough for the five calls the daily job needs.

Credentials: read INSIDE this process from two files (never from argv, never from the environment, never printed):
  SPACES_ACCESS_KEY_FILE (default /Users/joshua/Peridot/secrets/spaces-access-key)
  SPACES_SECRET_KEY_FILE (default /Users/joshua/Peridot/secrets/spaces-secret-key)
On a Droplet the two files are root-owned, mode 600 (see install-daily-timer.sh). The files are refused if they are group/world readable.

Commands (all print only non-secret facts):
  list-buckets                          GET /            (read only; works only if the key is account-wide)
  head-bucket   --bucket B              HEAD /B          (read only)
  list          --bucket B --prefix P   GET /B?prefix=P  (read only)
  head-object   --bucket B --key K      HEAD /B/K        (read only)
  get-cors      --bucket B              GET /B?cors      (read only)
  put-object    --bucket B --key K --file F --acl public-read --cache-control "public, max-age=300" --content-type application/json
  put-cors      --bucket B --file cors.xml               (writes bucket CORS; the .sh wrapper asks for typed confirmation)
Environment: SPACES_REGION (default fra1), SPACES_ENDPOINT (default https://<region>.digitaloceanspaces.com).
"""
from __future__ import annotations

import argparse
import datetime
import hashlib
import hmac
import os
import socket
import stat
import sys
import urllib.error
import urllib.parse
import urllib.request

# IPv4 only: on the operator machine an IPv6 attempt can hang for ~16 s per request.
_orig_getaddrinfo = socket.getaddrinfo


def _ipv4_only(host, port, family=0, type=0, proto=0, flags=0):  # noqa: A002
    return _orig_getaddrinfo(host, port, socket.AF_INET, type, proto, flags)


socket.getaddrinfo = _ipv4_only

DEFAULT_ACCESS = "/Users/joshua/Peridot/secrets/spaces-access-key"
DEFAULT_SECRET = "/Users/joshua/Peridot/secrets/spaces-secret-key"


def read_secret_file(path: str) -> str:
    st = os.stat(path)
    if st.st_mode & (stat.S_IRWXG | stat.S_IRWXO):
        raise SystemExit("refusing %s: group or world accessible (chmod 600)" % os.path.basename(path))
    with open(path, "r", encoding="utf-8") as fh:
        value = fh.read().strip()
    if not value:
        raise SystemExit("empty credential file: %s" % os.path.basename(path))
    return value


def _hmac(key: bytes, msg: str) -> bytes:
    return hmac.new(key, msg.encode("utf-8"), hashlib.sha256).digest()


def sign_request(method: str, host: str, path: str, query: dict, headers: dict, payload: bytes,
                 access_key: str, secret_key: str, region: str, now: "datetime.datetime | None" = None) -> dict:
    """Return the headers (including Authorization) for an S3 SigV4 request. Pure function, unit tested."""
    now = now or datetime.datetime.utcnow()
    amzdate = now.strftime("%Y%m%dT%H%M%SZ")
    datestamp = now.strftime("%Y%m%d")
    payload_hash = hashlib.sha256(payload).hexdigest()
    hdrs = {k.lower(): str(v).strip() for k, v in headers.items()}
    hdrs["host"] = host
    hdrs["x-amz-date"] = amzdate
    hdrs["x-amz-content-sha256"] = payload_hash
    signed = sorted(hdrs)
    canonical_headers = "".join("%s:%s\n" % (k, hdrs[k]) for k in signed)
    signed_headers = ";".join(signed)
    cq = "&".join("%s=%s" % (urllib.parse.quote(str(k), safe="-_.~"), urllib.parse.quote(str(v), safe="-_.~"))
                  for k, v in sorted(query.items()))
    canonical_path = urllib.parse.quote(path, safe="/-_.~")
    canonical = "\n".join([method, canonical_path, cq, canonical_headers, signed_headers, payload_hash])
    scope = "%s/%s/s3/aws4_request" % (datestamp, region)
    to_sign = "\n".join(["AWS4-HMAC-SHA256", amzdate, scope, hashlib.sha256(canonical.encode("utf-8")).hexdigest()])
    k = _hmac(("AWS4" + secret_key).encode("utf-8"), datestamp)
    k = _hmac(k, region)
    k = _hmac(k, "s3")
    k = _hmac(k, "aws4_request")
    signature = hmac.new(k, to_sign.encode("utf-8"), hashlib.sha256).hexdigest()
    hdrs["authorization"] = "AWS4-HMAC-SHA256 Credential=%s/%s, SignedHeaders=%s, Signature=%s" % (
        access_key, scope, signed_headers, signature)
    return hdrs


class Spaces:
    def __init__(self, region: str, endpoint: str, access_key: str, secret_key: str):
        self.region = region
        self.endpoint = endpoint.rstrip("/")
        self.host = urllib.parse.urlparse(self.endpoint).netloc
        self._ak = access_key
        self._sk = secret_key

    def request(self, method, path, query=None, headers=None, body=b"", timeout=30):
        query = query or {}
        hdrs = sign_request(method, self.host, path, query, headers or {}, body, self._ak, self._sk, self.region)
        url = self.endpoint + urllib.parse.quote(path, safe="/-_.~")
        if query:
            url += "?" + "&".join("%s=%s" % (urllib.parse.quote(str(k), safe="-_.~"), urllib.parse.quote(str(v), safe="-_.~"))
                                   for k, v in sorted(query.items()))
        req = urllib.request.Request(url, data=body if method in ("PUT", "POST") else None, method=method)
        for k, v in hdrs.items():
            if k != "host":
                req.add_header(k, v)
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return r.status, dict(r.headers), r.read()
        except urllib.error.HTTPError as e:
            return e.code, dict(e.headers), e.read()


def _client() -> Spaces:
    region = os.environ.get("SPACES_REGION", "fra1")
    endpoint = os.environ.get("SPACES_ENDPOINT", "https://%s.digitaloceanspaces.com" % region)
    ak = read_secret_file(os.environ.get("SPACES_ACCESS_KEY_FILE", DEFAULT_ACCESS))
    sk = read_secret_file(os.environ.get("SPACES_SECRET_KEY_FILE", DEFAULT_SECRET))
    return Spaces(region, endpoint, ak, sk)


def _show(status, headers, body, limit=4000):
    print("HTTP %s" % status)
    for h in ("ETag", "Cache-Control", "Content-Type", "Content-Length", "x-amz-request-id"):
        for k, v in headers.items():
            if k.lower() == h.lower():
                print("%s: %s" % (h, v))
    if body:
        print(body.decode("utf-8", "replace")[:limit])


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("command", choices=["list-buckets", "head-bucket", "list", "head-object", "get-cors", "put-object", "put-cors"])
    ap.add_argument("--bucket")
    ap.add_argument("--prefix", default="")
    ap.add_argument("--key")
    ap.add_argument("--file")
    ap.add_argument("--acl", default=None)
    ap.add_argument("--cache-control", default=None)
    ap.add_argument("--content-type", default="application/json")
    a = ap.parse_args(argv)
    c = _client()
    if a.command == "list-buckets":
        s, h, b = c.request("GET", "/")
    elif a.command == "head-bucket":
        s, h, b = c.request("HEAD", "/" + a.bucket)
    elif a.command == "list":
        s, h, b = c.request("GET", "/" + a.bucket, {"list-type": "2", "prefix": a.prefix})
    elif a.command == "head-object":
        s, h, b = c.request("HEAD", "/%s/%s" % (a.bucket, a.key))
    elif a.command == "get-cors":
        s, h, b = c.request("GET", "/" + a.bucket, {"cors": ""})
    elif a.command == "put-object":
        with open(a.file, "rb") as fh:
            data = fh.read()
        hd = {"Content-Type": a.content_type}
        if a.acl:
            hd["x-amz-acl"] = a.acl
        if a.cache_control:
            hd["Cache-Control"] = a.cache_control
        s, h, b = c.request("PUT", "/%s/%s" % (a.bucket, a.key), {}, hd, data)
    elif a.command == "put-cors":
        with open(a.file, "rb") as fh:
            data = fh.read()
        import base64
        md5 = base64.b64encode(hashlib.md5(data).digest()).decode()
        s, h, b = c.request("PUT", "/" + a.bucket, {"cors": ""}, {"Content-MD5": md5, "Content-Type": "application/xml"}, data)
    _show(s, h, b)
    return 0 if 200 <= s < 300 else 1


if __name__ == "__main__":
    sys.exit(main())
