# Development Guide

## Architecture

```
mkNixWindows { pkgs, modules }
  → lib.evalModules (specialArgs = { pkgs })
  → assertion/warning checks (HM pattern)
  → collects config.windows.{file, fonts}
  → produces activation script (bash, runs from WSL)
```

Scope: files, fonts, registry-backed settings, environment, and elevated system configuration (via admin scripts). Package management goes through `winget configure` (DSC).

Core files:
- `lib/mk-nix-windows.nix` — evaluator entry point (evalModules + assertion checks + writeShellScriptBin)
- `lib/file-type.nix` — file entry submodule (follows HM's lib/file-type.nix pattern)
- `lib/deploy.nix` — path resolution and deployment script generators
- `modules/assertions.nix` — assertion/warning option declarations (mirrors NixOS/HM)
- `modules/base.nix` — core option declarations (`windows.username`, `windows.file`, `windows.fonts`) + duplicate target assertion
- `modules/admin.nix` — `windows.adminScripts.<name>`: elevated PowerShell bodies → `admin-<name>.ps1`, hash-gated, run with `--elevate`
- `modules/refresh.nix` — `system.refresh.*`: live-apply PowerShell (SPI, broadcasts) and Explorer-restart / sign-out / reboot detection
- `lib/settings.nix` — table-driven registry settings (`{ loc, path, name, kind, refresh }` rows → typed options + registry tree)
- `docs/research/windows-configuration-surfaces.md` — researched registry keys/commands per Windows setting, with confidence tags

## Activation invariants

- **DAG**: sort the full DAG, then drop empty entries. `writeBoundary` is empty but carries "checks before writes" (regression test `checks-before-writes`).
- **State** lives in `$NW_STATE_DIR` (`~/.config/nix-windows/state`): managed HKCU values, env vars, PATH entries, fonts, admin-script stamps, refresh fingerprints. Cleanup removes only what nix-windows itself recorded.
- **Elevation**: never write HKLM or `HKCU\Software\Policies` during activation; route through `windows.adminScripts` (the registry module does this automatically).
- **HKCU registry writes are non-fatal** (warn and continue); admin scripts are strict.
- **winget cleanup** reads Ids from `winget export` JSON and refuses to run with zero declared packages.

## Adding a registry-backed setting

Add a row to the relevant table (`modules/defaults-shell.nix`, `privacy.nix`, `developer.nix`):
`{ loc = [ "taskbar" "showSeconds" ]; path = "HKCU\\..."; name = "Value"; kind = "bool"; refresh = "explorer"; description = "..."; }`.
Check the key in `docs/research/` first; prefer keys tagged `[doc]` or `[local]`.

## Module patterns (following Home Manager)

- **`specialArgs`** for passing `pkgs` (not `_module.args`)
- **`lib.mkMerge`** for conditional definitions (not `//`)
- **`pkgs.formats.*.generate` → `.source`** for structured data (JSON, TOML)
- **`lib.generators.*` → `.text`** for string serializers (toGitINI)
- **Structured types** (e.g. `gitIniType` for INI, `keybindingType` submodule for VS Code)
- **Internal options** for merge targets (e.g. `programs.git.iniContent`)
- **`source` auto-derived from `text`** in file-type submodule (via `mkDefault` + `pkgs.writeTextFile`)
- **`mkDefault` for schema injection** (komorebi, windows-terminal) — user can override
- **`assertions`/`warnings`** — modules add to `config.assertions` / `config.warnings`; evaluated in `mk-nix-windows.nix`
- **`target`** — deploy path separate from attribute name (default = name)
- **`onChange`** — shell commands run after each file deploy

## Adding a new program module

1. Create `modules/<name>.nix`
2. Declare options under `programs.<name>` with proper types
3. In `config`, use `lib.mkIf cfg.enable (lib.mkMerge [...])` for conditional definitions
4. Map options to `windows.file`
5. Add the module path to `builtinModules` in `flake.nix`
6. Add the module path to `tests/module-list.nix`
7. Add tests in `tests/default.nix`

Template:

```nix
{ config, lib, pkgs, ... }:
let
  cfg = config.programs.<name>;
  jsonFormat = pkgs.formats.json { };
in
{
  options.programs.<name> = {
    enable = lib.mkEnableOption "<name>";
    settings = lib.mkOption {
      inherit (jsonFormat) type;
      default = { };
    };
  };

  config = lib.mkIf cfg.enable {
    windows.file."<target-path>".source =
      jsonFormat.generate "<name>.json" cfg.settings;
  };
}
```

## Runtime path resolution

Path variables (`%USERPROFILE%`, `%APPDATA%`, etc.) are resolved at **runtime** via `cmd.exe` + `wslpath`, not at Nix build time. This handles custom WSL mount points.

## Testing

```bash
nix flake check
nix build .#example
cat ./result/bin/activate-nix-windows
statix check .
nix run nixpkgs#deadnix -- .
nix fmt
```
