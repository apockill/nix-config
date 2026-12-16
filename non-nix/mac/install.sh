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
ln -sfn "$SCRIPT_DIR/hammerspoon/config.lua" "$HOME/.hammerspoon/config.lua"
ln -sfn "$SCRIPT_DIR/hammerspoon/lib" "$HOME/.hammerspoon/lib"
ln -sfn "$SCRIPT_DIR/wallpaper/desktop_live.lua" "$HOME/.hammerspoon/desktop_live.lua"
rm -f "$HOME/.hammerspoon/linux_keys.lua"

echo "Applying macOS defaults..."
sh "$SCRIPT_DIR/macos-defaults.sh"

add_login_item() {
  _item_name="$1"
  _item_path="$2"
  osascript -e "tell application \"System Events\" to if not (exists login item \"$_item_name\") then make login item at end with properties {path:\"$_item_path\", hidden:true}" >/dev/null 2>&1 || true
}

echo "Launching Hammerspoon..."
add_login_item "Hammerspoon" "/Applications/Hammerspoon.app"
open /Applications/Hammerspoon.app

if [ -d /Applications/UnnaturalScrollWheels.app ]; then
  echo "Launching UnnaturalScrollWheels..."
  add_login_item "UnnaturalScrollWheels" "/Applications/UnnaturalScrollWheels.app"
  open -g /Applications/UnnaturalScrollWheels.app
fi

if command -v hs >/dev/null 2>&1; then
  hs -c "hs.reload()" 2>/dev/null || true
fi

echo "Done. On a new Mac, enable Accessibility for Hammerspoon in:"
echo "  System Settings -> Privacy & Security -> Accessibility"
echo "Then run: hs -c \"hs.reload()\""
