#!/bin/bash
# Double-click to build Sift and open it.
cd "$(dirname "$0")"
bash build.sh && open /Applications/Sift.app
