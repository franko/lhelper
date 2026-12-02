# lhelper

A simple utility to help you compile C and C++ libraries on Linux, Windows
(using MSYS2) and Mac OS X. lhelper reads the build instructions of each
package and knows about the most common build systems like Make, CMake,
Autotools (configure) and Meson.

It helps simplify development by creating separate environments each
containing a collection of libraries compiled using a specific compiler and
compiler flags.

## Layout

- `vendor/lua/` — vendored Lua 5.4 sources (no external dependency).
- `src/` — the C layer: `main.c` embeds Lua and the runtime modules,
  `lhsys.c` provides mkdir, stat, listdir, realpath, setenv and a spawn
  function that runs commands without going through a shell.
- `lua/` — the lhelper program as Lua modules:
  - `main.lua` — command line parsing and command dispatch
  - `install.lua` — package install orchestration and environment updates
  - `recipe.lua` — the recipe API (enter_archive, build_and_install, ...)
  - `env.lua` — environment creation, activate script generation
  - `pkg.lua` — package registry and package spec matching
  - `cpu.lua` — known CPU targets and compiler flags
  - `pathreplace.lua` — prefix relocation in installed files
  - `md5.lua` — pure Lua MD5 (replaces the md5sum dependency)
  - `util.lua` — filesystem/process/string helpers
- `tools/embed-lua.c` — build-time generator for the embedded Lua sources.
- `franko/lhelper-recipes` — the standard recipe catalog and its version
  index. It is cloned into lhelper's runtime data directory at installation.
- `lhelper-bash-init` — the init file of the `activate` subshell.
- `lhelper-shell-init.sh` — the shell function printed by `shell-init`,
  adding the `source` command to lhelper.

The former C helper tools (`lh-path-replace`, `lh-sort`, `lh-cmp`,
`lh-realpath`) are absorbed by the Lua code. GNU sed, awk and md5sum are no
longer needed; bash is used only for the environment activation subshell.

## Build and install

Only a C compiler and the basic unix tools are required. Installation also
needs Git and network access to GitHub to fetch the recipes:

```sh
sh install.sh <prefix>
```

This compiles `build/lhelper` (via `build.sh`), installs the runtime files,
and clones the recipe repository into `<prefix>/share/lhelper/recipes`.
It works on Linux, macOS and Windows/MSYS2. On MSYS2 lhelper is built as an
MSYS program using MSYS2 gcc (`pacman -S gcc`), so that it inherits the
runtime's POSIX emulation and runs from an MSYS2 shell.

All runtime modules in `lua/*.lua` are baked into the executable by
`build.sh`; no separate Lua files or Lua installation are needed to run it.
Patches and shell-init files are installed in `<prefix>/share/lhelper`.

To run lhelper from the source tree without installing:

```sh
sh build.sh
LHELPER_LUA_DIR="$PWD/lua" ./build/lhelper <command> ...
```

In this mode `LHELPER_LUA_DIR` loads the Lua modules from disk instead of
using the embedded copies, so Lua edits take effect without rebuilding.
Working data, including the recipe checkout, goes in `./var/lhelper`. Run
`./build/lhelper update recipes` once before building packages. Without the
override, Lua edits require `sh build.sh`. Set `LH_RECIPES_DIR` to another
checkout of `franko/lhelper-recipes` when developing recipes locally.

## Using an environment

An environment is described by a spec file and lives in the `.lhelper`
directory next to it. Three commands cover its life cycle:

```sh
lhelper init <name>      # write <name>.lhelper from a commented template
lhelper build <name>     # create or update the environment, install packages
lhelper activate <name>  # build if needed, then start a subshell using it
```

`build` is idempotent: it does nothing when the environment already matches
the spec file, so it is cheap to run before every build. It never writes the
spec file, `init` does that.

### In the current shell

`activate` starts a subshell, which is not what a script or a CI job wants.
Adding to your `~/.bashrc` or `~/.zshrc`:

```sh
eval "$(lhelper shell-init)"
```

defines a shell function providing the `source` command, which activates the
environment in the shell you are already in and shows its name in the prompt:

```sh
lhelper source <name>       # activate in the current shell
lhelper source -b <name>    # build it first, then activate
```

Every other command is passed unchanged to the lhelper executable, so the
function can simply replace lhelper in your shell.

Without the shell integration the same is done with the `env-source`
command, which prints the path of the environment's activate script:

```sh
source $(lhelper env-source <name>)
```

`env-source` writes only the path on stdout, and its messages on stderr, so
a failure inside the command substitution stays visible.

## The spec file (.lhelper)

The build spec file is now a simple Lua script:

```lua
cc = getenv("CC") or "gcc"
cxx = getenv("CXX") or "g++"
-- cflags = ""
-- cpu_type = "x86-64"
-- cpu_target = "nehalem"
build_type = "Release"

packages = {
    "freetype2",
    "sdl2 -opengl",
}
```

`lhelper init -e <name>` generates a commented template with the CPU targets
available for the current machine and opens it in your editor.

### Dependencies

The `packages` list only needs the libraries used directly: the packages
required by a recipe and not provided by the list itself are added
automatically, and installed before the package requiring them. Listing a
package explicitly is still useful to choose its
options or its version: the explicit entry is always used, wherever it
appears in the list, and the packages depending on it are installed after
it. When two packages require the same automatically added dependency with
different options, the union of the options is used.

For example, with the recipes requiring `sdl2 -opengl`, `imgui -largeidx
-opengl3 -sdl2` and `glad -loader`:

```lua
packages = {
    "implot",
}
```

installs `sdl2`, `imgui`, `glad` and `implot`, while

```lua
packages = {
    "sdl2 -opengl -joystick",
    "implot",
}
```

installs the same packages, with the joystick support added to `sdl2`.

The same happens with `lhelper install <package>` in an activated
environment: the dependencies missing from the environment are installed
first. A package already installed with options that do not satisfy a
requirement is instead reported as an error: rebuilding it with different
options is done by changing the spec file and building the environment
again.

### System libraries

A dependency for which lhelper has a recipe is always built and installed
in the environment, even when the system provides the same library, so that
the environment does not depend on what happens to be installed on the
machine. A system library is used only for the packages lhelper has no
recipe for.

The variable `prefer_system_libraries` asks for the opposite, using the
system library when there is one and falling back to the recipe otherwise:

```lua
-- every package, or a list of names: { "zlib", "openssl" }
prefer_system_libraries = true
```

The system library version still has to satisfy the requirement of the
recipe using it, otherwise the install stops with an error. The setting is
part of the environment configuration, so `lhelper install <package>` in
the activated environment resolves the dependencies the same way; changing
it in the spec file recreates the environment.

## Recipes

Recipes are Lua scripts run with the API functions in scope. The variables
`version`, `options` (the list of the not yet consumed options), `platform`
("linux", "darwin" or "windows"), `cpu_type`, `cpu_target` and `build_type`
are available. The main functions:

- `check_commands(...)` — fail if a required command is missing
- `dependency(spec)`, `provides(spec)` — declare dependencies/virtual packages
- `enter_archive(url [, {curl_options=..., extract_options=...}])`
- `enter_git_repository(url, tag)`
- `inside_git_apply_patch(name)`, `inside_archive_apply_patch(name)`
- `build_and_install("configure"|"cmake"|"meson", opt1, opt2, ...)`
- `install_pkgconfig_file(filename)`
- `file_replace(filename, old_text, new_text)` — literal text replacement
- `fail_config(msg)` — abort with a recipe configuration error
- `run{...}` — run an arbitrary command (argv list), output to the logs
- `pkg_config(...)` — run pkg-config and return its output
- `getenv(name)`, `setenv(name, value)`

A minimal recipe looks like:

```lua
enter_git_repository("https://github.com/mosra/magnum.git", "master")
build_and_install("cmake", "-DWITH_SDL2APPLICATION=ON")
```

### Testing a recipe

`lhelper test recipe <recipe-name>` creates an environment named
`test-<recipe-name>` in the `.lhelper` directory of the current directory,
installs the recipe and its dependencies in it, reports success or error and
leaves the environment available. The recipe is always run, no saved package
is reused, and the result is never uploaded to the remote repository.

- `-s` / `--shell` — after a successful build, start a shell with the
  environment activated.
- `-r <dir>` / `--recipes-dir <dir>` — look the recipes up in `<dir>` before
  the default remote checkout, for the tested recipe and its dependencies.
  The version of a recipe is taken from the directory's `index` file, or
  detected from the recipe file names (`<name>_<version>.lua`) when not indexed.

## Updating recipes

`lhelper update recipes` fetches the latest `franko/lhelper-recipes` checkout
directly into the runtime checkout with a shallow clone. On later
updates it runs `git pull --ff-only` in that checkout; its `.git` directory is
kept. Installed copies clone recipes during installation; source-tree runs use
`var/lhelper/recipes` and need one initial update. The first clone replaces any
existing non-Git recipe directory. The command requires Git and network access
to `github.com`. Set `LH_RECIPES_DIR` to another checkout of
`franko/lhelper-recipes` when developing recipes locally.

### Private recipe catalogs

To add recipes alongside the standard catalog, create
`~/.config/lhelper/recipe-sources`:

```text
# TYPE  NAME     LOCATION
git     company  ssh://git@git.example.internal/build/lhelper-recipes.git
dir     lab      /mnt/shared/lhelper recipes
```

Each catalog uses the standard layout: `<package>_<version>.lua` files and an
optional `index` listing default versions. Use unique catalog names. Blank
lines and lines starting with `#` are ignored. Directory locations are
absolute paths (or start with `~/`); the location can contain spaces.

Run `lhelper update recipes` to clone or fast-forward Git catalogs using your
normal Git credentials. Directory catalogs are read in place. Use
`lhelper list recipes` to see the recipes and their private catalog names.
Package and dependency lookup checks explicit local overrides first, then the
standard catalog, then private catalogs in configuration order. An unversioned
request uses the first catalog that has a recipe for its default version;
an explicit version can match a recipe in a later catalog.

The recipe itself controls where the code comes from, for example:

```lua
enter_git_repository("ssh://git@git.example.internal/libs/telemetry.git", "v" .. version)
-- Or build a release archive on a local disk or mounted share:
enter_archive("file:///mnt/releases/telemetry-" .. version .. ".tar.gz")
```

On MSYS2, native Windows curl uses a drive-letter file URL such as
`file:///C:/releases/telemetry-1.0.tar.gz`. Use immutable Git tags and versioned
archives: lhelper caches the sources it fetches. Old source cache entries will
be fetched once under the new URL-based cache names when needed.

Packages built from private recipes, and packages that declare dependencies on
them (directly or transitively), use only the local binary package cache.
