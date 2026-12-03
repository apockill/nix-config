#!/bin/sh
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
WALLPAPER="$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)/wallpapers/7680x2160-wallpaper.png"

# Mission Control / Spaces (required by PaperWM.spoon)
# Disable "Automatically rearrange Spaces based on most recent use"
defaults write com.apple.dock mru-spaces -bool false
# Enable "Displays have separate Spaces"
defaults write com.apple.spaces spans-displays -bool false

# Disable macOS native drag-to-edge / Option-drag window snapping (fights PaperWM)
defaults write com.apple.WindowManager EnableTilingByEdgeDrag -bool false
defaults write com.apple.WindowManager EnableTopTilingByEdgeDrag -bool false
defaults write com.apple.WindowManager EnableTilingOptionAccelerator -bool false

# Trackpad: free 3-finger horizontal swipe for PaperWM, use 4-finger for Spaces
defaults write com.apple.AppleMultitouchTrackpad TrackpadThreeFingerHorizSwipeGesture -int 0
defaults write com.apple.AppleMultitouchTrackpad TrackpadFourFingerHorizSwipeGesture -int 2
defaults write com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadThreeFingerHorizSwipeGesture -int 0
defaults write com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadFourFingerHorizSwipeGesture -int 2
defaults -currentHost write NSGlobalDomain com.apple.trackpad.threeFingerHorizSwipeGesture -int 0
defaults -currentHost write NSGlobalDomain com.apple.trackpad.fourFingerHorizSwipeGesture -int 2

# UnnaturalScrollWheels: invert mouse wheel vertically (keep trackpad natural),
# disable sluggish mouse scroll acceleration, 3 lines per click, launch at login
defaults write com.theron.UnnaturalScrollWheels InvertVerticalScroll -bool true
defaults write com.theron.UnnaturalScrollWheels InvertHorizonalScroll -bool false
defaults write com.theron.UnnaturalScrollWheels DisableScrollAccel -bool true
defaults write com.theron.UnnaturalScrollWheels ScrollLines -int 3
defaults write com.theron.UnnaturalScrollWheels LaunchAtLogin -bool true
defaults write com.theron.UnnaturalScrollWheels ShowMenuBarIcon -bool true

# Wallpaper (sets all currently active desktops/displays)
if [ -f "$WALLPAPER" ]; then
  osascript -e "tell application \"System Events\" to tell every desktop to set picture to \"$WALLPAPER\""
fi

# Restart Dock / WindowManager so Spaces & tiling settings apply immediately
killall Dock
killall WindowManager 2>/dev/null || true
