# Table-driven registry settings.
#
# A setting row:
#   {
#     loc = [ "taskbar" "showSeconds" ];        # option path under the module's prefix
#     path = "HKCU\\Software\\...\\Advanced";   # registry key
#     name = "ShowSecondsInSystemClock";        # value name
#     kind = "bool";                            # see `kinds` below
#     refresh = "live";                         # "live" | "explorer" | "signout" | "reboot"
#     description = "...";
#   }
#
# kinds:
#   "bool"          true -> 1, false -> 0 (REG_DWORD)
#   "invbool"       true -> 0, false -> 1
#   "boolString"    true -> "1", false -> "0" (REG_SZ, Control Panel style)
#   { enum = { name = int; ... }; }   enum option mapped to a DWORD
#   { values = bool -> value; type = <option type>; }   custom mapping; may return
#                                     null (delete the value) or { _delete = true; }
{ lib }:
let
  inherit (lib) types;

  optionTypeOf =
    kind:
    if kind == "bool" || kind == "invbool" || kind == "boolString" then
      types.bool
    else if kind ? enum then
      types.enum (lib.attrNames kind.enum)
    else
      kind.type or (throw "settings: unknown kind");

  valueOf =
    kind: v:
    if kind == "bool" then
      (if v then 1 else 0)
    else if kind == "invbool" then
      (if v then 0 else 1)
    else if kind == "boolString" then
      (
        if v then
          {
            type = "string";
            value = "1";
          }
        else
          {
            type = "string";
            value = "0";
          }
      )
    else if kind ? enum then
      kind.enum.${v}
    else
      kind.values v;

  enumDoc =
    kind: lib.optionalString (kind ? enum) " (${lib.concatStringsSep ", " (lib.attrNames kind.enum)})";

  refreshDoc =
    refresh:
    {
      live = "";
      explorer = " Takes effect after Explorer restarts (see system.defaults.restartExplorer).";
      signout = " Takes effect at next sign-in.";
      reboot = " Takes effect after a reboot.";
    }
    .${refresh};
in
rec {
  # Option declarations for a list of rows: nested attrset of nullable options.
  mkOptions =
    rows:
    lib.foldl' lib.recursiveUpdate { } (
      map (
        row:
        lib.setAttrByPath row.loc (
          lib.mkOption {
            type = types.nullOr (optionTypeOf row.kind);
            default = null;
            description = row.description + enumDoc row.kind + refreshDoc (row.refresh or "live");
          }
        )
      ) rows
    );

  # Rows whose option is set, paired with their registry value.
  activeRows =
    cfg: rows:
    lib.concatMap (
      row:
      let
        v = lib.attrByPath row.loc null cfg;
      in
      lib.optional (v != null) (row // { value = valueOf row.kind v; })
    ) rows;

  # Nested system.registry tree for active rows. Each row may write several
  # values: `name` may be a list of value names sharing the same mapping.
  toRegistry =
    active:
    lib.foldl' lib.recursiveUpdate { } (
      lib.concatMap (
        row:
        map (name: lib.setAttrByPath (lib.splitString "\\" row.path ++ [ name ]) row.value) (
          lib.toList row.name
        )
      ) active
    );

  # Stable fingerprint of active rows with a given refresh kind, used to detect
  # whether anything needing that refresh changed since the last activation.
  fingerprint =
    refresh: active:
    builtins.hashString "sha256" (
      builtins.toJSON (
        map (r: {
          inherit (r) path name value;
        }) (builtins.filter (r: (r.refresh or "live") == refresh) active)
      )
    );

  hasRefresh = refresh: active: builtins.any (r: (r.refresh or "live") == refresh) active;
}
