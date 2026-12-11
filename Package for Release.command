#!/bin/bash
# Double-click to build a clean FaceFloat.app + zip in dist/ (log in package.log).
cd "$(dirname "$0")"
set -o pipefail
if bash scripts/package.sh 2>&1 | tee package.log; then
  echo "PACKAGE OK" >> package.log
  open dist
else
  echo "PACKAGE FAILED" >> package.log
  echo "Packaging failed. See package.log."
fi
