# config.example.fish
# ─────────────────────────────────────────────────────────────
# Example user configuration for aibox.
#
# Install by copying to:  ~/.config/aibox/config.fish
#   mkdir -p ~/.config/aibox
#   cp config.example.fish ~/.config/aibox/config.fish
#
# aibox.fish sources this file AFTER its built-in defaults, so any
# variable you set here overrides the default. Full fish syntax is
# available (paths with spaces, ~ expansion, references to other
# variables, conditionals, ...).
#
# Uncomment / edit only what you need.
# ─────────────────────────────────────────────────────────────

# Where each box's shared folder (your code) is created:
#   <AIBOX_VOL_ROOT>/<box-name>
set -g AIBOX_VOL_ROOT      ~/dev/ai/volumes

# Where the Containerfile (base image) lives:
set -g AIBOX_IMAGE_DIR     ~/dev/ai/aibox-image

# Image namespace where snapshots are stored:
#   <AIBOX_REPO>:<box-name>
# set -g AIBOX_REPO          localhost/aibox

# Name of the built base image (used by aibox-create by default):
# set -g AIBOX_BASE_IMAGE    localhost/aibox-base:latest

# First host port the auto-allocator tries (it picks N free ports from here):
# set -g AIBOX_PORT_BASE     20000

# /dev/shm size inside each container (raise for PyTorch DataLoader workers):
# set -g AIBOX_SHM           8g
