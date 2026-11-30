# Windows environment variables and user PATH management
{
  config,
  lib,
  deploy,
  dag,
  ...
}:
let
  esc = deploy.escapePowerShell;

  inherit (config.environment) variables userPath;

  hasVars = variables != { };
  hasPath = userPath != [ ];

  setVarCommands = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (
      name: value: "[Environment]::SetEnvironmentVariable('${esc name}', '${esc value}', 'User')"
    ) variables
  );

  pathEntries = lib.concatStringsSep ";" (map esc userPath);

  pathScript = ''
    $currentPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    $newEntries = '${pathEntries}' -split ';'
    $currentEntries = @()
    if ($currentPath) { $currentEntries = $currentPath -split ';' }
    $merged = [System.Collections.ArrayList]@($currentEntries)
    foreach ($entry in $newEntries) {
      if ($entry -and ($merged -inotcontains $entry)) {
        [void]$merged.Add($entry)
      }
    }
    [Environment]::SetEnvironmentVariable('Path', ($merged -join ';'), 'User')
  '';

  broadcastChange = ''
    if (-not ([System.Management.Automation.PSTypeName]'Win32.NativeMethods').Type) {
      Add-Type -Namespace Win32 -Name NativeMethods -MemberDefinition @"
        [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Auto)]
        public static extern IntPtr SendMessageTimeout(
          IntPtr hWnd, uint Msg, UIntPtr wParam, string lParam,
          uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);
    "@
    }
    $HWND_BROADCAST = [IntPtr]0xffff
    $WM_SETTINGCHANGE = 0x1a
    $result = [UIntPtr]::Zero
    [Win32.NativeMethods]::SendMessageTimeout($HWND_BROADCAST, $WM_SETTINGCHANGE, [UIntPtr]::Zero, 'Environment', 2, 5000, [ref]$result) | Out-Null
  '';

  psScript = lib.concatStringsSep "\n" (
    lib.optional hasVars setVarCommands ++ lib.optional hasPath pathScript ++ [ broadcastChange ]
  );

  # State: one managed variable name / PATH entry per line
  varsStateFile = builtins.toFile "nw-env-variables" (
    lib.concatMapStrings (n: "${n}\n") (lib.attrNames variables)
  );
  pathStateFile = builtins.toFile "nw-env-path" (lib.concatMapStrings (p: "${p}\n") userPath);

  # $args[0]: stale variable names, $args[1]: stale PATH entries (one per line)
  removeStaleScript = ''
    foreach ($name in Get-Content -LiteralPath $args[0] -Encoding UTF8) {
      if ($name -and $null -ne [Environment]::GetEnvironmentVariable($name, 'User')) {
        [Environment]::SetEnvironmentVariable($name, $null, 'User')
        Write-Host "  removed stale variable: $name"
      }
    }
    $stalePath = @(Get-Content -LiteralPath $args[1] -Encoding UTF8 | Where-Object { $_ })
    if ($stalePath.Count -gt 0) {
      $current = [Environment]::GetEnvironmentVariable('Path', 'User')
      if ($current) {
        $kept = @($current -split ';' | Where-Object { $_ -and ($stalePath -inotcontains $_) })
        $removed = @($current -split ';' | Where-Object { $_ -and ($stalePath -icontains $_) })
        if ($removed.Count -gt 0) {
          [Environment]::SetEnvironmentVariable('Path', ($kept -join ';'), 'User')
          foreach ($r in $removed) { Write-Host "  removed stale PATH entry: $r" }
        }
      }
    }
    ${broadcastChange}
  '';

  varCount = toString (builtins.length (lib.attrNames variables));
  pathCount = toString (builtins.length userPath);

  summaryParts =
    lib.optional hasVars "${varCount} variable(s)"
    ++ lib.optional hasPath "${pathCount} PATH entry(ies)";
  summary = lib.concatStringsSep ", " summaryParts;
in
{
  options.environment = {
    variables = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      description = "User-level environment variables to set on Windows.";
    };

    userPath = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Entries to append to the user PATH on Windows (deduplicated).";
    };

    shellInit = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = ''
        PowerShell code executed in all sessions (interactive and non-interactive).
        Inserted into the CurrentUserAllHosts profile before program-specific config.
      '';
    };

    loginShellInit = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = ''
        PowerShell code executed only in the current user's profile.
        Inserted before programs.powershell.profileExtra.
      '';
    };
  };

  config.assertions =
    let
      invalidNames = builtins.filter (name: builtins.match "[A-Za-z_][A-Za-z0-9_]*" name == null) (
        lib.attrNames variables
      );
    in
    map (name: {
      assertion = false;
      message = "environment.variables: invalid name '${name}' (must match [A-Za-z_][A-Za-z0-9_]*)";
    }) invalidNames;

  # Always present so that variables/PATH entries removed from the
  # configuration are cleaned up, even when nothing is declared any more.
  config.system.activationScripts.environment = dag.entryAfter [ "registry" ] (
    lib.optionalString (hasVars || hasPath) ''
      echo "[environment] Setting ${summary}..."
      ${deploy.mkPowerShellExec psScript}
    ''
    + ''
      NW_ENV_VARS_STATE="$NW_STATE_DIR/env-variables"
      NW_ENV_PATH_STATE="$NW_STATE_DIR/env-path"
      NW_ENV_STALE_VARS="$(mktemp "$WIN_TEMP/nw-env-vars-XXXXXX.txt")"
      NW_ENV_STALE_PATH="$(mktemp "$WIN_TEMP/nw-env-path-XXXXXX.txt")"
      if [ -f "$NW_ENV_VARS_STATE" ]; then
        grep -vixF -f "${varsStateFile}" "$NW_ENV_VARS_STATE" > "$NW_ENV_STALE_VARS" || true
      fi
      if [ -f "$NW_ENV_PATH_STATE" ]; then
        grep -vixF -f "${pathStateFile}" "$NW_ENV_PATH_STATE" > "$NW_ENV_STALE_PATH" || true
      fi
      if [ -s "$NW_ENV_STALE_VARS" ] || [ -s "$NW_ENV_STALE_PATH" ]; then
        if [ "$DRY_RUN" = "1" ]; then
          sed 's/^/  [dry-run] would remove stale variable: /' "$NW_ENV_STALE_VARS"
          sed 's/^/  [dry-run] would remove stale PATH entry: /' "$NW_ENV_STALE_PATH"
        else
          echo "[environment] Removing stale entries..."
          NW_PS_STALE="$(mktemp "$WIN_TEMP/nw-XXXXXX.ps1")"
          cat > "$NW_PS_STALE" << '__NW_PS_SCRIPT__'
      ${removeStaleScript}
      __NW_PS_SCRIPT__
          powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$(wslpath -w "$NW_PS_STALE")" \
            "$(wslpath -w "$NW_ENV_STALE_VARS")" "$(wslpath -w "$NW_ENV_STALE_PATH")"
          rm -f "$NW_PS_STALE"
        fi
      fi
      rm -f "$NW_ENV_STALE_VARS" "$NW_ENV_STALE_PATH"
      if [ "$DRY_RUN" != "1" ]; then
        cp -f "${varsStateFile}" "$NW_ENV_VARS_STATE"
        cp -f "${pathStateFile}" "$NW_ENV_PATH_STATE"
      fi
    ''
  );
}
