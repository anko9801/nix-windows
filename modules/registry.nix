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
    if entry.type == "binary" then
      "([byte[]]@(${lib.concatMapStringsSep "," toString entry.value}))"
    else if builtins.isList entry.value then
      "@(${lib.concatMapStringsSep ", " (v: "'${deploy.escapePowerShell (toString v)}'") entry.value})"
    else if builtins.isInt entry.value then
      toString entry.value
    else
      "'${deploy.escapePowerShell (toString entry.value)}'";

  # Coerce a value to a registry entry, or null if it's a branch (nested path segment)
  coerceLeaf =
    v:
    if v == null then
      {
        type = "delete";
        value = null;
      }
    else if v == { _delete = true; } then
      {
        type = "deleteKey";
        value = null;
      }
    else if builtins.isInt v then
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
  shallowKeyDeletes = builtins.filter (
    e: e.entry.type == "deleteKey" && builtins.length (lib.splitString "\\" e.path) < 3
  ) allEntries;
  unknownEntries = builtins.filter (e: e.path != "" && hiveOf e.path == null) allEntries;

  # One "<path>\t<name>" line per managed HKCU value, used to remove values that
  # were dropped from the configuration on the next activation.
  hkcuStateFile = builtins.toFile "nw-registry-hkcu" (
    lib.concatMapStrings (e: "${e.path}\t${e.name}\n") (
      builtins.filter (
        e:
        !(builtins.elem e.entry.type [
          "delete"
          "deleteKey"
        ])
      ) hkcuEntries
    )
  );

  # Reads "<path>\t<name>" lines from $args[0] and removes each value.
  removeStaleScript = ''
    foreach ($line in Get-Content -LiteralPath $args[0] -Encoding UTF8) {
      if (-not $line) { continue }
      $parts = $line -split "`t", 2
      $key = 'Registry::' + $parts[0]
      if ((Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue).PSObject.Properties.Name -contains $parts[1]) {
        Remove-ItemProperty -LiteralPath $key -Name $parts[1] -ErrorAction Stop
        Write-Host ("  removed stale: " + $parts[0] + "\" + $parts[1])
      }
    }
  '';

  cleanupScript = ''
    NW_REG_STATE="$NW_STATE_DIR/registry-hkcu"
    if [ -f "$NW_REG_STATE" ]; then
      NW_REG_STALE="$(mktemp "$WIN_TEMP/nw-reg-stale-XXXXXX.txt")"
      grep -vxF -f "${hkcuStateFile}" "$NW_REG_STATE" > "$NW_REG_STALE" || true
      if [ -s "$NW_REG_STALE" ]; then
        if [ "$DRY_RUN" = "1" ]; then
          sed 's/\t/\\/; s/^/  [dry-run] would remove stale: /' "$NW_REG_STALE"
        else
          NW_PS_STALE="$(mktemp "$WIN_TEMP/nw-XXXXXX.ps1")"
          cat > "$NW_PS_STALE" << '__NW_PS_SCRIPT__'
    ${removeStaleScript}
    __NW_PS_SCRIPT__
          powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass \
            -File "$(wslpath -w "$NW_PS_STALE")" "$(wslpath -w "$NW_REG_STALE")"
          rm -f "$NW_PS_STALE"
        fi
      fi
      rm -f "$NW_REG_STALE"
    fi
    if [ "$DRY_RUN" != "1" ]; then
      cp -f "${hkcuStateFile}" "$NW_REG_STATE"
    fi
  '';

  # An empty value name addresses the key's (Default) value.
  psName = name: if name == "" then "(default)" else name;

  # strict = true (admin scripts): abort on the first failure.
  # strict = false (HKCU during activation): warn and keep going, so one
  # protected value (e.g. TaskbarDa under UCPD on 24H2+) does not block the rest.
  onError =
    strict: what:
    if strict then
      "Write-Error \"${what}: $_\"; throw"
    else
      "Write-Warning \"${what}: $_\"; $script:nwRegFailed++";

  mkPathCommands =
    strict: path: entries:
    let
      esc = deploy.escapePowerShell;
      key = "Registry::${esc path}";
      setEntries = builtins.filter (
        e:
        !(builtins.elem e.entry.type [
          "delete"
          "deleteKey"
        ])
      ) entries;
      deleteEntries = builtins.filter (e: e.entry.type == "delete") entries;
      deleteKeyEntries = builtins.filter (e: e.entry.type == "deleteKey") entries;
      ensurePath =
        lib.optionalString (setEntries != [ ])
          "try { if (!(Test-Path '${key}')) { New-Item -Path '${key}' -Force | Out-Null } } catch { ${onError strict "Failed to create registry path '${esc path}'"} }\n";
      setProps = lib.concatMapStrings (
        e:
        "try { Set-ItemProperty -Path '${key}' -Name '${esc (psName e.name)}' -Value ${formatPsValue e.entry} -Type ${psType.${e.entry.type}} -Force -ErrorAction Stop } catch { ${onError strict "Failed to set '${esc e.name}' at '${esc path}'"} }\n"
      ) setEntries;
      deleteProps = lib.concatMapStrings (
        e:
        "try { if ((Get-ItemProperty -LiteralPath '${key}' -ErrorAction SilentlyContinue).PSObject.Properties.Name -contains '${esc (psName e.name)}') { Remove-ItemProperty -LiteralPath '${key}' -Name '${esc (psName e.name)}' -ErrorAction Stop } } catch { ${onError strict "Failed to delete '${esc e.name}' at '${esc path}'"} }\n"
      ) deleteEntries;
      deleteKeys = lib.concatMapStrings (
        e:
        let
          keyPath = "${path}\\${e.name}";
          sub = "Registry::${esc keyPath}";
        in
        "try { if (Test-Path -LiteralPath '${sub}') { Remove-Item -LiteralPath '${sub}' -Recurse -Force -ErrorAction Stop } } catch { ${onError strict "Failed to delete key '${esc keyPath}'"} }\n"
      ) deleteKeyEntries;
    in
    ensurePath + setProps + deleteProps + deleteKeys;

  mkRegistryScript =
    strict: entries:
    lib.optionalString (!strict) "$script:nwRegFailed = 0\n"
    + lib.concatStrings (
      lib.mapAttrsToList (mkPathCommands strict) (builtins.groupBy (e: e.path) entries)
    )
    + lib.optionalString (!strict) ''
      if ($script:nwRegFailed -gt 0) { Write-Host "  Warning: $script:nwRegFailed registry value(s) could not be written (see warnings above)" }
    '';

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
      null -> delete the value, { _delete = true; } -> delete the whole key
      (recursively), or { type, value } for full control
      (expandString, qword, binary). Use "" as the name for a key's (Default) value.
      HKCU writes that fail (e.g. values protected by UCPD) produce a warning
      instead of aborting activation.
      HKCU entries are applied during activation. HKLM entries, and HKCU entries under
      Software\Policies (which standard users cannot write), go into an admin script
      (~/.config/nix-windows/admin-registry.ps1, see windows.adminScripts).
    '';
  };

  options.system.registryCleanup = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = ''
      Remove HKCU values that a previous activation set but that are no longer
      declared. Only values nix-windows itself set are tracked, so removing one
      from the configuration lets Windows fall back to its default.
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
      }) unknownEntries
      ++ map (e: {
        assertion = false;
        message = "system.registry: refusing to delete shallow key '${e.path}\\${e.name}' (the key must be at least 4 levels deep, e.g. HKCU\\Software\\Vendor\\Key)";
      }) shallowKeyDeletes;

    # Always present so stale values are cleaned up even after the last
    # registry entry is removed from the configuration.
    system.activationScripts.registry = dag.entryAfter [ "fonts" ] (
      lib.optionalString (hkcuEntries != [ ]) ''
        echo "[registry] Setting ${countEntries hkcuEntries} HKCU key(s)..."
        ${deploy.mkPowerShellExec (mkRegistryScript false hkcuEntries)}
      ''
      + lib.optionalString config.system.registryCleanup cleanupScript
      + lib.optionalString (elevatedEntries != [ ]) ''
        echo "[registry] ${countEntries elevatedEntries} key(s) need elevation (admin-registry.ps1)"
      ''
    );

    windows.adminScripts = lib.mkIf (elevatedEntries != [ ]) {
      registry = mkRegistryScript true elevatedEntries;
    };
  };
}
