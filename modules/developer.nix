# Developer settings (system.developer).
# HKLM values are routed to admin-registry.ps1 by the registry module.
{ config, lib, ... }:
let
  settings = import ../lib/settings.nix { inherit lib; };
  cfg = config.system;

  rows = [
    {
      loc = [
        "developer"
        "developerMode"
      ];
      path = "HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\AppModelUnlock";
      name = [
        "AllowDevelopmentWithoutDevLicense"
        "AllowAllTrustedApps"
      ];
      kind = "bool";
      description = "Developer Mode: unprivileged symlinks and sideloading of loose-file apps (admin).";
    }
    {
      loc = [
        "developer"
        "longPaths"
      ];
      path = "HKLM\\SYSTEM\\CurrentControlSet\\Control\\FileSystem";
      name = "LongPathsEnabled";
      kind = "bool";
      refresh = "reboot";
      description = "Allow Win32 paths longer than 260 characters for long-path-aware apps (admin).";
    }
    {
      loc = [
        "developer"
        "sudo"
      ];
      path = "HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Sudo";
      name = "Enabled";
      kind = {
        enum = {
          disabled = 0;
          forceNewWindow = 1;
          disableInput = 2;
          inline = 3;
        };
      };
      description = "sudo for Windows (24H2+, admin)";
    }
    {
      loc = [
        "developer"
        "consoleVirtualTerminal"
      ];
      path = "HKCU\\Console";
      name = "VirtualTerminalLevel";
      kind = "bool";
      description = "Interpret ANSI/VT escape sequences in classic console (conhost) windows.";
    }
  ];

  active = settings.activeRows cfg rows;

  terminals = {
    windowsTerminal = {
      DelegationConsole = "{2EACA947-7F5F-4CFA-BA87-8F7FBEEFBE69}";
      DelegationTerminal = "{E12CFF52-A866-4C77-9A90-F570A7AA2C6B}";
    };
    conhost = {
      DelegationConsole = "{B23D10C0-E52E-411E-9D5B-C09FDF709C7D}";
      DelegationTerminal = "{B23D10C0-E52E-411E-9D5B-C09FDF709C7D}";
    };
    letWindowsDecide = {
      DelegationConsole = "{00000000-0000-0000-0000-000000000000}";
      DelegationTerminal = "{00000000-0000-0000-0000-000000000000}";
    };
  };
in
{
  options.system = lib.recursiveUpdate (settings.mkOptions rows) {
    developer.defaultTerminal = lib.mkOption {
      type = lib.types.nullOr (lib.types.enum (lib.attrNames terminals));
      default = null;
      description = "Default terminal application for console programs.";
    };
  };

  config.system = {
    registry = lib.mkMerge [
      (lib.mkIf (active != [ ]) (settings.toRegistry active))
      (lib.mkIf (cfg.developer.defaultTerminal != null) {
        HKCU.Console."%%Startup" = terminals.${cfg.developer.defaultTerminal};
      })
    ];
    refresh.reboot = lib.optional (settings.hasRefresh "reboot" active) (
      settings.fingerprint "reboot" active
    );
  };
}
