# Windows optional features and capabilities (Features on Demand).
# Only listed items are managed; nothing unlisted is ever disabled.
{
  config,
  lib,
  deploy,
  ...
}:
let
  esc = deploy.escapePowerShell;
  features = config.windows.optionalFeatures;
  capabilities = config.windows.capabilities;

  featureCmd = name: enable: ''
    $f = Get-WindowsOptionalFeature -Online -FeatureName '${esc name}' -ErrorAction SilentlyContinue
    ${
      if enable then
        ''
          if (-not $f) { throw "Optional feature '${esc name}' does not exist on this edition of Windows" }
          if ($f.State -ne 'Enabled') {
            Write-Host "  enabling feature: ${esc name}"
            $r = Enable-WindowsOptionalFeature -Online -FeatureName '${esc name}' -All -NoRestart
            if ($r.RestartNeeded) { $restartNeeded = $true }
          }
        ''
      else
        ''
          if ($f -and $f.State -eq 'Enabled') {
            Write-Host "  disabling feature: ${esc name}"
            $r = Disable-WindowsOptionalFeature -Online -FeatureName '${esc name}' -NoRestart
            if ($r.RestartNeeded) { $restartNeeded = $true }
          }
        ''
    }
  '';

  capabilityCmd = name: enable: ''
    $c = Get-WindowsCapability -Online -Name '${esc name}' -ErrorAction SilentlyContinue
    ${
      if enable then
        ''
          if (-not $c -or -not $c.Name) { throw "Capability '${esc name}' not found (use the exact name from Get-WindowsCapability -Online)" }
          if ($c.State -ne 'Installed') {
            Write-Host "  adding capability: ${esc name}"
            $r = Add-WindowsCapability -Online -Name '${esc name}'
            if ($r.RestartNeeded) { $restartNeeded = $true }
          }
        ''
      else
        ''
          if ($c -and $c.State -eq 'Installed') {
            Write-Host "  removing capability: ${esc name}"
            $r = Remove-WindowsCapability -Online -Name '${esc name}'
            if ($r.RestartNeeded) { $restartNeeded = $true }
          }
        ''
    }
  '';

  script = ''
    $restartNeeded = $false
    ${lib.concatStrings (lib.mapAttrsToList featureCmd features)}
    ${lib.concatStrings (lib.mapAttrsToList capabilityCmd capabilities)}
    if ($restartNeeded) { Write-Host "  A restart is required to finish changing Windows features." }
  '';

  hasAny = features != { } || capabilities != { };
in
{
  options.windows = {
    optionalFeatures = lib.mkOption {
      type = lib.types.attrsOf lib.types.bool;
      default = { };
      example = {
        VirtualMachinePlatform = true;
        "Containers-DisposableClientVM" = true;
        SMB1Protocol = false;
      };
      description = ''
        Windows optional features (Get-WindowsOptionalFeature -Online) to enable
        (true) or disable (false). Applied by admin-features.ps1; most need a reboot.
      '';
    };

    capabilities = lib.mkOption {
      type = lib.types.attrsOf lib.types.bool;
      default = { };
      example = {
        "OpenSSH.Server~~~~0.0.1.0" = true;
        "WMIC~~~~" = false;
      };
      description = ''
        Windows capabilities / Features on Demand (Get-WindowsCapability -Online)
        to add (true) or remove (false). Use exact names. Applied by admin-features.ps1.
      '';
    };
  };

  config = lib.mkIf hasAny {
    windows.adminScripts.features = script;
    system.refresh.reboot = [
      (builtins.hashString "sha256" (builtins.toJSON { inherit features capabilities; }))
    ];
  };
}
