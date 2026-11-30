# Keyboard remapping via the Scancode Map (system-wide, no daemon).
# Works everywhere, including UAC prompts and the sign-in screen.
# Admin (HKLM) and requires a reboot.
{ config, lib, ... }:
let
  cfg = config.system.keyboard;

  # Set-1 scancodes; extended keys carry the 0xE0 prefix in the high byte.
  scancodes = {
    Disabled = 0;
    Escape = 1;
    Backspace = 14; # 0x0E
    Tab = 15; # 0x0F
    Enter = 28; # 0x1C
    LeftCtrl = 29; # 0x1D
    LeftShift = 42; # 0x2A
    RightShift = 54; # 0x36
    LeftAlt = 56; # 0x38
    Space = 57; # 0x39
    CapsLock = 58; # 0x3A
    NumLock = 69; # 0x45
    ScrollLock = 70; # 0x46
    F13 = 100; # 0x64
    F14 = 101; # 0x65
    F15 = 102; # 0x66
    # Japanese keyboard keys
    KatakanaHiragana = 112; # 0x70
    Henkan = 121; # 0x79
    Muhenkan = 123; # 0x7B
    HankakuZenkaku = 41; # 0x29 (also ` on US keyboards)
    Backquote = 41;
    # Extended (0xE0xx)
    RightCtrl = 57373; # 0xE01D
    RightAlt = 57400; # 0xE038
    LeftWin = 57435; # 0xE05B
    RightWin = 57436; # 0xE05C
    Menu = 57437; # 0xE05D
    PrintScreen = 57399; # 0xE037
    Insert = 57426; # 0xE052
    Delete = 57427; # 0xE053
    Home = 57415; # 0xE047
    End = 57423; # 0xE04F
    PageUp = 57417; # 0xE049
    PageDown = 57425; # 0xE051
  };

  keyType = lib.types.enum (lib.attrNames scancodes);

  # WORD little-endian
  word = n: [
    (lib.mod n 256)
    (n / 256)
  ];
  dword = n: word (lib.mod n 65536) ++ word (n / 65536);

  # Scancode Map layout: 8-byte header, DWORD count (mappings + 1),
  # then per mapping WORD new + WORD old, then a 4-byte terminator.
  encode =
    remap:
    let
      pairs = lib.mapAttrsToList (from: to: word scancodes.${to} ++ word scancodes.${from}) remap;
    in
    lib.genList (_: 0) 8
    ++ dword (builtins.length pairs + 1)
    ++ lib.concatLists pairs
    ++ [
      0
      0
      0
      0
    ];
in
{
  options.system.keyboard.remap = lib.mkOption {
    type = lib.types.nullOr (lib.types.attrsOf keyType);
    default = null;
    example = {
      CapsLock = "LeftCtrl";
      RightAlt = "KatakanaHiragana";
    };
    description = ''
      System-wide key remapping (Scancode Map): physical key -> resulting key.
      Key names: ${lib.concatStringsSep ", " (lib.attrNames scancodes)}.
      `null` leaves the Scancode Map unmanaged; `{ }` removes it.
      Applied by admin-registry.ps1; takes effect after a reboot.
    '';
  };

  config = lib.mkIf (cfg.remap != null) {
    assertions = map (from: {
      assertion = scancodes ? ${from};
      message = "system.keyboard.remap: unknown key '${from}' (known: ${lib.concatStringsSep ", " (lib.attrNames scancodes)})";
    }) (lib.attrNames cfg.remap);

    system.registry.HKLM.SYSTEM.CurrentControlSet.Control."Keyboard Layout"."Scancode Map" =
      if cfg.remap == { } then
        null
      else
        {
          type = "binary";
          value = encode cfg.remap;
        };

    system.refresh.reboot = [ (builtins.hashString "sha256" (builtins.toJSON cfg.remap)) ];
  };
}
