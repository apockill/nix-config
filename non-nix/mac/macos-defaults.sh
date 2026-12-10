#!/bin/sh
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
WALLPAPER="$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)/wallpapers/7680x2160-wallpaper.png"

# Mission Control / Spaces / Dock (required by PaperWM.spoon)
# Disable "Automatically rearrange Spaces based on most recent use"
defaults write com.apple.dock mru-spaces -bool false
# Auto-hide Dock with instant hover and snappy animation (reclaims full vertical height for PaperWM)
defaults write com.apple.dock autohide -bool true
defaults write com.apple.dock autohide-delay -float 0
defaults write com.apple.dock autohide-time-modifier -float 0.15
# Enable "Displays have separate Spaces"
defaults write com.apple.spaces spans-displays -bool false
# Disable macOS default Ctrl+Left/Right Space-switching shortcuts (IDs 79..82)
# and clear their keycodes (65535, 65535, 0) so Carbon RegisterEventHotKey
# releases Ctrl+Left/Right immediately without -9878 collisions.
for _hk_id in 79 80 81 82; do
  defaults write com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add "$_hk_id" '<dict><key>enabled</key><false/><key>value</key><dict><key>parameters</key><array><integer>65535</integer><integer>65535</integer><integer>0</integer></array><key>type</key><string>standard</string></dict></dict>'
done
# Bind native "Switch to Desktop 1..5" (symbolichotkeys 118..122) to Ctrl+Option+1..5
# (flags 262144 + 524288 = 786432) so Hammerspoon Cmd+1..5 relays directly to native
# Space slides without opening Mission Control.
defaults write com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add 118 '<dict><key>enabled</key><true/><key>value</key><dict><key>parameters</key><array><integer>49</integer><integer>18</integer><integer>786432</integer></array><key>type</key><string>standard</string></dict></dict>'
defaults write com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add 119 '<dict><key>enabled</key><true/><key>value</key><dict><key>parameters</key><array><integer>50</integer><integer>19</integer><integer>786432</integer></array><key>type</key><string>standard</string></dict></dict>'
defaults write com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add 120 '<dict><key>enabled</key><true/><key>value</key><dict><key>parameters</key><array><integer>51</integer><integer>20</integer><integer>786432</integer></array><key>type</key><string>standard</string></dict></dict>'
defaults write com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add 121 '<dict><key>enabled</key><true/><key>value</key><dict><key>parameters</key><array><integer>52</integer><integer>21</integer><integer>786432</integer></array><key>type</key><string>standard</string></dict></dict>'
defaults write com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add 122 '<dict><key>enabled</key><true/><key>value</key><dict><key>parameters</key><array><integer>53</integer><integer>23</integer><integer>786432</integer></array><key>type</key><string>standard</string></dict></dict>'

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

# Apply keyboard shortcut changes immediately and restart Dock / WindowManager
/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings -u
killall Dock
killall WindowManager 2>/dev/null || true
# Wait briefly for Dock to respawn so Hammerspoon's hs.spaces can bind cleanly on reload
sleep 2
osascript -e 'tell application "System Events" to set autohide of dock preferences to true' 2>/dev/null || true
