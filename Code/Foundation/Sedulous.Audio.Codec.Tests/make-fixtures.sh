#!/usr/bin/env bash
# Makes Data/Tests/Audio's fixtures: a quarter second of a 440 Hz tone at half amplitude, mono,
# 22050 Hz, in each container a cooked clip may keep. Generated here, so they carry no licence of
# anyone else's. Needs ffmpeg (with libvorbis and libmp3lame).
set -euo pipefail
out="$(cd "$(dirname "$0")/../../.." && pwd)/Data/Tests/Audio"
mkdir -p "$out"
tone=(-f lavfi -i "aevalsrc=0.5*sin(2*PI*440*t):s=22050:d=0.25" -ac 1 -map_metadata -1 -fflags +bitexact)
ffmpeg -y -loglevel error "${tone[@]}" -c:a pcm_s16le "$out/tone.wav"
ffmpeg -y -loglevel error "${tone[@]}" -c:a flac "$out/tone.flac"
ffmpeg -y -loglevel error "${tone[@]}" -c:a libvorbis -q:a 4 "$out/tone.ogg"
ffmpeg -y -loglevel error "${tone[@]}" -c:a libmp3lame -b:a 64k "$out/tone.mp3"
