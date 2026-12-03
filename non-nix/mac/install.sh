#!/bin/sh
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"

# Ensure Homebrew is on PATH (Apple Silicon default prefix)
if [ -x /opt/homebrew/bin/brew ]; then
  eval "$(/opt/homebrew/bin/brew shellenv)"
fi

echo "Installing Homebrew packages..."
brew bundle --file="$SCRIPT_DIR/Brewfile"

echo "Installing PaperWM.spoon..."
mkdir -p "$HOME/.hammerspoon/Spoons"
if [ ! -d "$HOME/.hammerspoon/Spoons/PaperWM.spoon" ]; then
  git clone https://github.com/mogenson/PaperWM.spoon.git "$HOME/.hammerspoon/Spoons/PaperWM.spoon"
else
  echo "PaperWM.spoon already present, skipping clone."
fi

echo "Linking Hammerspoon config..."
ln -sfn "$SCRIPT_DIR/hammerspoon/init.lua" "$HOME/.hammerspoon/init.lua"
ln -sfn "$SCRIPT_DIR/wallpaper/desktop_live.lua" "$HOME/.hammerspoon/desktop_live.lua"

echo "Linking Karabiner-Elements config..."
mkdir -p "$HOME/.config/karabiner"
ln -sfn "$SCRIPT_DIR/karabiner/karabiner.json" "$HOME/.config/karabiner/karabiner.json"

echo "Applying macOS defaults..."
sh "$SCRIPT_DIR/macos-defaults.sh"

echo "Launching Hammerspoon..."
open /Applications/Hammerspoon.app

if [ -d /Applications/UnnaturalScrollWheels.app ]; then
  echo "Launching UnnaturalScrollWheels..."
  open -g /Applications/UnnaturalScrollWheels.app
fi

if command -v hs >/dev/null 2>&1; then
  hs -c "hs.reload()" 2>/dev/null || true
fi

echo "Done. On a new Mac, enable Accessibility for Hammerspoon in:"
echo "  System Settings -> Privacy & Security -> Accessibility"
echo "Then run: hs -c \"hs.reload()\""
