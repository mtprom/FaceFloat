#!/bin/bash
# Clears FaceFloat's stale Screen Recording entry (each rebuild changes its signature),
# then relaunches it so macOS asks again.
cd "$(dirname "$0")"
pkill -x FaceFloat && sleep 1
tccutil reset ScreenCapture local.facefloat
open FaceFloat.app
echo "Allow FaceFloat when macOS asks, then double-click 'Relaunch FaceFloat'."
