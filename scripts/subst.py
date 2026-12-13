#!/usr/bin/env python3
"""Replace ${NAME} in a manifest with the environment variable NAME.

Like envsubst, but stops with an error when a variable is unset or empty, instead of silently
writing a blank image name or queue URL into the cluster.
Usage: scripts/subst.py k8s/10-api.yaml | kubectl apply -f -
"""
import os
import re
import sys

text = open(sys.argv[1]).read()
missing = sorted({m for m in re.findall(r"\$\{([A-Z0-9_]+)\}", text) if not os.environ.get(m)})
if missing:
    sys.exit(f"{sys.argv[1]}: unset variables: {', '.join(missing)}")
sys.stdout.write(re.sub(r"\$\{([A-Z0-9_]+)\}", lambda m: os.environ[m.group(1)], text))
