#!/bin/bash
# Double-click to build FaceFloat.app and launch it.
cd "$(dirname "$0")"
set -o pipefail
echo "Building FaceFloat… (first build takes a minute)"
if bash scripts/build_app.sh 2>&1 | tee build.log; then
  echo "BUILD OK" >> build.log
  pkill -x FaceFloat && sleep 1
  open FaceFloat.app
  echo "Launched. Look for the FaceFloat icon in your menu bar."
else
  echo "BUILD FAILED" >> build.log
  echo "Build failed. See build.log."
fi
