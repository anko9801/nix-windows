# Windows Registry management via PowerShell
{
  config,
  lib,
  deploy,
  dag,
  ...
}:
let

  psType = {
    string = "String";
    expandString = "ExpandString";
    multiString = "MultiString";
    dword = "DWord";
    qword = "QWord";
    binary = "Binary";
  };

  validTypes = builtins.attrNames psType;

  formatPsValue =
    entry:
    if builtins.isList entry.value then
      "@(${lib.concatMapStringsSep ", " (v: "'${deploy.escapePowerShell (toString v)}'") entry.value})"
    else if builtins.isInt entry.value then
      toString entry.value
    else
      "'${deploy.escapePowerShell (toString entry.value)}'";

  # Coerce a value to a registry entry, or null if it's a branch (nested path segment)
  coerceLeaf =
    v:
    if builtins.isInt v then
      {
        type = "dword";
        value = v;
      }
    else if builtins.isString v then
      {
        type = "string";
        value = v;
      }
    else if builtins.isList v then
      {
        type = "multiString";
        value = map toString v;
      }
    else if builtins.isAttrs v && v ? type && v ? value then
      if builtins.elem v.type validTypes then
        v
      else
        throw "system.registry: invalid type '${v.type}' (valid: ${lib.concatStringsSep ", " validTypes})"
    else
      null;

  # Recursively walk nested attrset, collecting { path, name, entry } triples
  collectEntries =
    prefix: tree:
    lib.concatLists (
      lib.mapAttrsToList (
        key: v:
        let
          leaf = coerceLeaf v;
          fullPath = if prefix == "" then key else "${prefix}\\${key}";
        in
        if leaf != null then
          [
            {
              path = prefix;
              name = key;
              entry = leaf;
            }
          ]
        else if builtins.isAttrs v then
          collectEntries fullPath v
        else
          throw "system.registry: invalid value at ${fullPath}"
      ) tree
    );

  allEntries = collectEntries "" config.system.registry;

  hiveOf =
    path:
    if path == "HKCU" || lib.hasPrefix "HKCU\\" path then
      "HKCU"
    else if path == "HKLM" || lib.hasPrefix "HKLM\\" path then
      "HKLM"
    else
      null;

  # HKCU\Software\Policies is ACL-protected: standard users can read but not write it,
  # so Set-ItemProperty fails with "Requested registry access is not allowed".
  # Entries there must be applied from an elevated shell, like HKLM.
  isProtectedHkcu =
    path:
    let
      p = lib.toLower path;
    in
    p == "hkcu\\software\\policies" || lib.hasPrefix "hkcu\\software\\policies\\" p;

  rootEntries = builtins.filter (e: e.path == "") allEntries;
  hkcuEntries = builtins.filter (e: hiveOf e.path == "HKCU" && !isProtectedHkcu e.path) allEntries;
  elevatedEntries = builtins.filter (
    e: hiveOf e.path == "HKLM" || (hiveOf e.path == "HKCU" && isProtectedHkcu e.path)
  ) allEntries;
  unknownEntries = builtins.filter (e: e.path != "" && hiveOf e.path == null) allEntries;

  adminScriptPath = "%USERPROFILE%/.config/nix-windows/admin-registry.ps1";

  mkPathCommands =
    path: entries:
    let
      esc = deploy.escapePowerShell;
      ensurePath = "try { if (!(Test-Path 'Registry::${esc path}')) { New-Item -Path 'Registry::${esc path}' -Force | Out-Null } } catch { Write-Error \"Failed to create registry path '${esc path}': $_\"; throw }";
      setProps = lib.concatMapStringsSep "\n" (
        e:
        "try { Set-ItemProperty -Path 'Registry::${esc path}' -Name '${esc e.name}' -Value ${formatPsValue e.entry} -Type ${psType.${e.entry.type}} -Force } catch { Write-Error \"Failed to set '${esc e.name}' at '${esc path}': $_\"; throw }"
      ) entries;
    in
    ensurePath + "\n" + setProps;

  mkRegistryScript =
    entries:
    lib.concatStringsSep "\n" (
      lib.mapAttrsToList mkPathCommands (builtins.groupBy (e: e.path) entries)
    );

  countEntries = entries: toString (builtins.length entries);
in
{
  options.system.registry = lib.mkOption {
    type = lib.types.anything;
    default = { };
    description = ''
      Windows Registry entries to manage.
      Use nested attrsets for paths: system.registry.HKCU.Software.Microsoft...
      Leaf values: int -> REG_DWORD, string -> REG_SZ, list -> REG_MULTI_SZ,
      or { type, value } for full control (expandString, qword, binary).
      HKCU entries are applied during activation. HKLM entries, and HKCU entries under
      Software\Policies (which standard users cannot write), go into an admin script
      (~/.config/nix-windows/admin-registry.ps1) to run from an elevated PowerShell.
    '';
  };

  config = {
    assertions =
      map (e: {
        assertion = false;
        message = "system.registry: value '${e.name}' set at root level (must be nested under HKCU or HKLM)";
      }) rootEntries
      ++ map (e: {
        assertion = false;
        message = "system.registry path '${e.path}' has unsupported hive prefix (use HKCU or HKLM)";
      }) unknownEntries;

    system.activationScripts.registry = lib.mkIf (hkcuEntries != [ ] || elevatedEntries != [ ]) (
      dag.entryAfter [ "fonts" ] (
        lib.optionalString (hkcuEntries != [ ]) ''
          echo "[registry] Setting ${countEntries hkcuEntries} HKCU key(s)..."
          ${deploy.mkPowerShellExec (mkRegistryScript hkcuEntries)}
        ''
        + lib.optionalString (elevatedEntries != [ ]) ''
          echo "[registry] ${countEntries elevatedEntries} key(s) need elevation; run from an elevated PowerShell:"
          echo "  $(wslpath -w "$WIN_USERPROFILE")\\.config\\nix-windows\\admin-registry.ps1"
        ''
      )
    );

    windows.file = lib.mkIf (elevatedEntries != [ ]) {
      ${adminScriptPath} = {
        source = builtins.toFile "admin-registry.ps1" ''
          # Generated by nix-windows — run from elevated PowerShell
          #Requires -RunAsAdministrator
          ${mkRegistryScript elevatedEntries}
        '';
      };
    };
  };
}
