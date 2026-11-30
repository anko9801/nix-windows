# Making settings take effect after they are written.
#
# Modules contribute:
#   system.refresh.powershell   PowerShell run after the registry step on every
#                               activation (idempotent live-apply calls such as
#                               SystemParametersInfo or WM_SETTINGCHANGE)
#   system.refresh.explorer     fingerprints of settings read only at Explorer start
#   system.refresh.signout      fingerprints of settings read only at sign-in
#   system.refresh.reboot       fingerprints of settings read only at boot
#
# A fingerprint list that differs from the previous activation means something
# needing that refresh changed: Explorer is restarted (opt-in) or a notice is
# printed. Fingerprints are stored in $NW_STATE_DIR.
{
  config,
  lib,
  dag,
  deploy,
  ...
}:
let
  cfg = config.system.refresh;

  fp = kind: builtins.hashString "sha256" (builtins.toJSON (lib.sort lib.lessThan cfg.${kind}));

  # Shell: sets NW_REFRESH_CHANGED=1 when the stored fingerprint differs.
  checkChanged = kind: ''
    NW_REFRESH_STATE="$NW_STATE_DIR/refresh-${kind}"
    NW_REFRESH_CHANGED=0
    if [ "$(cat "$NW_REFRESH_STATE" 2>/dev/null)" != "${fp kind}" ]; then
      NW_REFRESH_CHANGED=1
    fi
    if [ "$DRY_RUN" != "1" ]; then
      echo "${fp kind}" > "$NW_REFRESH_STATE"
    fi
  '';

  explorerScript = ''
    ${checkChanged "explorer"}
    if [ "$NW_REFRESH_CHANGED" = "1" ]; then
      ${
        if config.system.defaults.restartExplorer == "ifNeeded" then
          ''
            if [ "$DRY_RUN" = "1" ]; then
              echo "  [dry-run] would restart Explorer"
            else
              echo "  restarting Explorer to apply shell settings..."
              powershell.exe -NoProfile -NonInteractive -Command \
                "Stop-Process -Name explorer -Force; Start-Sleep -Seconds 2; if (-not (Get-Process explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe }"
            fi
          ''
        else
          ''
            echo "  note: some shell settings apply after Explorer restarts (sign out, or set system.defaults.restartExplorer = \"ifNeeded\")"
          ''
      }
    fi
  '';

  noticeScript = kind: msg: ''
    ${checkChanged kind}
    if [ "$NW_REFRESH_CHANGED" = "1" ]; then
      echo "  note: ${msg}"
      NW_NOTICES="''${NW_NOTICES:-}${msg}; "
    fi
  '';
in
{
  options.system.refresh = {
    powershell = lib.mkOption {
      type = lib.types.lines;
      default = "";
      internal = true;
      description = "PowerShell run after the registry step to apply settings live.";
    };
    explorer = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      internal = true;
      description = "Fingerprints of settings that need an Explorer restart.";
    };
    signout = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      internal = true;
      description = "Fingerprints of settings that need a sign-out.";
    };
    reboot = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      internal = true;
      description = "Fingerprints of settings that need a reboot.";
    };
  };

  options.system.defaults.restartExplorer = lib.mkOption {
    type = lib.types.enum [
      "never"
      "ifNeeded"
    ];
    default = "never";
    description = ''
      Whether to restart Explorer when a setting that is only read at Explorer
      start changed. Restarting closes open File Explorer windows.
    '';
  };

  config.system.activationScripts.refresh = dag.entryAfter [ "registry" "environment" ] (
    lib.optionalString (cfg.powershell != "") ''
      echo "[refresh] Applying settings..."
      ${deploy.mkPowerShellExec cfg.powershell}
    ''
    + lib.optionalString (cfg.explorer != [ ]) explorerScript
    + lib.optionalString (cfg.signout != [ ]) (
      noticeScript "signout" "some settings take effect at next sign-in"
    )
    + lib.optionalString (cfg.reboot != [ ]) (
      noticeScript "reboot" "some settings take effect after a reboot (once their admin script has run)"
    )
  );
}
