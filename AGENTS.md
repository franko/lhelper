# AGENTS.md

Guidance for AI coding agents (Claude Code, opencode, etc.) working in this repository.

## What this is

**lhelper** is a small utility for compiling C and C++ libraries on Linux, Windows
(MSYS2) and macOS. It reads per-package build instructions ("recipes"), knows the
common build systems (Make, CMake, Autotools/configure, Meson), and creates isolated
*environments*, each holding a set of libraries built with a specific compiler and
flags.

The project is a **Lua 5.4 rewrite** of a former bash implementation. The bash version
has been fully removed (as of commit `906c076`); the Lua port is now the whole project.
See [PORTING-NOTES.md](PORTING-NOTES.md) for the history and remaining work, and
[README.md](README.md) for user-facing docs.

## Architecture

The program is a single self-contained executable: a C host embeds a vendored Lua
interpreter and runs the lhelper logic, which lives entirely in Lua modules.

- `vendor/lua/` — vendored **Lua 5.4** sources. No external Lua dependency; do not
  add package managers or third-party Lua libs.
- `src/` — the thin C layer:
  - `main.c` embeds Lua, locates the install prefix from the executable path, sets a
    few globals (`LHELPER_EXE_PATH`, `LHELPER_LUA_DIR`, `arg`), and runs embedded
    `main.lua`. Embedded modules are registered in `package.preload`;
    `LHELPER_LUA_DIR` overrides them with disk sources for development.
  - `lhsys.c` exposes the `lhsys` module: `mkdir`, `rmdir`, `chdir`, `getcwd`,
    `setenv`, `environ`, `listdir`, `stat`, `realpath`, `spawn`,
    `arm_interrupt` / `disarm_interrupt` / `interrupted`, and `platform`.
    `spawn(argv)` runs commands **without a shell** (fork/exec on POSIX,
    CreateProcess on Windows) — so there is no shell quoting anywhere. The
    `*_interrupt` trio lets `recipe.lua` catch Ctrl-C during a download and
    clean up the partial file (see `download_guarded`).
- `tools/embed-lua.c` — compiled by `build.sh` to generate `build/lhelper_lua.h`
  from `lua/*.lua`; no external Lua interpreter is needed for the build.
- `lua/` — the lhelper program (embedded at build time):
  - `main.lua` — CLI parsing and command dispatch (start here).
  - `install.lua` — install orchestration, digests, remote package download/upload.
  - `recipe.lua` — the recipe API (`enter_archive`, `build_and_install`, ...).
  - `env.lua` — environment creation and `activate`-script generation.
  - `pkg.lua` — package registry and package-spec matching.
  - `cpu.lua` — known CPU targets and compiler flags.
  - `pathreplace.lua` — install-prefix relocation in built files.
  - `md5.lua` — pure-Lua MD5 (replaces the external `md5sum`).
  - `util.lua` — filesystem/process/string helpers, built on `lhsys`.
- Recipe data is maintained only in the remote
  [`franko/lhelper-recipes`](https://github.com/franko/lhelper-recipes)
  repository. Installations clone it to `share/lhelper/recipes`; source-tree
  development uses `var/lhelper/recipes`.
- `patch/` — `.patch` files applied by some recipes.
- `lhelper-bash-init` — the init file for the environment subshell.

## Build and run

Only a C compiler and basic unix tools (tar, gzip, git, curl, pkg-config, make) are
required.

```sh
# Compile build/lhelper from vendored Lua + src/
sh build.sh

# Run from the source tree WITHOUT installing (dev mode).
# Working data, including the recipe checkout, goes in ./var/lhelper.
LHELPER_LUA_DIR="$PWD/lua" ./build/lhelper <command> ...

# Fetch recipes before building packages in dev mode.
LHELPER_LUA_DIR="$PWD/lua" ./build/lhelper update recipes

# Full install (builds, installs runtime files, and clones recipes)
sh install.sh <prefix>
```

There is **no test suite** and **no CI** — verify changes by running the binary in dev
mode. The build compiles a small source-embedding generator, then the executable,
and takes a few seconds. Installed copies do not need a separate `lua/` directory.

For local recipe development, set `LH_RECIPES_DIR` to a working clone of
`franko/lhelper-recipes`.

### Sandboxed testing: `tools/lhtest`

Dev mode as written above writes `var/lhelper` into the repo and reads the real
`~/.config/lhelper/config`. `tools/lhtest` runs the same binary with `HOME` faked and
`LHELPER_LUA_DIR` pointed at a sandbox tree that symlinks `lua/` and `patch/` and
clones the remote recipe repository into the sandbox's `var/lhelper/recipes`.
The repo stays clean, and no upload key is ever in scope. The sandbox persists
between invocations; `--fresh` resets it.

```sh
tools/lhtest init test --packages freetype2     # write the spec file
tools/lhtest build test                         # build the environment
tools/lhtest -f -b build test.lhelper           # rebuild + fresh sandbox
tools/lhtest sh 'cat test.lhelper'              # inspect results in the sandbox
tools/lhtest -t <other-checkout> list recipes   # use another lhelper source tree
tools/lhtest -i build demo                      # test the installed layout
tools/lhtest env | path | reset                 # env lines / location / wipe
```

## Commands (see `lua/main.lua`)

`init` (with `-e`/`--edit`, `--packages`) writes the spec file from the
template, `build` / `activate` (with `-e`/`--edit`, `--show-dependencies`)
create or update the environment, `activate` also starts a subshell.
`create` is a deprecated alias of `build`.

`env-source` prints the path of the environment's activate script (only the
path on stdout, every message on stderr, since it is used inside a command
substitution) and `shell-init` prints the shell function of
`lhelper-shell-init.sh`, which adds the `source` command activating an
environment in the current shell.

Also: `install` (`--local`, `--rebuild`), `remove`,
`list (files|packages|recipes)`, `update recipes`,
`test recipe` (with `-s`/`--shell`, `-r`/`--recipes-dir`),
`register key <ssh-key> <port>`, `cleanup`, `dir`.

## Spec files and recipes

- A **`.lhelper` spec file** is a plain Lua script setting lowercase variables:
  `cc`, `cxx`, `cflags`, `cxxflags`, `ldflags`, `cpu_type`, `cpu_target`,
  `build_type` (`"Release"`/`"Debug"`), `prefer_system_libraries`, and a
  `packages` list. It runs in a
  restricted sandbox (`getenv`, `os`, `string` only). `lhelper init -e <name>`
  generates a commented template. The `packages` list needs only the libraries
  used directly: missing dependencies are resolved and installed automatically
  (`resolve_install_plans` in `install.lua`). A dependency is taken from the
  system libraries only when no recipe provides it, unless
  `prefer_system_libraries` (`true` or a list of names) asks otherwise; it is
  stored in the environment's `lhelper-config` as
  `LHELPER_PREFER_SYSTEM_LIBRARIES` so that `install` uses it too.
- A **recipe** is a Lua script run with the recipe API in scope (`version`,
  `options`, `platform`, `cpu_type`, `cpu_target`, `build_type` are provided).
  Key functions: `check_commands`, `dependency`/`provides`, `enter_archive`,
  `enter_git_repository`, `inside_*_apply_patch`, `build_and_install`,
  `install_pkgconfig_file`, `file_replace`, `run`, `pkg_config`, `getenv`/`setenv`.
  Use `~/dev/lhelper-recipes/sdl2_2.28.5+2.lua` as the model for complex
  per-platform/per-option logic; `~/dev/lhelper-recipes/fmt_10.0.0.lua` for a
  minimal one.

## Conventions and constraints

These are deliberate choices by the maintainer — respect them:

- **Keep it simple.** Small, dependency-free, single-binary. Don't add build systems,
  package managers, or frameworks.
- **No `sed` / `awk`** — they have macOS/GNU incompatibilities. Do text work in Lua
  (`util.lua`, `file_replace`, `pathreplace.lua`).
- **No shell for running commands** — always go through `lhsys.spawn` / `util` helpers
  (argv lists), never string-interpolated shell commands. Bash is used *only* for the
  environment activation subshell and the generated `activate`/`lhelper-config`
  scripts.
- **Recipes are not sandboxed against malicious code** — no hardening effort is spent
  there; recipes are trusted input.
- Match the existing Lua style: `local` module tables, `require`, plain `for _, x in
  ipairs(...)` loops, explicit error messages + `os.exit(1)`.

## Platform status

Verified on **macOS (arm64)** only. The Linux and MSYS2 code paths exist (in
`lhsys.c`, `build.sh`, `env.lua`, and the sdl2 recipe) but have **not been run** on
those systems. On MSYS2, watch path translation (`LH_MSYSROOT`, `/c/` vs `C:/`), the
Windows `spawn`, and the temp dir. See "Known gaps" in PORTING-NOTES.md.

## Pending work

- Maintain and extend the Lua recipe collection in the remote
  `franko/lhelper-recipes` repository.
- Test on Linux and MSYS2.

## ⚠️ Important: do not upload packages during testing

`~/.config/lhelper/config` on this machine holds the maintainer's **real lhelper.cc
SSH upload key** (`LH_SSH_KEY_PATH` / `LH_SSH_KEY_PORT`). Building packages can upload
the results to lhelper.cc. When running builds for testing, **fake `HOME`** (or
otherwise ensure no config with an SSH key is picked up) so nothing is uploaded to the
real server. Use `tools/lhtest`, which does this by construction. Avoid the
`register key` command and anything that triggers remote upload unless the user
explicitly asks for it.
