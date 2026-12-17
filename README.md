# aibox – Claude Code in Docker containers (macOS)

`aibox` is a small "container fleet manager" written as a [fish](https://fishshell.com/)
script. It runs **Claude Code** inside isolated Docker containers so you can work on
**multiple repositories in parallel**, each with its own Claude Code instance, its own
filesystem, and its own authentication.

Each **box** (a named container) gets:
- its own container (own filesystem, own Claude Code instance & auth),
- its own shared folder on the Mac (`<AIBOX_VOL_ROOT>/<name>`),
- its own set of automatically allocated host ports.

> **Platform:** macOS (Docker Desktop). Apple Silicon is supported – the base image
> has an `arm64` build.

**Thanks to @marwyg for providing the inital Linux/Podman version of aibox.fish**

---

## Table of contents

- [Requirements](#requirements)
- [Installation](#installation)
- [Quick start](#quick-start)
- [Commands](#commands)
- [How it works](#how-it-works)
- [What Claude Code can access – and what is protected](#what-claude-code-can-access--and-what-is-protected)
- [Skills and Subagents](#skills-and-subagents)
- [Preserving sessions (full chat history)](#preserving-sessions-full-chat-history)
- [Authentication (the browser problem)](#authentication-the-browser-problem)
- [Configuration](#configuration)
- [Running multiple repos in parallel](#running-multiple-repos-in-parallel)
- [Troubleshooting](#troubleshooting)

## Requirements

- [fish](https://fishshell.com/) (`brew install fish`)
- [Docker Desktop](https://www.docker.com/products/docker-desktop/) running

## Installation

```sh
# 1. Put the script where fish auto-loads it
mkdir -p ~/.config/fish/conf.d
cp aibox.fish ~/.config/fish/conf.d/

# 2. Create the base-image folder and put the Containerfile + skills there
mkdir -p ~/dev/ai/aibox-image
cp Containerfile ~/dev/ai/aibox-image/
cp -R claude-config ~/dev/ai/aibox-image/   # global skills/subagents (baked into the image)

# 3. (Optional) create your own config with overrides
mkdir -p ~/.config/aibox
cp config.example.fish ~/.config/aibox/config.fish
#    ...edit ~/.config/aibox/config.fish to taste...

# 4. Load it in your current shell (or open a new terminal)
source ~/.config/fish/conf.d/aibox.fish
```

> The default paths point at `~/dev/ai/...`. Change them in
> `~/.config/aibox/config.fish` (see [Configuration](#configuration)).

## Quick start

```sh
# 1. Build the base image (with your Mac UID, so file permissions work)
aibox-build --build-arg UID=$(id -u)

# 2. Create a box (one per repo is the cleanest model)
aibox-create mybox

# 3. Clone your repo into the box's shared folder (on your Mac)
git clone <url> ~/dev/ai/volumes/mybox/

# 4. Authenticate Claude Code (paste-code flow – see below)
aibox-login mybox

# 5. Save the logged-in state
aibox-snapshot mybox

# 6. Start Claude Code (starts in /host-share, where your repo is)
aibox-enter mybox claude
```

## Commands

| Command | Description |
|---|---|
| `aibox-build [args]` | Build the base image from `Containerfile` (extra args → `docker build`) |
| `aibox-create NAME [SHARE_DIR]` | Create a box. Flags: `-i` image, `-p` number of ports, `-l/--lan` (LAN exposure), `-m` memory, `-c` CPUs, `-D` device |
| `aibox-enter [-r] NAME [CMD...]` | Enter the box (run `CMD` or get an interactive shell). `-r` = root |
| `aibox-login NAME` | Run the Claude Code OAuth login (paste-code flow) in the box |
| `aibox-resume NAME` | Resume the last Claude Code conversation in the box (`claude --continue`) |
| `aibox-snapshot NAME [-d]` | Commit the container as `localhost/aibox:NAME`; previous becomes `NAME-old`; `-d` deletes the old one |
| `aibox-restore NAME [-o] [-y]` | Recreate the box from its snapshot (`-o` = the previous one) |
| `aibox-ls` | List boxes + snapshots |
| `aibox-rm NAME [-y]` | Delete container, snapshots & config (the shared folder is kept) |

Tab-completion for box names is built in for `aibox-enter`, `aibox-login`,
`aibox-snapshot`, `aibox-restore`, and `aibox-rm`.

## How it works

- **Shared folder.** Each box mounts its shared folder at `/host-share` inside the
  container (and uses it as the working directory). Clone your repo into the shared
  folder on the Mac and it appears in the container automatically. Anything Claude Code
  writes goes straight back to your Mac.
- **Snapshots.** `aibox-snapshot` runs `docker commit`, baking the whole container
  filesystem (including Claude Code's auth) into an image. `aibox-restore` rebuilds the
  box from that image. This is how you preserve installed packages and your login.
- **Safety.** `__aibox_check_share` refuses to mount anything outside `$HOME`, any
  system directory, or a hidden directory (e.g. `~/.ssh`), so you can't accidentally
  leak sensitive files into a container. See [What Claude Code can access](#what-claude-code-can-access--what-is-protected).
- **Verbosity.** Every important `docker` call goes through the `__aibox_docker`
  helper, which prints the real Docker error instead of failing silently.

## What Claude Code can access – and what is protected

By default, a container sees **only** the single shared folder you created for that box.
Everything else on your Mac is simply not mounted, so it is out of reach.

### What Claude Code can access

| Resource | How | Notes |
|---|---|---|
| The box's shared folder | mounted **read-write** at `/host-share` | this is your repo; edits go straight back to your Mac |
| Outbound internet | Docker's default network | needed for the Anthropic API, `npm`, `git`, etc. |
| Its own container filesystem | `/home/dev`, installed tools | **ephemeral** – lost on `aibox-rm`, preserved by `aibox-snapshot` |
| The allocated host ports | bound to `127.0.0.1` by default | only reachable from your Mac unless you pass `--lan` |

### What is protected

The rest of your Mac is **not** in the container. On top of that, the `__aibox_check_share`
guard actively **refuses** to mount any of the following as a shared folder, so you can't
accidentally expose them:

- the filesystem root `/`,
- system directories (`/etc`, `/usr`, `/var`, `/opt`, `/tmp`, …),
- your home directory `$HOME` itself,
- any **parent** of `$HOME` (e.g. `/Users`),
- any **hidden** directory under `$HOME` (e.g. `~/.ssh`, `~/.config`, `~/.aws`, `~/.gnupg`).

In practice this means Claude Code in a box **cannot** reach your SSH keys, cloud
credentials, dotfiles, or any other project – only the one folder you deliberately
shared with that box.

> [!NOTE]
> The guard protects the *mount* step. Inside the container, Claude Code still has full
> control of the container's own (ephemeral) filesystem and outbound network access –
> that is the intended, isolated sandbox.

## Skills and Subagents

Claude Code can be extended with **skills** (reusable prompts invoked with `/name`
or auto-invoked) and **subagents** (specialized agents with their own tools and
context). You can add them at three scopes, and they **combine** — Claude Code
discovers them from all locations simultaneously.

### Where to put them

| Scope | Location | Persists? | Use when… |
|---|---|---|---|
| **Per-repo** | `<repo>/.claude/skills/` or `.claude/agents/` (in the shared folder) | ✅ Always (it's on your Mac) | Project-specific workflows, team-shared |
| **Per-box** | `~/.claude/skills/` or `~/.claude/agents/` (inside the container) | ⚠️ Only with `aibox-snapshot` | Personal tools across all repos in one box |
| **Global (all boxes)** | Baked into the image via `claude-config/` | ✅ In the image | Tools you want everywhere, rarely change |

> **Priority:** if a skill/subagent has the same `name` in multiple locations, the
> **per-repo** version wins (highest priority), then per-box, then global.

### Global skills (baked into the image)

The `claude-config/` folder in this repo is copied into every container at build time.
Add your own files here, then rebuild:
```sh
aibox-build --build-arg UID=$(id -u)
```

Every new box gets them automatically. (Existing boxes need `aibox-rm` + `aibox-create`
to pick up the new image.)

#### Skills bundled in this repo

These skills ship in `claude-config/skills/` and are available in every box.

| Skill | Description | User-invoked |
|---|---|---|
| [`/codebase-design`](claude-config/skills/codebase-design/SKILL.md) | Shared vocabulary for designing deep modules — interfaces, seams, testability, AI-navigability. | No |
| [`/deploy-check`](claude-config/skills/deploy-check/SKILL.md) | Verify deployment configuration before pushing changes or a release. | No |
| [`/domain-modeling`](claude-config/skills/domain-modeling/SKILL.md) | Build and sharpen a project's domain model — terminology, `GLOSSARY.md`, ADRs. | No |
| [`/grill-me`](claude-config/skills/grill-me/SKILL.md) | A relentless interview to sharpen a plan or design. | Yes |
| [`/grill-with-docs`](claude-config/skills/grill-with-docs/SKILL.md) | A relentless interview to sharpen a plan or design, creating docs (ADRs, glossary) as you go. | Yes |
| [`/grilling`](claude-config/skills/grilling/SKILL.md) | Grill the user relentlessly about a plan, decision, or idea to stress-test their thinking. | No |
| [`/improve-codebase-architecture`](claude-config/skills/improve-codebase-architecture/SKILL.md) | Scan a codebase for deepening opportunities, present them as an HTML report, then grill through your pick. | Yes |

> Skills marked **Yes** in *User-invoked* have `disable-model-invocation: true` — Claude
> won't trigger them on its own; you run them by typing the `/name`.

#### Subagents bundled in this repo

| Subagent | Description |
|---|---|
| [`lint-runner`](claude-config/agents/lint-runner.md) | Runs the project's linters/formatters and reports issues by severity. |

### Per-repo skills (in the shared folder)

Create a `.claude/` directory in your repo (on your Mac, in the shared folder):

```sh
mkdir -p ~/dev/ai/volumes/mybox/.claude/skills/my-skill
mkdir -p ~/dev/ai/volumes/mybox/.claude/agents
```

**Skill** — `.claude/skills/review/SKILL.md`:
```markdown
---
name: review
description: Review the current diff for bugs and style issues.
when_to_use: When the user asks to review code or a pull request.
---

Review the changes in the current branch against main.
Focus on:
1. Logic errors and edge cases
2. Security issues
3. Style consistency with the project's conventions
```

> **Frontmatter fields:** `name` (optional, defaults to the folder name) and
> `description` (the main trigger signal — Claude matches on this to decide when to
> load the skill) are part of the open Agent Skills standard. `when_to_use` is a
> **Claude Code extension** that adds extra trigger context; it's not in the open
> standard and older Claude Code versions may ignore it. If in doubt, fold the
> "when to use" phrasing into `description` (e.g. `… Use when the user asks to
> review code.`), which works everywhere.

**Subagent** — `.claude/agents/test-runner.md`:
```markdown
---
name: test-runner
description: Run tests and report failures. Use when the user asks to run tests.
tools: Bash, Read, Grep
---

You are a test runner. Run the project's test suite,
summarize pass/fail counts, and for each failure show
the relevant assertion and file/line.
```

These are version-controlled with your repo and available in the container
automatically (no snapshot needed, they survive `aibox-rm`).

### Per-box skills (global inside one container)

For tools you want across all repos in a single box (but not in every box):

```sh
aibox-enter mybox sh -c 'mkdir -p /home/dev/.claude/skills/my-tool'
# ... write the SKILL.md ...
aibox-snapshot mybox   # save it!
```

Or just ask Claude Code inside the box:
```
"create a skill called 'db-migrate' that checks migration order before applying"
```

### Installing skills from [skills.sh](https://www.skills.sh)

The [`skills` CLI](https://www.skills.sh/docs/cli) (`npx skills`) installs skills from
GitHub or skills.sh into a `.claude/skills/` folder on the machine you run it on.
**Run it on your Mac** (so the skill lands in the shared folder or `claude-config/`
rather than the container's ephemeral filesystem), pointing it at the place you want
the skill to live. (The CLI needs Node ≥ 22.20 — the image's `node:24-slim` base
satisfies this, but running it inside the container would only write to that box's
throwaway filesystem.)

**Per-repo (easiest):** install into the box's shared folder. The skill lands in your
repo's `.claude/skills/` and is visible in the container automatically — no rebuild,
no snapshot, and it's version-controlled with your code:

```sh
cd ~/dev/ai/volumes/mybox
npx skills add https://github.com/mattpocock/skills --skill grill-me -a claude-code -y
```

- `-a claude-code` targets Claude Code (writes to `.claude/skills/`).
- `-y` skips the confirmation prompts.

**Global (every box):** install into the `claude-config/` folder that gets baked into
the image, then rebuild:

```sh
cd ~/dev/ai/aibox-image
npx skills add https://github.com/mattpocock/skills --skill grill-me -a claude-code -y
cp -R .claude/skills/grill-me claude-config/skills/
rm -rf .claude .agents skills-lock.json   # clean up the CLI's temp files
aibox-build --build-arg UID=$(id -u)
```

> **Tip:** `npx skills add <repo> --list` previews a repo's skills before installing,
> and `npx skills find` searches skills.sh.

### Using them

Inside Claude Code:
```
/review              # invoke a skill by name
"run the tests"      # Claude auto-delegates to the test-runner subagent
```

## Preserving sessions (full chat history)

Claude Code stores its conversation history in `~/.claude/projects/` inside the
container's filesystem. As long as that filesystem is preserved, you can resume the
exact same conversation.

### While the container is still running

The session is already there. Just resume it:

```sh
aibox-resume mybox
```

- `aibox-resume` runs `claude --continue` – resumes the **most recent** conversation.
- For a picker of **all** previous sessions: `aibox-enter mybox claude --resume`.

### After `aibox-rm` (container destroyed)

The container's filesystem is gone, so you need a snapshot:

```sh
# Before destroying the box:
aibox-snapshot mybox          # docker commit → bakes ~/.claude/ (incl. chat history)

# Later, recreate the box:
aibox-restore mybox           # docker run from the snapshot image

# Resume the conversation:
aibox-resume mybox
```

> [!IMPORTANT]
> Without a snapshot, the session is lost when the container is removed. Run
> `aibox-snapshot` whenever you're about to `aibox-rm` or at a good stopping point.

## Authentication (the browser problem)

The container is **headless** – it has no display and no browser. And the usual OAuth
redirect fails, because Claude Code's callback server listens on `localhost` *inside*
the container while your browser is on the Mac; the redirect can't cross that boundary.

Claude Code (v2.1.126+) handles this with a **paste-code flow**. Use the helper:

```sh
aibox-login mybox
```

1. It prints an OAuth URL (or press **`c`** to copy it).
2. Open that URL in your **Mac's** browser and sign in / authorize.
3. Because the redirect can't reach the container, the browser shows a **login code**
   instead of completing automatically.
4. **Paste that code** back into the terminal at the `Paste code here if prompted`
   prompt.

That writes `~/.claude/.credentials.json` inside the container. **Then run
`aibox-snapshot mybox`** so the login survives a restore.

> **Skip the browser entirely:** set `ANTHROPIC_API_KEY` (a Console key) or
> `CLAUDE_CODE_OAUTH_TOKEN` (from `claude setup-token`, needs a Pro/Max/Team/Enterprise
> plan) and Claude Code skips OAuth.

## Configuration

All settings live in two places:

| File | Purpose |
|---|---|
| `~/.config/fish/conf.d/aibox.fish` | the script + **default** settings (top of file) |
| `~/.config/aibox/config.fish` | **your overrides** – sourced after the defaults, so anything you set here wins |

Edit `~/.config/aibox/config.fish` (see `config.example.fish` in this repo) to change
paths or any other setting, then `source ~/.config/fish/conf.d/aibox.fish`.

| Variable | Default | Description |
|---|---|---|
| `AIBOX_REPO` | `localhost/aibox` | image namespace for snapshots |
| `AIBOX_VOL_ROOT` | `~/dev/ai/volumes` | where shared folders are created |
| `AIBOX_CONF_DIR` | `~/.config/aibox` | per-box `.conf` files + `config.fish` |
| `AIBOX_IMAGE_DIR` | `~/dev/ai/aibox-image` | where the `Containerfile` lives |
| `AIBOX_BASE_IMAGE` | `localhost/aibox-base:latest` | name of the built base image |
| `AIBOX_PORT_BASE` | `20000` | first host port to try |
| `AIBOX_SHM` | `8g` | `/dev/shm` size |

> The shared-folder path must be **under `$HOME`** and not a hidden directory.

## Running multiple repos in parallel

Simply create one box per repo:

```sh
aibox-create repoA
aibox-create repoB
aibox-enter repoA claude   # Terminal 1
aibox-enter repoB claude   # Terminal 2
```

Each box is fully isolated. The only shared resource is your Mac's CPU/RAM – optionally
set `-m`/`-c` per box to prevent one from hogging everything.

## Troubleshooting

- **"container already exists"** after `aibox-rm` – check `docker ps -a --filter name=NAME`;
  if still there, remove manually: `docker rm -f NAME`.
- **Repo not visible in the container** – the config file `~/.config/aibox/NAME.conf`
  shows the exact shared path (`share=…`); make sure `AIBOX_VOL_ROOT` matches where you
  cloned the repo.
- **Permission denied in the container** – rebuild with your Mac UID:
  `aibox-build --build-arg UID=$(id -u)`.
- **Can't select text in Claude Code** – the container sets a UTF-8 locale
  (`LANG=C.UTF-8`); if selection still fails in your terminal, hold **Option (⌥)** and
  drag, or ask Claude Code to write what you want to a file in `/host-share`.
- **Reload after editing the script** – `source ~/.config/fish/conf.d/aibox.fish`.
