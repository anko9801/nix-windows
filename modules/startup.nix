# Startup apps (per-user Run key + StartupApproved state).
# Entries removed from the configuration are cleaned up by the registry
# module's stale-value tracking.
{ config, lib, ... }:
let
  cfg = config.windows.startup;

  runKey = "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Run";
  approvedKey = "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\StartupApproved\\Run";

  # StartupApproved: 12 bytes, first byte 02 = enabled, 03 = disabled.
  # Without this, an app the user once disabled in Task Manager stays disabled
  # even though its Run value is rewritten.
  approved = enable: {
    type = "binary";
    value = [ (if enable then 2 else 3) ] ++ lib.genList (_: 0) 11;
  };

  command = entry: {
    type = if lib.hasInfix "%" entry.command then "expandString" else "string";
    value = entry.command;
  };

  keyPath = p: lib.splitString "\\" p;
in
{
  options.windows.startup = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          command = lib.mkOption {
            type = lib.types.str;
            example = ''"%LOCALAPPDATA%\FlowLauncher\Flow.Launcher.exe"'';
            description = "Command line to run at sign-in (quote paths with spaces). %VARS% are expanded.";
          };
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Whether the entry is enabled (the Task Manager startup toggle).";
          };
        };
      }
    );
    default = { };
    description = "Programs started at sign-in, keyed by entry name.";
  };

  config.system.registry = lib.mkIf (cfg != { }) (
    lib.recursiveUpdate (lib.setAttrByPath (keyPath runKey) (lib.mapAttrs (_: command) cfg)) (
      lib.setAttrByPath (keyPath approvedKey) (lib.mapAttrs (_: e: approved e.enable) cfg)
    )
  );
}
