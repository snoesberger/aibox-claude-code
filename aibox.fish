# ~/.config/fish/conf.d/aibox.fish
# Isolated AI dev containers with Docker (adapted for macOS).
#
# macOS notes vs. the original Linux/Podman script:
#   * docker (Docker Desktop) is used instead of podman
#   * port scan uses `netstat` (no `ss` on macOS)
#   * no --userns keep-id (not supported in the macOS VM)
#   * no --ulimit host / no --systemd (Podman-only flags)
#   * no GPU passthrough (Apple GPU/MPS is not exposed via --device)
#
# Verbosity: every important docker call goes through __aibox_docker,
# which surfaces the real docker error instead of hiding it.

# ───────────── settings (edit here) ─────────────
set -g AIBOX_REPO          localhost/aibox              # where snapshots are stored
set -g AIBOX_VOL_ROOT      ~/dev/ai/volumes  # default share folders
set -g AIBOX_CONF_DIR      ~/.config/aibox              # per-container configs
set -g AIBOX_IMAGE_DIR     ~/dev/ai/aibox-image  # where the Containerfile lives
set -g AIBOX_BASE_IMAGE    localhost/aibox-base:latest  # name of the built base image
set -g AIBOX_DEFAULT_IMAGE $AIBOX_BASE_IMAGE            # image used by aibox-create
set -g AIBOX_PORT_BASE     20000                        # first port to try
set -g AIBOX_SHM           8g                           # /dev/shm size (PyTorch DataLoader)

# User overrides: if this file exists, it can set any AIBOX_* variable above.
#   e.g.  set -g AIBOX_VOL_ROOT ~/my/other/path
set -l __aibox_user_conf $AIBOX_CONF_DIR/config.fish
test -f $__aibox_user_conf; and source $__aibox_user_conf


# ───────────────────────── helpers ─────────────────────────

function __aibox_err
    echo "aibox: $argv" >&2
end


# Run a docker command, letting its output through. On failure, print a
# clear error line (docker's own stderr is already visible) and return 1.
function __aibox_docker
    docker $argv
    or begin
        __aibox_err "docker $argv failed"
        return 1
    end
end


function __aibox_names
    for f in $AIBOX_CONF_DIR/*.conf
        path basename -E $f
    end
end

function __aibox_container_exists -a name
    docker container inspect $name >/dev/null 2>&1
end


function __aibox_image_exists -a ref
    docker image inspect $ref >/dev/null 2>&1
end


function __aibox_conf_get -a name key
    set -l f $AIBOX_CONF_DIR/$name.conf
    test -f $f; or return 1
    string match -rg -- "^$key=(.*)\$" <$f
end


# Refuse mounts that would expose your real files
function __aibox_check_share -a p
    set -l real (path resolve -- $p)
    if contains -- $real / /home /root /etc /usr /var /opt /tmp $HOME
        or string match -q -- "$real/*" $HOME      # a parent of $HOME
        or string match -q -- "$HOME/.*" $real     # ~/.ssh, ~/.config, ...
        __aibox_err "refusing to mount '$real' (too broad or sensitive)"
        return 1
    end
end


function __aibox_gpu_args
    # No GPU passthrough on macOS; this is intentionally a no-op.
    # (Apple Silicon GPU / MPS is not exposed via --device.)
end


function __aibox_find_ports -a n self
    set -l used (netstat -an -p tcp 2>/dev/null | awk '/LISTEN/ {print $4}' | string replace -r '.*:' '')
    for f in $AIBOX_CONF_DIR/*.conf        # ports reserved by other (maybe stopped) boxes
        test (path basename -E $f) = "$self"; and continue
        set -a used (string match -rg '^ports=(.*)$' <$f | string split -n ,)
    end
    set -l found
    set -l p $AIBOX_PORT_BASE
    while test (count $found) -lt $n
        contains -- $p $used; or set -a found $p
        set p (math $p + 1)
        test $p -le 65535; or return 1
    end
    string join , $found
end


function __aibox_label -a kind ref key
    set -l v (docker $kind inspect -f "{{index .Config.Labels \"$key\"}}" $ref 2>/dev/null)
    and test -n "$v" -a "$v" != "<no value>"
    and echo $v
end


function __aibox_run -a name image
    set -l share  (__aibox_conf_get $name share)
    set -l ports  (__aibox_conf_get $name ports | string split -n ,)
    set -l bind   (__aibox_conf_get $name bind)
    set -l memory (__aibox_conf_get $name memory)
    set -l cpus   (__aibox_conf_get $name cpus)
    set -l devs   (__aibox_conf_get $name devices | string split -n ,)
    set -l portstr (string join , $ports)

    test -n "$share"; or begin; __aibox_err "no config for '$name'"; return 1; end
    __aibox_check_share $share; or return 1
    mkdir -p $share; or return 1
    test -n "$bind"; or set bind 127.0.0.1

    set -l init (__aibox_label image $image aibox.init)

    set -l args \
        --name $name --hostname $name --label aibox=1 \
        --shm-size $AIBOX_SHM \
        --cap-add SYS_PTRACE \
        --volume $share:/host-share:rw --workdir /host-share \
        --env HOST_SHARE=/host-share \
        --env "AIBOX_PORTS=$portstr" \
        --env LANG=C.UTF-8 --env LC_ALL=C.UTF-8

    set -l cmd
    # Docker has no --systemd flag; always use tini (--init) + sleep infinity.
    set -a args --init
    set cmd sleep infinity

    # NOTE: no --userns keep-id here (not supported in the macOS VM).

    set -a args (__aibox_gpu_args)
    for p in $ports
        set -a args --publish $bind:$p:$p
    end
    for d in $devs
        set -a args --device $d
    end
    test -n "$memory"; and set -a args --memory $memory
    test -n "$cpus";   and set -a args --cpus $cpus

    echo "starting '$name' from image '$image' ..."
    set -l id (__aibox_docker run -d $args $image $cmd)
    or begin; __aibox_err "docker run failed (did you run aibox-build?)"; return 1; end
    echo "✔ '$name' running | $share -> /host-share | ports: $portstr (host $bind)"
end


# ───────────────────────── 1. create ─────────────────────────

function aibox-create --description 'Create an isolated AI dev container'
    argparse -n aibox-create h/help 'i/image=' 'p/ports=!_validate_int --min 0 --max 50' \
        l/lan 'm/memory=' 'c/cpus=' 'D/device=+' -- $argv
    or return 1
    if set -q _flag_help; or not set -q argv[1]
        echo "usage: aibox-create NAME [SHARE_DIR] [-i IMAGE] [-p NPORTS=3] [-l|--lan]"
        echo "                    [-m MEMORY e.g. 32g] [-c CPUS e.g. 8] [-D DEVICE]..."
        return 1
    end

    set -l name $argv[1]
    string match -qr -- '^[a-zA-Z0-9][a-zA-Z0-9_.-]*$' $name
    or begin; __aibox_err "invalid name '$name'"; return 1; end
    if __aibox_container_exists $name
        __aibox_err "container '$name' already exists (see aibox-restore / aibox-rm)"
        return 1
    end

    set -l share $AIBOX_VOL_ROOT/$name
    set -q argv[2]; and set share $argv[2]
    set share (path resolve -- $share)
    __aibox_check_share $share; or return 1

    set -l image $AIBOX_DEFAULT_IMAGE
    set -q _flag_image; and set image $_flag_image
    set -l nports 3
    set -q _flag_ports; and set nports $_flag_ports
    set -l bind 127.0.0.1
    set -q _flag_lan; and set bind 0.0.0.0

    set -l ports (__aibox_find_ports $nports $name)

    if test $nports -gt 0; and test -z "$ports"
        __aibox_err "no free ports found"; return 1
    end

    mkdir -p $AIBOX_CONF_DIR $share; or return 1
    set -l devs (string join , $_flag_device)
    printf '%s\n' "share=$share" "ports=$ports" "bind=$bind" "base_image=$image" \
        "memory=$_flag_memory" "cpus=$_flag_cpus" "devices=$devs" >$AIBOX_CONF_DIR/$name.conf
    echo "config written: $AIBOX_CONF_DIR/$name.conf"

    __aibox_run $name $image
    or begin; rm -f $AIBOX_CONF_DIR/$name.conf; return 1; end
end


# ───────────────────────── 2. snapshot ─────────────────────────

function aibox-snapshot --description 'Commit container NAME to localhost/aibox:NAME'
    argparse -n aibox-snapshot h/help d/delete-old -- $argv
    or return 1
    if set -q _flag_help; or not set -q argv[1]
        echo "usage: aibox-snapshot NAME [-d|--delete-old]"
        return 1
    end
    set -l name $argv[1]
    set -l img $AIBOX_REPO:$name
    set -l old $AIBOX_REPO:$name-old

    __aibox_container_exists $name
    or begin; __aibox_err "no container '$name'"; return 1; end

    echo "committing '$name'..."
    set -l new_id (__aibox_docker commit $name)
    or begin; __aibox_err "commit failed – nothing was changed"; return 1; end

    # Only reshuffle tags after a successful commit
    set -l prev_old_id
    __aibox_image_exists $old; and set prev_old_id (docker image inspect -f '{{.Id}}' $old)
    if __aibox_image_exists $img
        __aibox_docker tag $img $old; or return 1   # current snapshot -> NAME-old
    end
    __aibox_docker tag $new_id $img; or return 1    # new snapshot     -> NAME

    if set -q _flag_delete_old; and __aibox_image_exists $old
        docker rmi $old >/dev/null 2>&1
        set -l id (docker image inspect -f '{{.Id}}' $old 2>/dev/null)
        docker rmi $id >/dev/null 2>&1              # fails silently if still in use
    end
    # the image that just lost its "-old" tag is garbage now
    test -n "$prev_old_id"; and docker rmi $prev_old_id >/dev/null 2>&1

    echo "✔ snapshot: $img"
    __aibox_image_exists $old; and echo "  previous: $old"
    return 0
end


# ───────────────────────── 3. restore ─────────────────────────

function aibox-restore --description 'Recreate container NAME from its snapshot'
    argparse -n aibox-restore h/help y/yes o/old -- $argv
    or return 1
    if set -q _flag_help; or not set -q argv[1]
        echo "usage: aibox-restore NAME [-o|--old  use NAME-old] [-y|--yes]"
        return 1
    end
    set -l name $argv[1]
    set -l img $AIBOX_REPO:$name
    set -q _flag_old; and set img $AIBOX_REPO:$name-old

    __aibox_image_exists $img
    or begin; __aibox_err "no snapshot '$img'"; return 1; end
    test -f $AIBOX_CONF_DIR/$name.conf
    or begin; __aibox_err "missing $AIBOX_CONF_DIR/$name.conf"; return 1; end

    set -l prev_img
    if __aibox_container_exists $name
        if not set -q _flag_yes
            read -l -P "Replace '$name'? Changes since the last snapshot are lost. [y/N] " ans
            string match -qir -- '^y(es)?$' "$ans"; or return 1
        end
        set prev_img (docker container inspect -f '{{.Image}}' $name)
        __aibox_docker rm -f $name; or return 1
    end

    __aibox_run $name $img; or return 1

    # clean up the old container's image if nothing references it anymore
    if test -n "$prev_img"
        set -l ntags (docker image inspect -f '{{len .RepoTags}}' $prev_img 2>/dev/null)
        test "$ntags" = 0; and docker rmi $prev_img >/dev/null 2>&1
    end
    return 0
end


# ───────────────────────── extras ─────────────────────────

function aibox-enter --description 'Shell/CMD in container NAME as its user (-r: root)'
    argparse -n aibox-enter --stop-nonopt h/help r/root -- $argv; or return 1
    set -l name $argv[1]
    if set -q _flag_help; or test -z "$name"
        echo "usage: aibox-enter [-r|--root] NAME [CMD...]"; return 1
    end
    __aibox_container_exists $name; or begin; __aibox_err "no container '$name'"; return 1; end
    __aibox_docker start $name; or return 1

    set -l ex -i
    test -t 0; and set -a ex -t
    set -l user (__aibox_label container $name aibox.user)
    set -l uid  (__aibox_label container $name aibox.uid)
    if test -n "$user"; and not set -q _flag_root
        set -a ex --user $user --workdir /host-share --env HOME=/home/$user \
                    --env USER=$user --env LANG=C.UTF-8 --env LC_ALL=C.UTF-8
    end

    if set -q argv[2]
        docker exec $ex $name $argv[2..-1]
    else
        docker exec $ex $name sh -c 'command -v bash >/dev/null && exec bash -l || exec sh -l'
    end
end


function aibox-login --description 'Authenticate Claude Code in container NAME (paste-code flow)'
    argparse -n aibox-login h/help -- $argv; or return 1
    set -l name $argv[1]
    if set -q _flag_help; or test -z "$name"
        echo "usage: aibox-login NAME"
        echo "  Opens the Claude Code OAuth flow. Copy the printed URL, open it in your"
        echo "  Mac's browser, sign in, then paste the login code back here."
        return 1
    end
    __aibox_container_exists $name; or begin; __aibox_err "no container '$name'"; return 1; end
    __aibox_docker start $name; or return 1

    set -l ex -it
    set -l user (__aibox_label container $name aibox.user)
    if test -n "$user"; and test "$user" != "root"
        set -a ex --user $user --env HOME=/home/$user --env USER=$user
    end

    echo "→ Starting Claude Code login for '$name' ..."
    echo "  1. Copy the URL it prints (or press 'c')."
    echo "  2. Open it in your Mac's browser and sign in."
    echo "  3. Paste the login code back here when prompted."
    docker exec $ex $name claude auth login
    and echo "✔ login complete – remember to run: aibox-snapshot $name"
end


function aibox-resume --description 'Resume the last Claude Code session in container NAME'
    argparse -n aibox-resume h/help -- $argv; or return 1
    set -l name $argv[1]
    if set -q _flag_help; or test -z "$name"
        echo "usage: aibox-resume NAME"
        echo "  Resumes the most recent Claude Code conversation in the box."
        echo "  (Use 'aibox-enter NAME claude --resume' to pick from all sessions.)"
        return 1
    end
    __aibox_container_exists $name; or begin; __aibox_err "no container '$name'"; return 1; end
    __aibox_docker start $name; or return 1

    set -l ex -i
    test -t 0; and set -a ex -t
    set -l user (__aibox_label container $name aibox.user)
    if test -n "$user"; and test "$user" != "root"
        set -a ex --user $user --workdir /host-share --env HOME=/home/$user \
                    --env USER=$user --env LANG=C.UTF-8 --env LC_ALL=C.UTF-8
    end

    docker exec $ex $name claude --continue
end


function aibox-build --description 'Build the aibox base image from scratch (extra args -> docker build)'
    test -f $AIBOX_IMAGE_DIR/Containerfile
    or begin; __aibox_err "no Containerfile in $AIBOX_IMAGE_DIR"; return 1; end
    # --no-cache: always fresh packages (Podman's --layers=false has no Docker equivalent)
    echo "building $AIBOX_BASE_IMAGE from $AIBOX_IMAGE_DIR/Containerfile ..."
    __aibox_docker build --pull --no-cache -f $AIBOX_IMAGE_DIR/Containerfile -t $AIBOX_BASE_IMAGE $argv $AIBOX_IMAGE_DIR
    or return 1
    docker image prune -f >/dev/null
    echo "✔ built $AIBOX_BASE_IMAGE"
end


function aibox-ls --description 'List aibox containers and snapshots'
    docker ps -a --filter label=aibox=1 \
        --format 'table {{.Names}}\t{{.Status}}\t{{.Image}}\t{{.Ports}}'
    echo
    docker images $AIBOX_REPO --format 'table {{.Repository}}:{{.Tag}}\t{{.Size}}\t{{.Created}}'
end


function aibox-rm --description 'Remove container, snapshots and config (keeps share dir)'
    argparse -n aibox-rm h/help y/yes -- $argv; or return 1
    set -l name $argv[1]
    test -n "$name"; or begin; echo "usage: aibox-rm NAME [-y]"; return 1; end
    if not set -q _flag_yes
        read -l -P "Delete container '$name' and ALL its snapshots? [y/N] " ans
        string match -qir -- '^y(es)?$' "$ans"; or return 1
    end
    set -l share (__aibox_conf_get $name share)

    if __aibox_container_exists $name
        __aibox_docker rm -f $name; or return 1
        echo "✔ removed container '$name'"
    else
        echo "  (no container '$name' to remove)"
    end

    for i in $AIBOX_REPO:$name $AIBOX_REPO:$name-old
        if __aibox_image_exists $i
            docker rmi $i >/dev/null 2>&1
            and echo "✔ removed image $i"
            or echo "  (kept image $i – still in use)"
        end
    end

    rm -f $AIBOX_CONF_DIR/$name.conf
    echo "✔ done (share dir kept: $share)"
end

for f in aibox-enter aibox-login aibox-resume aibox-snapshot aibox-restore aibox-rm
    complete -c $f -f -a '(__aibox_names)'
end
