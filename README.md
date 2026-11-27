# neko

`neko` is a rootless Linux container installer and manager for Termux on Android powered by `proot`. It is written in pure Bash with zero heavy language runtimes, stores every container as a plain rootfs folder next to an editable 25-line `neko.conf` file, and lets you stack custom layers, hooks, bind mounts, and arbitrary rootfs archives without patching framework scripts.

![neko terminal demo](assets/demo.gif)

## Install on Termux

Clone the repo inside Termux and run `./install.sh`, which checks for `proot`, `curl`, `tar`, `xz-utils`, and `coreutils` and installs `neko` into `$PREFIX/bin/neko`:

```bash
pkg install -y git
git clone https://github.com/flufstails/neko.git
cd neko
./install.sh
neko doctor
```

You can also run `./bin/neko` straight from the checkout without installing, or uninstall the runtime anytime with `./install.sh --uninstall` (which leaves your containers in `~/.local/share/neko` untouched).

## Spin up your first container

Run the interactive phone-friendly wizard, or install a distro in one command:

```bash
# Interactive setup wizard
neko new

# Fast ~3 MB Alpine container
neko install alpine

# Debian slim with a non-root sudo user, /sdcard mount, and CLI tools
neko install debian --name dev_box --user alice --sdcard --layer core-cli,shell-comfy

# Enter your container
neko enter dev_box
```

You can also install straight from any local archive or custom URL:

```bash
neko install ./custom_rootfs.tar.xz --name lab_box
neko install https://example.com/rootfs.tar.gz --name remote_box
```

## CLI commands

| Command | What it does |
| :--- | :--- |
| `neko new` | Interactive prompt to pick a distro, user, mounts, X11, and layers |
| `neko install <target> [opts]` | Install a built-in recipe, URL, or local `.tar.gz`/`.tar.xz`/`.tar.zst` |
| `neko enter [name] [--user <u>]` | Open an interactive login shell inside an instance |
| `neko run <name> [--user <u>] <cmd...>` | Run a command inside an instance and return its exit code |
| `neko ls` | List installed instances, distro, arch, default user, and disk size |
| `neko default [name]` | Show or set the default instance used by `neko enter` |
| `neko config <name> [--show\|--edit\|--cmd]` | Print `neko.conf`, edit it in `$EDITOR`, or print the exact `proot` command |
| `neko config <name> --set KEY=VALUE` | Update a scalar setting in `neko.conf` |
| `neko recipe list` | List built-in and user custom distro recipes |
| `neko layer list` | List built-in and user custom post-install layers |
| `neko layer apply <name> <layer...>` | Apply one or more layers to an existing container |
| `neko clone <src> <dest>` | Duplicate an instance rootfs, config, and hooks |
| `neko export <name> [out.tar.gz]` | Archive an instance (`neko.conf` + `hooks/` + `rootfs/`) for backup |
| `neko import <archive> --name <id>` | Restore an exported `neko` bundle or raw rootfs archive |
| `neko rm <name> [--yes]` | Remove an instance cleanly (fixes read-only permissions first) |
| `neko cache [list\|clean]` | Inspect or clear cached rootfs tarballs |
| `neko doctor` | Check host architecture, temp paths, and required tools |

## Built-in recipes and stackable layers

Built-in lightweight recipes (`recipes/`):
- `alpine`: Alpine Linux minirootfs (~3 MB compressed, `musl`, `apk`)
- `void`: Void Linux minimal rootfs (`glibc`, `xbps`)
- `void-musl`: Void Linux minimal musl rootfs (~60 MB compressed, `musl`, `xbps`)
- `debian`: Debian slim container rootfs (`apt`)
- `ubuntu`: Ubuntu Base 24.04 LTS minimal rootfs (`apt`)
- `arch`: Arch Linux ARM (`aarch64`/`armhf`) and Arch bootstrap (`x86_64`, `pacman` with `DisableSandbox` pre-applied)

Built-in stackable layers (`layers/`):
- `core-cli`: `curl`, `git`, `ca-certificates`, `nano`, `less`, `tar`, `unzip`
- `user`: creates a non-root user with passwordless `sudo` that retains fake-root elevation under `proot`
- `dev-base`: C/C++ toolchain, `make`, `python3`, SSH client, `ripgrep`
- `shell-comfy`: clean `PS1` prompt, color `ls`/`grep` aliases, and shell defaults
- `termux-x11`: wires `DISPLAY=:0`, `PULSE_SERVER=127.0.0.1`, and shared Termux `/tmp` for GUI apps

## Customize a container in neko.conf

Every container lives at `~/.local/share/neko/instances/<instance_name>/neko.conf`. Edit it directly with `neko config my_box --edit` or check the resulting `proot` command with `neko config my_box --cmd`:

```bash
NEKO_USER='alice'
NEKO_SHELL='/bin/bash'
NEKO_FAKE_KERNEL='6.6.30-neko'
NEKO_NO_SECCOMP=1
NEKO_FAKE_PROC=1
NEKO_BIND_SDCARD=1
NEKO_BIND_TERMUX_HOME=0
NEKO_BIND_TERMUX_TMP=1
NEKO_DNS='1.1.1.1 9.9.9.9'

NEKO_BINDS=(
  '/storage/emulated/0/Download:/mnt/downloads'
)

NEKO_ENV=(
  "TERM=${TERM:-xterm-256color}"
  'LANG=C.UTF-8'
)

NEKO_EXTRA_PROOT_ARGS=()
```

Executable host scripts placed in `~/.local/share/neko/instances/<instance_name>/hooks/pre-enter.d/` and `hooks/post-exit.d/` run automatically before and after `neko enter`.

## Write your own recipe or layer

Drop custom recipes into `~/.local/share/neko/recipes/<recipe_name>.sh` and custom POSIX `sh` layers into `~/.local/share/neko/layers/<layer_name>.sh`. User files override built-in ones with the same name.

```sh
# ~/.local/share/neko/layers/my_tools.sh
LAYER_DESC="Install tmux, jq, and htop"

layer_guest_apply() {
  neko_pkg_update
  neko_pkg_install tmux jq htop
}
```

## Architecture and tests

```text
bin/neko          CLI entrypoint and command router
lib/              Core helpers, config parser, rootfs extractor, proot builder, layer engine, wizard
recipes/          Built-in distro tarball resolvers (alpine, void, void-musl, debian, ubuntu, arch)
layers/           Composable POSIX sh guest/host setup layers
install.sh        Termux and Linux installer / uninstaller
tests/run_tests.sh Automated test suite
```

Run the test suite locally:

```bash
bash tests/run_tests.sh
```

## License

Licensed under the [Apache License 2.0](LICENSE).
