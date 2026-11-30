# nix-windows

[![CI](https://github.com/anko9801/nix-windows/actions/workflows/ci.yml/badge.svg)](https://github.com/anko9801/nix-windows/actions/workflows/ci.yml)

Declarative Windows configuration — packages, dotfiles, services, and registry — defined in Nix, deployed from WSL.

Built on `lib.evalModules`, the same module system as NixOS and Home Manager.

## Quick Start

```nix
# flake.nix
{
  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    nix-windows.url = "github:anko9801/nix-windows";
  };

  outputs = { nixpkgs, nix-windows, ... }:
    let
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
    in {
      packages.x86_64-linux.windows = nix-windows.lib.mkNixWindows {
        inherit pkgs;
        modules = nix-windows.nixWindowsModules.default ++ [
          {
            system.stateVersion = 1;
            windows.username = "your-username";

            programs.git = {
              enable = true;
              settings.user = {
                name = "Your Name";
                email = "you@example.com";
              };
            };

            system.defaults = {
              appearance.appsTheme = "dark";
              explorer.showFileExtensions = true;
              explorer.showHiddenFiles = true;
            };

            windows.fonts = [ pkgs.moralerspace ];
          }
        ];
      };
    };
}
```

```bash
nix run .#windows                   # activate
nix run .#windows -- --dry-run      # preview changes
nix run .#windows -- --elevate      # also run changed admin scripts (UAC prompt)
nix run .#windows -- --list-generations
```

## What You Can Configure

### Program Modules

Typed configuration modules for shells, editors, terminals, window managers, key remappers, and more. Options are type-checked at build time — invalid values are caught before anything touches your system. Modules integrate with each other where it makes sense.

### System Defaults & Registry

`system.defaults` provides typed options for common Windows settings — explorer, taskbar, appearance, input — that map to registry entries automatically. For anything beyond defaults, `system.registry` gives direct HKCU/HKLM access.

```nix
system.defaults = {
  appearance.appsTheme = "dark";
  taskbar = { alignment = 0; showSeconds = true; combineButtons = "never"; };
  start = { showRecommendations = false; layout = "morePins"; };
  explorer = {
    launchTo = 1;                       # This PC
    classicContextMenu = true;          # no "Show more options"
    compactView = true;
    navigationPane = { home = false; gallery = false; };
  };
  multitasking = { snapBar = false; altTabBrowserTabs = "none"; };
  clipboard.history = true;
  input = { keyboardRepeatRate = 31; mouseAcceleration = false; };  # applied live
  privacy = {
    advertisingId = false;
    suggestions = false;
    silentAppInstalls = false;
    appPermissions.location = "deny";
  };
  restartExplorer = "ifNeeded";         # restart Explorer when a shell setting changed
};

system.developer = {
  developerMode = true;
  longPaths = true;
  sudo = "inline";
  defaultTerminal = "windowsTerminal";
};

system.keyboard.remap.CapsLock = "LeftCtrl";   # Scancode Map, after reboot

system.registry.HKCU.Software.MyApp = {
  Setting = "value";
  OldValue = null;                      # delete a value
  Obsolete = { _delete = true; };       # delete a whole key
};
```

Values you stop declaring are cleaned up on the next activation: nix-windows
records which HKCU values, environment variables, PATH entries and fonts it
set, and removes only those (never anything it did not set). HKCU writes that
Windows refuses (for example values protected by UCPD) produce a warning
instead of aborting. Settings that only apply after Explorer restarts, sign-out
or reboot are reported when they change.

### Elevated settings

HKLM values, `HKCU\Software\Policies`, services, scheduled tasks and Windows
features need administrator rights. They are collected into
`~/.config/nix-windows/admin-*.ps1`; activation lists the ones that changed,
and `--elevate` runs them through a UAC prompt. Your own elevated snippets go
into `windows.adminScripts.<name>`.

```nix
windows.optionalFeatures = { VirtualMachinePlatform = true; SMB1Protocol = false; };
windows.capabilities."OpenSSH.Server~~~~0.0.1.0" = true;
```

### Startup Apps, Services, Tasks & Environment

Manage startup apps, Windows services, scheduled tasks, and user environment variables declaratively.

```nix
windows.startup.Flow.command = ''"%LOCALAPPDATA%\FlowLauncher\Flow.Launcher.exe"'';
windows.startup.OneDriveSetup = { command = "OneDriveSetup.exe"; enable = false; };
```

```nix
system.services."ServiceName".startupType = "Manual";

windows.tasks."BackupTask" = {
  executable = "C:\\backup.exe";
  schedule = { type = "daily"; at = "02:00AM"; };
};

environment.variables.EDITOR = "code";
environment.userPath = [ "C:\\Tools" ];
```

### Files

Deploy files to Windows paths, following the same pattern as Home Manager's `home.file`:

```nix
windows.file."%USERPROFILE%/.config/app.conf".text = "key = value";
windows.file."%APPDATA%/app/config.json".source = ./config.json;
```

Path variables (`%USERPROFILE%`, `%APPDATA%`, `%LOCALAPPDATA%`, `%PROGRAMDATA%`) are resolved at runtime via `cmd.exe`. Files are tracked by content hash — external modifications trigger warnings, stale files are cleaned up, and every activation is recorded as a generation.

## Examples

<details>
<summary>Komorebi tiling WM + whkd hotkeys</summary>

```nix
{
  programs.komorebi = {
    enable = true;
    settings = {
      activeWindowBorderEnabled = true;
      activeWindowBorderColour = { r = 150; g = 150; b = 255; a = 255; };
    };
  };

  programs.whkd = {
    enable = true;
    bindings = {
      "alt + h" = "komorebic focus left";
      "alt + j" = "komorebic focus down";
      "alt + k" = "komorebic focus up";
      "alt + l" = "komorebic focus right";
      "alt + shift + h" = "komorebic move left";
      "alt + shift + j" = "komorebic move down";
      "alt + shift + k" = "komorebic move up";
      "alt + shift + l" = "komorebic move right";
    };
  };
}
```

</details>

<details>
<summary>WSL configuration (.wslconfig + wsl.conf)</summary>

```nix
{
  programs.wsl = {
    enable = true;
    settings = {
      memory = "8GB";
      processors = 4;
      swap = "4GB";
      localhostForwarding = true;
    };
    experimental = {
      sparseVhd = true;
      autoMemoryReclaim = "gradual";
    };
    conf = {
      boot.systemd = true;
      interop.enabled = true;
    };
  };
}
```

</details>

<details>
<summary>Winget package management</summary>

```nix
{
  programs.winget = {
    enable = true;
    autoApply = true;
    onActivation.cleanup = true;

    packages = [
      "Microsoft.PowerShell"
      "7zip.7zip"
      "Git.Git"
      { id = "Mozilla.Firefox"; version = "130.0"; }
    ];
  };
}
```

</details>


## Prerequisites

- WSL 2
- Nix with flakes enabled
- Windows 10 (build 19041+) or 11

## Contributing

```bash
nix flake check    # run tests
nix fmt            # format code
```

## License

MIT
