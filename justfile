set default-list
set shell := ["bash", "-euo", "pipefail", "-c"]
set quiet
set fallback

dotfiles := env_var("HOME") / ".config/dotfiles"
movesuffix := "moved-by-dotfiles-install"

# Helper functions for install recipes (sourced via eval)
install_lib := '''
doit() {
    printf "%s\n" "$*"
    "$@"
}

link() {
    local origin="$DOTFILES/${1:?The origin must be specified.}"
    local target="${2:?The target must be specified.}"
    if [[ "${target##/home/}" == "$target" ]]; then
        target="$HOME/$target"
    fi

    if [[ -L "$target" ]]; then
        local linktarget=$(readlink -f "$target")
        if [[ "$linktarget" == "$origin" ]]; then
            :
        else
            doit mv "$target" "$target.$movesuffix"
            doit ln -s "$origin" "$target"
        fi
    elif [[ -f "$target" || -d "$target" ]]; then
        doit mv "$target" "$target.$movesuffix"
        doit ln -s "$origin" "$target"
    else
        local parent=$(dirname "$target")
        if [[ ! -d "$parent" ]]; then
            doit mkdir -p "$parent"
        fi
        doit ln -s "$origin" "$target"
    fi
}

conflink() {
    link "$1" ".config/$1"
}
'''

# Install all dotfiles (server + GUI)
install-all: install-server install-gui

# Install ./crontab, refusing if the installed crontab has edits not in the repo
[script('bash')]
crontab force="":
    set -euo pipefail
    installed=$(mktemp)
    trap 'rm -f "$installed"' EXIT
    crontab -l > "$installed" 2>/dev/null || true
    if cmp -s "$installed" crontab; then
        echo "crontab already up to date"
        exit 0
    fi
    diff -u --label installed --label repo "$installed" crontab || true
    if [[ "{{ force }}" != "force" ]] && grep -q '^<' <(diff "$installed" crontab); then
        echo "installed crontab differs; copy wanted lines into ./crontab, or run 'just crontab force'" >&2
        exit 1
    fi
    crontab crontab

# Install vim-plug and neovim plugins
[script('bash')]
nvim-setup:
    set -e
    plug_path="$HOME/.local/share/nvim/site/autoload/plug.vim"
    if [[ ! -f "$plug_path" ]]; then
        echo "Installing vim-plug..."
        curl -fLo "$plug_path" --create-dirs \
            https://raw.githubusercontent.com/junegunn/vim-plug/master/plug.vim
    else
        echo "vim-plug already installed"
    fi
    echo "Installing neovim plugins..."
    # First run installs plugins (lua requires will fail before plugins exist, that's expected)
    nvim --headless +"PlugInstall --sync" +qa! 2>/dev/null || true
    # Second run verifies everything loads correctly
    nvim --headless +qa

# Install server/CLI configurations (git, vim, tmux, fish, mutt, etc.)
[script('bash')]
install-server:
    set -e
    DOTFILES="{{ dotfiles }}"
    movesuffix="{{ movesuffix }}"
    eval '{{ install_lib }}'

    # Version control
    conflink git
    conflink jj

    # Editor
    conflink vim/colors
    conflink vim/vimrc
    link vim/coc-settings.json .config/nvim/coc-settings.json
    link vim/colors/manuscript.vim .local/share/nvim/plugged/vim-airline-themes/autoload/airline/themes/manuscript.vim
    link vim/vimrc .config/nvim/init.vim

    # Shell & terminal multiplexer
    conflink fish
    conflink tmux/tmux.conf
    conflink lsd

    # Email
    conflink mutt/muttrc
    link mutt/offlineimaprc .config/offlineimap/config
    link mutt/notmuch-config .config/notmuch/default/config

    # File manager (works in CLI too)
    conflink yazi

    # Install vim-plug and plugins
    just nvim-setup

# Install GUI/desktop configurations (sway, waybar, rofi, kitty, etc.)
[script('bash')]
install-gui:
    set -e
    DOTFILES="{{ dotfiles }}"
    movesuffix="{{ movesuffix }}"
    eval '{{ install_lib }}'

    # Wayland/Sway
    conflink sway
    conflink hypr
    conflink waybar
    conflink kanshi
    conflink swaync
    conflink xdg-desktop-portal
    conflink xdg-desktop-portal-wlr

    # Tools
    conflink kitty
    conflink discord/settings.json

    # Launchers & utilities
    conflink rofi/bin
    conflink rofi/config
    conflink rofi/themes
    link rofi/rofimoji.rc .config/rofimoji.rc
    link wireplumber/alsa-config.conf .config/wireplumber/wireplumber.conf.d/alsa-config.conf
    cp firefox/policies.json /etc/firefox/policies/policies.json

    # Desktop environment settings
    conflink gtk-3.0
    link kde/kdeglobals .config/kdeglobals
    conflink mimeapps.list
    link mimeapps.list .local/share/applications/mimeapps.list
    link applications/io.github.timothefcn.RbwDesktop.desktop .local/share/applications/io.github.timothefcn.RbwDesktop.desktop
    link user-dirs.dirs .config/user-dirs.dirs

    # Systemd user services (desktop-related)
    conflink systemd

    # USB KVM switch: suspend when the shared hub is handed to the desktop.
    # These live outside $HOME, so only reach for sudo when they actually differ.
    kvm_dirty=0
    if ! cmp -s usb-kvm/95-kvm-suspend.rules /etc/udev/rules.d/95-kvm-suspend.rules; then
        doit sudo cp usb-kvm/95-kvm-suspend.rules /etc/udev/rules.d/95-kvm-suspend.rules
        doit sudo udevadm control --reload-rules
        kvm_dirty=1
    fi
    for unit in kvm-suspend.service kvm-arm-wakeup.service; do
        if ! cmp -s "usb-kvm/$unit" "/etc/systemd/system/$unit"; then
            doit sudo cp "usb-kvm/$unit" "/etc/systemd/system/$unit"
            kvm_dirty=1
        fi
    done
    if [[ "$kvm_dirty" == 1 ]]; then
        doit sudo systemctl daemon-reload
    fi

    # Lid switch: sway decides (bin/,lid), logind stays out of it.
    if ! cmp -s sway/logind-lid.conf /etc/systemd/logind.conf.d/lid.conf; then
        doit sudo install -Dm644 sway/logind-lid.conf /etc/systemd/logind.conf.d/lid.conf
        doit sudo systemctl reload systemd-logind
    fi

    if ! cmp -s hibernate/sleep.conf /etc/systemd/sleep.conf.d/hibernate.conf; then
        doit sudo install -Dm644 hibernate/sleep.conf /etc/systemd/sleep.conf.d/hibernate.conf
    fi
    # systemd only scans /usr/lib/systemd/system-sleep, not /etc.
    if ! cmp -s hibernate/system-sleep-debug /usr/lib/systemd/system-sleep/debug; then
        doit sudo install -Dm755 hibernate/system-sleep-debug /usr/lib/systemd/system-sleep/debug
    fi
    if ! cmp -s hibernate/system-sleep-wifi /usr/lib/systemd/system-sleep/wifi; then
        doit sudo install -Dm755 hibernate/system-sleep-wifi /usr/lib/systemd/system-sleep/wifi
    fi
    if ! cmp -s hibernate/system-sleep-lid /usr/lib/systemd/system-sleep/lid; then
        doit sudo install -Dm755 hibernate/system-sleep-lid /usr/lib/systemd/system-sleep/lid
    fi
    if ! cmp -s hibernate/upower.conf /etc/UPower/UPower.conf.d/90-hibernate.conf; then
        doit sudo install -Dm644 hibernate/upower.conf /etc/UPower/UPower.conf.d/90-hibernate.conf
        doit sudo systemctl restart upower
    fi
    if ! cmp -s hibernate/sleep-debug.conf /etc/systemd/system/systemd-suspend-then-hibernate.service.d/debug.conf; then
        doit sudo install -Dm644 hibernate/sleep-debug.conf /etc/systemd/system/systemd-suspend-then-hibernate.service.d/debug.conf
        doit sudo systemctl daemon-reload
    fi
    # Timer-driven scripts: heartbeat log for sleep debugging
    # (hibernate/sleep-heartbeat), early hibernate on low battery when idle
    # (hibernate/battery-idle-hibernate).
    for name in sleep-heartbeat battery-idle-hibernate; do
        timer_dirty=0
        if ! cmp -s "hibernate/$name" "/usr/local/bin/$name"; then
            doit sudo install -Dm755 "hibernate/$name" "/usr/local/bin/$name"
        fi
        for unit in "$name.service" "$name.timer"; do
            if ! cmp -s "hibernate/$unit" "/etc/systemd/system/$unit"; then
                doit sudo install -Dm644 "hibernate/$unit" "/etc/systemd/system/$unit"
                timer_dirty=1
            fi
        done
        if [[ "$timer_dirty" == 1 ]]; then
            doit sudo systemctl daemon-reload
            doit sudo systemctl enable --now "$name.timer"
        fi
    done
    if ! cmp -s hibernate/sysctl.conf /etc/sysctl.d/90-swappiness.conf; then
        doit sudo install -Dm644 hibernate/sysctl.conf /etc/sysctl.d/90-swappiness.conf
        doit sudo sysctl -q -p /etc/sysctl.d/90-swappiness.conf
    fi

    # systemd-boot config, per host: boot/<hostname>/ mirrors /boot/loader/.
    # cp, not install -m: the ESP is vfat and rejects mode changes. Applies on the next boot.
    boot="boot/$(hostname)"
    if [[ -d "$boot" ]]; then
        for file in loader.conf entries/arch.conf; do
            if ! cmp -s "$boot/$file" "/boot/loader/$file"; then
                doit sudo cp "$boot/$file" "/boot/loader/$file"
            fi
        done
    fi

    # Docker address pools off 172.18/16 (DB train wifi), see docker/README.md.
    # No restart here: it would stop running containers.
    if ! cmp -s docker/daemon.json /etc/docker/daemon.json; then
        doit sudo install -Dm644 docker/daemon.json /etc/docker/daemon.json
        echo "docker/daemon.json changed: restart docker and recreate existing networks"
    fi

    # Firefox
    if [[ -d "$HOME/.mozilla" ]]; then
        for profile in "$HOME"/.mozilla/firefox/*default*; do
            link firefox/userChrome.css "$profile/chrome/userChrome.css"
        done
    fi

# Parse waybar/config.jsonc (comments and trailing commas allowed) and report the first syntax error
[script('python3')]
waybar-check:
    import json, re, sys
    path = "{{ dotfiles }}/waybar/config.jsonc"
    text = open(path).read()
    text = re.sub(r'("(?:\\.|[^"\\])*")|/\*.*?\*/|//[^\n]*', lambda m: m.group(1) or "", text, flags=re.S)
    text = re.sub(r",(\s*[}\]])", r"\1", text)
    try:
        json.loads(text)
    except json.JSONDecodeError as error:
        sys.exit(f"{path}: {error}")
    print(f"{path}: ok")
