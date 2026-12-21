#!/bin/bash
set -e

# --- Variables ---
DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# --- symlink file mapping ---
source_files=(
  ".config/input-remapper-2/presets"
)

dest_paths=(
  "${HOME}/.config/input-remapper-2/presets"
)


echo "🚀 Starting to link configuration files..."

for i in "${!source_files[@]}"; do
  source_file="${DOTFILES_DIR}/${source_files[$i]}"
  dest_path="${dest_paths[$i]}"

  # Get the directory part of the destination path.
  dest_dir=$(dirname "$dest_path")

  # Create the destination directory if it doesn't already exist.
  # The -p flag ensures that parent directories are also created.
  echo "Ensuring directory exists: ${dest_dir}"
  mkdir -p "$dest_dir"

  # Create the symlink.
  # -s: create a symbolic link
  # -f: force (overwrite) if a symlink already exists at the destination.
  # -n: treat destination symlink to a directory as a normal file (avoid nesting).
  echo "Linking ${source_file} -> ${dest_path}"
  ln -sfn "$source_file" "$dest_path"
done

echo "✅ Done"

# --- Install apt dependencies ---
echo "🚀 Installing Apt Dependencies..."
bash "${DOTFILES_DIR}/install-apt-deps.sh"
echo "✅ Done"

# --- Install dconf config ---
echo "🚀 Applying Dconf Settings..."
TIMESTAMP=$(date +%F_%H-%M-%S)
dconf dump / > "${HOME}/.dconf-backup-${TIMESTAMP}.ini"
dconf load / < "${DOTFILES_DIR}/dconf_gnome_settings.conf"
dconf load / < "${DOTFILES_DIR}/dconf_paperwm_settings.conf"
dconf load / < "${DOTFILES_DIR}/dconf_switcher_settings.conf"
echo "✅ Done"



