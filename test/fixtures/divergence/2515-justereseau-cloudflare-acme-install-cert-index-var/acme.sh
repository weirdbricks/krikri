#!/bin/sh
# Stand-in for the acme.sh the role clones and runs. The round's real one
# refused this argv because it was handed a certificate DOMAIN where
# --install-cert wants a cert NAME, and the role's failed_when: then failed the
# item; this keeps that failure (same rc, same two stderr lines) without a
# network clone.
echo "[ERROR] The domain is not a cert name. You must use the cert name to specify the cert to install." >&2
echo "[ERROR] Cannot find path under the acme.sh home directory." >&2
exit 1
