# Checks a signature that image-signing.pub's key made for an installer, and prints the digest of the image it is for.
# cosign can't, as it takes no ML-DSA keys in such a bundle yet; Talos does, from 1.15 on.
import base64
import json
import re
import sys
from pathlib import Path

from cryptography.hazmat.primitives.asymmetric.mldsa import MLDSA87PublicKey
from cryptography.hazmat.primitives.serialization import load_pem_public_key

key = load_pem_public_key(Path(sys.argv[1]).read_bytes())
assert isinstance(key, MLDSA87PublicKey)
bundle = json.loads(Path(sys.argv[2]).read_bytes())
assert bundle["mediaType"] == "application/vnd.dev.sigstore.bundle.v0.3+json"
envelope = bundle["dsseEnvelope"]
assert envelope["payloadType"] == "application/vnd.in-toto+json"
payload = base64.b64decode(envelope["payload"])
[signature] = envelope["signatures"]
# what DSSE signs
kind = envelope["payloadType"].encode()
key.verify(base64.b64decode(signature["sig"]), b"DSSEv1 %d %s %d %s" % (len(kind), kind, len(payload), payload))
statement = json.loads(payload)
assert statement["predicateType"] == "https://sigstore.dev/cosign/sign/v1"
[subject] = statement["subject"]
digest = subject["digest"]["sha256"]
assert re.fullmatch("[0-9a-f]{64}", digest)
print(digest)
