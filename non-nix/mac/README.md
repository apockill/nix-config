# macOS Setup

1. Install Homebrew:

```sh
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
echo 'eval "$(/opt/homebrew/bin/brew shellenv)"' >> ~/.zprofile
eval "$(/opt/homebrew/bin/brew shellenv)"
```

2. Run the install script:

```sh
sh install.sh
```

3. Enable Accessibility for Hammerspoon (only manual GUI step):
   `System Settings -> Privacy & Security -> Accessibility -> Hammerspoon`

4. Reload Hammerspoon:

```sh
hs -c "hs.reload()"
```
