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
        # tell the user when the running distro's copy differs in substance.
        # Compare normalized "section.key=value" lines so that comments, blank
        # lines, spacing around "=", quoted values, case of keys/booleans and
        # ordering do not count as differences.
        system.activationScripts.wsl-conf = dag.entryAfter [ "files" ] ''
          nw_wsl_conf_normalize() {
            awk '
              { sub(/\r$/, "") }
              /^[ \t]*([#;]|$)/ { next }
              /^[ \t]*\[/ { s = tolower($0); gsub(/[ \t\[\]]/, "", s); next }
              {
                i = index($0, "=")
                if (i == 0) next
                k = substr($0, 1, i - 1); v = substr($0, i + 1)
                gsub(/^[ \t]+|[ \t]+$/, "", k); gsub(/^[ \t]+|[ \t]+$/, "", v)
                if (v ~ /^".*"$/) v = substr(v, 2, length(v) - 2)
                if (tolower(v) == "true" || tolower(v) == "false") v = tolower(v)
                print s "." tolower(k) "=" v
              }
            ' "$1" | LC_ALL=C sort
          }
          if [ -f "$WIN_USERPROFILE/.config/wsl/wsl.conf" ] && {
            [ ! -f /etc/wsl.conf ] ||
            [ "$(nw_wsl_conf_normalize "$WIN_USERPROFILE/.config/wsl/wsl.conf")" != "$(nw_wsl_conf_normalize /etc/wsl.conf)" ]
          }; then
            echo "[wsl] /etc/wsl.conf differs from the managed copy; to apply it in this distro:"
            echo "  sudo cp '$WIN_USERPROFILE/.config/wsl/wsl.conf' /etc/wsl.conf && wsl.exe --terminate \"\$WSL_DISTRO_NAME\""
          fi
        '';
      })
    ]
  );
}
