#!/bin/bash
# Quits FaceFloat if it's running and opens it again (needed after granting Screen Recording).
cd "$(dirname "$0")"
pkill -x FaceFloat && sleep 1
open FaceFloat.app
echo "FaceFloat relaunched. You can close this window."
