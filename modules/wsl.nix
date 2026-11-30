# WSL configuration
# Manages both:
#   .wslconfig  → %USERPROFILE%/.wslconfig  (global VM settings, Windows-side)
#   wsl.conf    → %USERPROFILE%/.config/wsl/wsl.conf (per-distro, staged for /etc/)
{
  config,
  lib,
  dag,
  ...
}:
let
  cfg = config.programs.wsl;

  primitiveType =
    with lib.types;
    oneOf [
      bool
      int
      float
      str
    ];

  sectionType = lib.types.attrsOf primitiveType;

  toINI =
    sections:
    lib.generators.toINI {
      mkKeyValue = lib.generators.mkKeyValueDefault {
        mkValueString = v: if builtins.isBool v then if v then "true" else "false" else toString v;
      } "=";
    } sections;
in
{
  options.programs.wsl = {
    enable = lib.mkEnableOption "WSL configuration";

    # .wslconfig (Windows-side, global)
    settings = lib.mkOption {
      type = sectionType;
      default = { };
      description = "[wsl2] section of .wslconfig.";
    };

    experimental = lib.mkOption {
      type = sectionType;
      default = { };
      description = "[experimental] section of .wslconfig.";
    };

    # wsl.conf (Linux-side, per-distro)
    conf = lib.mkOption {
      type = lib.types.attrsOf sectionType;
      default = { };
      example = {
        boot.systemd = true;
        interop.enabled = true;
      };
      description = "wsl.conf sections (boot, network, interop, automount, user).";
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      (lib.mkIf (cfg.settings != { } || cfg.experimental != { }) {
        windows.file."%USERPROFILE%/.wslconfig" = {
          text = toINI (
            lib.filterAttrs (_: v: v != { }) {
              wsl2 = cfg.settings;
              inherit (cfg) experimental;
            }
          );
          onChange = ''
            echo "  note: .wslconfig changed; run 'wsl --shutdown' (stops all distros) to apply it"
          '';
        };
      })

      (lib.mkIf (cfg.conf != { }) {
        windows.file."%USERPROFILE%/.config/wsl/wsl.conf".text = toINI cfg.conf;

        # wsl.conf is only staged (writing /etc needs root inside the distro);
        # tell the user when the running distro's copy differs.
        system.activationScripts.wsl-conf = dag.entryAfter [ "files" ] ''
          if [ -f "$WIN_USERPROFILE/.config/wsl/wsl.conf" ] && ! cmp -s "$WIN_USERPROFILE/.config/wsl/wsl.conf" /etc/wsl.conf 2>/dev/null; then
            echo "[wsl] /etc/wsl.conf differs from the managed copy; to apply it in this distro:"
            echo "  sudo cp '$WIN_USERPROFILE/.config/wsl/wsl.conf' /etc/wsl.conf && wsl.exe --terminate \"\$WSL_DISTRO_NAME\""
          fi
        '';
      })
    ]
  );
}
