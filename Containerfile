# ~/dev/ai/aibox-image/Containerfile
# Base image for running Claude Code inside an aibox container.
#
# Build with (so the container user matches your Mac user and can
# read AND write the shared folder):
#   aibox-build --build-arg UID=$(id -u)

FROM node:24-slim

# Match the container user to your Mac user. Without this, the shared
# folder (~/dev/ai/volumes/<name>) would be owned by your Mac UID and a
# fixed container UID could only read it, not write to it.
# (Only the UID matters for file ownership; the GID is auto-assigned,
#  because the Mac's GID e.g. 20 collides with an existing group in the image.)
ARG UID=1000

# Tools Claude Code (and you) will want
RUN apt-get update && apt-get install -y --no-install-recommends \
        git ca-certificates curl bash \
    && rm -rf /var/lib/apt/lists/*

# Claude Code CLI
RUN npm install -g @anthropic-ai/claude-code

# Non-root user (UID matches the host; GID auto-assigned)
RUN useradd -u "$UID" -m -s /bin/bash dev

# Bake in global skills/subagents (available in every box)
COPY claude-config/ /home/dev/.claude/
RUN chown -R dev:dev /home/dev/.claude

# aibox-enter reads this label to run as 'dev' (and -r to drop to root)
LABEL aibox.user=dev

# The shared folder is mounted here by aibox; this is where your repos live
WORKDIR /host-share
USER dev
