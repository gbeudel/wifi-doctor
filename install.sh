#!/bin/sh
# Builds wifi-doctor and links it into a folder on your PATH, ~/.local/bin unless you name another.
set -e
cd "$(dirname "$0")"
bin=${1:-$HOME/.local/bin}
link=$bin/wifi-doctor
if [ -e "$link" ] && [ ! -L "$link" ]; then
    echo "$link already exists and is not a link, so it was left alone." >&2
    exit 1
fi
./build.sh
mkdir -p "$bin"
ln -sf "$(pwd)/wifi-doctor" "$link"
echo "linked $link"
case ":$PATH:" in
    *":$bin:"*) echo "Run it with: wifi-doctor" ;;
    *) echo "$bin is not on your PATH yet. Add this line to ~/.zshrc and open a new terminal:"
       echo "  export PATH=\"$bin:\$PATH\"" ;;
esac
