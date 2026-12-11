#!/usr/bin/env bash
set -euo pipefail
PUKEY_WINDOWS_SOURCE_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
PUKEY_CXX="${PUKEY_CXX:-x86_64-w64-mingw32-g++}"
PUKEY_WINDRES="${PUKEY_WINDRES:-x86_64-w64-mingw32-windres}"
cd "$PUKEY_WINDOWS_SOURCE_DIR"
mkdir -p build dist
"$PUKEY_WINDRES" -i TrainerWin.rc -o build/TrainerWin.res.o -O coff
"$PUKEY_CXX" -std=c++17 -O2 -Wall -Wextra -Werror -pedantic \
  -DUNICODE -D_UNICODE -D_WIN32_WINNT=0x0A00 -finput-charset=UTF-8 -fexec-charset=UTF-8 \
  -municode -mwindows -static -static-libgcc -static-libstdc++ \
  TrainerWin.cpp build/TrainerWin.res.o -o dist/PukeyGoddessTrainer.exe \
  -lcomctl32 -lshell32 -luser32 -lgdi32 -lole32 -ldwmapi -lwindowscodecs -luuid -luxtheme
cp vendor/nlohmann/LICENSE.MIT dist/LICENSE-nlohmann-json.txt
echo "Built $PUKEY_WINDOWS_SOURCE_DIR/dist/PukeyGoddessTrainer.exe"
