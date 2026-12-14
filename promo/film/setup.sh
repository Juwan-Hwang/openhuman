#!/bin/sh
# One-time setup of a film workspace (run from the folder that holds film/, render_film.py, music.py ...).
# Installs Python deps + Chromium, three.js r170, the fonts, and earshot @ 925ebe5. Safe to re-run.
set -e
cd "$(dirname "$0")"
pip install -q -r requirements.txt
python3 -m playwright install --with-deps chromium || python3 -m playwright install chromium
[ -d film/node_modules/three ] || npm install --silent --no-save --prefix film three@0.170.0
mkdir -p film/fonts
# PingFang SF (the user's merged CJK+Latin face; personal, non-commercial use only — see its NOTICE). Not redistributed here.
[ -f film/fonts/PingFangSF.ttf ] || curl -fsSL -o film/fonts/PingFangSF.ttf \
  https://github.com/Juwan-Hwang/PingFang-SF/releases/download/v1.2.0/PingFang-SF-Medium.ttf
# JetBrains Mono (OFL-1.1) full TTFs: the latin-only web subsets lack box-drawing glyphs that TUIs print
if [ ! -f film/fonts/JetBrainsMono-Regular.ttf ]; then
  curl -fsSL -o /workspace/tools/jbm.zip https://github.com/JetBrains/JetBrainsMono/releases/download/v2.304/JetBrainsMono-2.304.zip
  python3 -c "import zipfile;z=zipfile.ZipFile('/workspace/tools/jbm.zip');[open('film/fonts/'+n.split('/')[-1],'wb').write(z.read(n)) for n in z.namelist() if n.endswith(('ttf/JetBrainsMono-Regular.ttf','ttf/JetBrainsMono-Bold.ttf'))]"
fi
if [ ! -d repos/earshot ]; then
  git clone -q https://github.com/Leonxlnx/earshot repos/earshot
  git -C repos/earshot checkout -q 925ebe56a1b755e5d354ab642bb8f344440cfa9c
fi
pip install -q --no-deps -e repos/earshot
echo "setup ok — start the server with: python3 -m http.server 8777 --directory film"
