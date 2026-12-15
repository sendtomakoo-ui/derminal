#!/usr/bin/env bash
# Installs the build toolchain DERMINAL needs into Z:/DEVTOOLS (no admin, no PATH edits).
# Flutter stable, Android cmdline-tools + SDK packages, Inno Setup 6 (per-user).
set -euo pipefail
T="Z:/DEVTOOLS"
mkdir -p "$T/dl"
cd "$T/dl"

if [ ! -x "$T/flutter/bin/flutter.bat" ]; then
  echo "== flutter: resolving current stable"
  curl -fsSL https://storage.googleapis.com/flutter_infra_release/releases/releases_windows.json -o releases.json
  ARCHIVE=$(python -I -c "import json;d=json.load(open('releases.json'));h=d['current_release']['stable'];print(next(r['archive'] for r in d['releases'] if r['hash']==h))")
  echo "   $ARCHIVE"
  curl -fSL "https://storage.googleapis.com/flutter_infra_release/releases/$ARCHIVE" -o flutter.zip
  unzip -q flutter.zip -d "$T"
fi

if [ ! -d "$T/android-sdk/cmdline-tools/latest" ]; then
  echo "== android cmdline-tools: resolving latest"
  curl -fsSL https://dl.google.com/android/repository/repository2-3.xml -o repo.xml
  URL=$(python -I -c "
import re
x=open('repo.xml',encoding='utf-8').read()
m=re.findall(r'<url>(commandlinetools-win-\d+_latest\.zip)</url>',x)
print(sorted(m)[-1])")
  echo "   $URL"
  curl -fSL "https://dl.google.com/android/repository/$URL" -o cmdline.zip
  rm -rf ctmp && unzip -q cmdline.zip -d ctmp
  mkdir -p "$T/android-sdk/cmdline-tools"
  mv ctmp/cmdline-tools "$T/android-sdk/cmdline-tools/latest"
fi

export ANDROID_HOME="$T/android-sdk"
SDKM="$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager.bat"
echo "== android packages"
yes | "$SDKM" --sdk_root="$ANDROID_HOME" --licenses > /dev/null || true
"$SDKM" --sdk_root="$ANDROID_HOME" "platform-tools" "platforms;android-36" "build-tools;36.0.0" "platforms;android-35" "build-tools;35.0.0"

if [ ! -x "$LOCALAPPDATA/Programs/Inno Setup 6/ISCC.exe" ]; then
  echo "== inno setup"
  curl -fSL https://jrsoftware.org/download.php/is.exe -o innosetup.exe
  ./innosetup.exe /VERYSILENT /SUPPRESSMSGBOXES /CURRENTUSER /NORESTART /SP- || echo "inno install exit $?"
fi

echo "== flutter config"
F="$T/flutter/bin/flutter.bat"
"$F" config --android-sdk "$ANDROID_HOME" --no-analytics
"$F" --disable-analytics || true
yes | "$F" doctor --android-licenses > /dev/null || true
"$F" doctor -v
echo "== DONE"
