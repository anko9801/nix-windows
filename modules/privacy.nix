# Privacy, suggestions and ads (system.defaults.privacy).
# Per-user (HKCU) settings; see docs/research for sources.
{ config, lib, ... }:
let
  settings = import ../lib/settings.nix { inherit lib; };
  cfg = config.system.defaults;

  cdm = "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\ContentDeliveryManager";

  rows = [
    {
      loc = [
        "privacy"
        "advertisingId"
      ];
      path = "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\AdvertisingInfo";
      name = "Enabled";
      kind = "bool";
      description = "Let apps use the advertising ID.";
    }
    {
      loc = [
        "privacy"
        "tailoredExperiences"
      ];
      path = "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Privacy";
      name = "TailoredExperiencesWithDiagnosticDataEnabled";
      kind = "bool";
      description = "Tailored experiences based on diagnostic data.";
    }
    {
      loc = [
        "privacy"
        "websiteLanguageAccess"
      ];
      path = "HKCU\\Control Panel\\International\\User Profile";
      name = "HttpAcceptLanguageOptOut";
      kind = "invbool";
      description = "Let websites access the language list.";
    }
    {
      loc = [
        "privacy"
        "suggestions"
      ];
      path = cdm;
      name = [
        "SubscribedContent-338393Enabled"
        "SubscribedContent-353694Enabled"
        "SubscribedContent-353696Enabled"
        "SystemPaneSuggestionsEnabled"
        "SoftLandingEnabled"
      ];
      kind = "bool";
      description = "Suggested content, tips and suggestions in Settings and Start.";
    }
    {
      loc = [
        "privacy"
        "silentAppInstalls"
      ];
      path = cdm;
      name = [
        "SilentInstalledAppsEnabled"
        "PreInstalledAppsEnabled"
        "OemPreInstalledAppsEnabled"
      ];
      kind = "bool";
      description = "Let Windows silently install suggested apps.";
    }
    {
      loc = [
        "privacy"
        "lockScreenTips"
      ];
      path = cdm;
      name = [
        "RotatingLockScreenOverlayEnabled"
        "SubscribedContent-338387Enabled"
      ];
      kind = "bool";
      description = "Fun facts, tips and tricks on the lock screen.";
    }
    {
      loc = [
        "privacy"
        "feedbackRequests"
      ];
      path = "HKCU\\Software\\Microsoft\\Siuf\\Rules";
      name = "NumberOfSIUFInPeriod";
      kind = {
        type = lib.types.bool;
        values = v: if v then null else 0;
      };
      description = "Let Windows ask for feedback.";
    }
    {
      loc = [
        "privacy"
        "inkingAndTypingPersonalization"
      ];
      path = "HKCU\\Software\\Microsoft\\InputPersonalization";
      name = [
        "RestrictImplicitInkCollection"
        "RestrictImplicitTextCollection"
      ];
      kind = "invbool";
      description = "Inking and typing personalization (custom dictionary from your input).";
    }
  ];

  active = settings.activeRows cfg rows;

  consentStore = "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\CapabilityAccessManager\\ConsentStore";
in
{
  options.system.defaults = lib.recursiveUpdate (settings.mkOptions rows) {
    privacy.appPermissions = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.enum [
          "allow"
          "deny"
        ]
      );
      default = { };
      example = {
        location = "deny";
        microphone = "allow";
        webcam = "allow";
      };
      description = ''
        Per-user app permissions (Settings > Privacy & security > App permissions),
        keyed by capability name under ConsentStore, e.g. location, webcam,
        microphone, contacts, appointments, phoneCallHistory, userNotificationListener.
      '';
    };
  };

  config.system.registry = lib.mkMerge [
    (lib.mkIf (active != [ ]) (settings.toRegistry active))
    (lib.mkIf (cfg.privacy.appPermissions != { }) (
      lib.foldl' lib.recursiveUpdate { } (
        lib.mapAttrsToList (
          cap: value:
          lib.setAttrByPath (
            lib.splitString "\\" consentStore
            ++ [
              cap
              "Value"
            ]
          ) (if value == "allow" then "Allow" else "Deny")
        ) cfg.privacy.appPermissions
      )
    ))
  ];
}
