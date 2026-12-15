#!/usr/bin/env bash
# Install stable Flutter and the Android SDK in Z:/DEVTOOLS. Install Inno Setup 6 for the current user.
# Setup needs no admin rights and does not change PATH.
set -euo pipefail
T="Z:/DEVTOOLS"
mkdir -p "$T/dl"
cd "$T/dl"

if [ ! -x "$T/flutter/bin/flutter.bat" ]; then
  echo "Setup will download the current stable Flutter release."
  curl -fsSL https://storage.googleapis.com/flutter_infra_release/releases/releases_windows.json -o releases.json
  ARCHIVE=$(python -I -c "import json;d=json.load(open('releases.json'));h=d['current_release']['stable'];print(next(r['archive'] for r in d['releases'] if r['hash']==h))")
  echo "   $ARCHIVE"
  curl -fSL "https://storage.googleapis.com/flutter_infra_release/releases/$ARCHIVE" -o flutter.zip
  unzip -q flutter.zip -d "$T"
fi

if [ ! -d "$T/android-sdk/cmdline-tools/latest" ]; then
  echo "Setup will download the latest Android command-line tools."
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
echo "Setup will install the Android SDK packages."
yes | "$SDKM" --sdk_root="$ANDROID_HOME" --licenses > /dev/null || true
"$SDKM" --sdk_root="$ANDROID_HOME" "platform-tools" "platforms;android-36" "build-tools;36.0.0" "platforms;android-35" "build-tools;35.0.0"

if [ ! -x "$LOCALAPPDATA/Programs/Inno Setup 6/ISCC.exe" ]; then
  echo "The Inno Setup installer will run for the current user."
  curl -fSL https://jrsoftware.org/download.php/is.exe -o innosetup.exe
  ./innosetup.exe /VERYSILENT /SUPPRESSMSGBOXES /CURRENTUSER /NORESTART /SP- || echo "The Inno Setup installer exited with code $?."
fi

echo "Setup will configure Flutter to use the Android SDK."
F="$T/flutter/bin/flutter.bat"
"$F" config --android-sdk "$ANDROID_HOME" --no-analytics
"$F" --disable-analytics || true
yes | "$F" doctor --android-licenses > /dev/null || true
"$F" doctor -v
echo "Toolchain setup finished."
