# More typed Windows shell settings (taskbar, Start, Explorer, multitasking,
# clipboard). Pure HKCU registry values; see docs/research for sources.
{ config, lib, ... }:
let
  settings = import ../lib/settings.nix { inherit lib; };
  cfg = config.system.defaults;

  adv = "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Advanced";
  explorerKey = "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer";
  clsid = "HKCU\\Software\\Classes\\CLSID";

  combine = {
    enum = {
      always = 0;
      whenFull = 1;
      never = 2;
    };
  };

  # Navigation-pane entries are hidden by pinning them out of the namespace
  # tree; showing them again means deleting our override.
  navPaneEntry = guid: what: {
    loc = [
      "explorer"
      "navigationPane"
      what
    ];
    path = "${clsid}\\${guid}";
    name = "System.IsPinnedToNameSpaceTree";
    kind = {
      type = lib.types.bool;
      values = v: if v then null else 0;
    };
    refresh = "explorer";
    description = "Show \"${what}\" in the Explorer navigation pane.";
  };

  rows = [
    # ── Taskbar ──
    {
      loc = [
        "taskbar"
        "showSeconds"
      ];
      path = adv;
      name = "ShowSecondsInSystemClock";
      kind = "bool";
      description = "Show seconds in the taskbar clock.";
    }
    {
      loc = [
        "taskbar"
        "endTask"
      ];
      path = "${adv}\\TaskbarDeveloperSettings";
      name = "TaskbarEndTask";
      kind = "bool";
      description = "Add \"End task\" to the taskbar right-click menu.";
    }
    {
      loc = [
        "taskbar"
        "combineButtons"
      ];
      path = adv;
      name = "TaskbarGlomLevel";
      kind = combine;
      refresh = "explorer";
      description = "Combine taskbar buttons and hide labels on the main display.";
    }
    {
      loc = [
        "taskbar"
        "combineButtonsOtherDisplays"
      ];
      path = adv;
      name = "MMTaskbarGlomLevel";
      kind = combine;
      refresh = "explorer";
      description = "Combine taskbar buttons on other displays.";
    }
    {
      loc = [
        "taskbar"
        "showOnAllDisplays"
      ];
      path = adv;
      name = "MMTaskbarEnabled";
      kind = "bool";
      description = "Show the taskbar on all displays.";
    }
    {
      loc = [
        "taskbar"
        "showDesktopCorner"
      ];
      path = adv;
      name = "TaskbarSd";
      kind = "bool";
      description = "Select the far corner of the taskbar to show the desktop.";
    }
    {
      loc = [
        "taskbar"
        "badges"
      ];
      path = adv;
      name = "TaskbarBadges";
      kind = "bool";
      description = "Show badges (unread counters) on taskbar apps.";
    }
    {
      loc = [
        "taskbar"
        "flashing"
      ];
      path = adv;
      name = "TaskbarFlashing";
      kind = "bool";
      description = "Allow taskbar apps to flash.";
    }

    # ── Start ──
    {
      loc = [
        "start"
        "layout"
      ];
      path = adv;
      name = "Start_Layout";
      kind = {
        enum = {
          default = 0;
          morePins = 1;
          moreRecommendations = 2;
        };
      };
      description = "Start menu layout.";
    }
    {
      loc = [
        "start"
        "showMostUsed"
      ];
      path = adv;
      name = "Start_TrackProgs";
      kind = "bool";
      description = "Show most used apps in Start (also controls app-launch tracking).";
    }
    {
      loc = [
        "start"
        "showRecommendations"
      ];
      path = adv;
      name = "Start_IrisRecommendations";
      kind = "bool";
      description = "Show recommendations for tips, shortcuts and new apps in Start.";
    }
    {
      loc = [
        "start"
        "accountNotifications"
      ];
      path = adv;
      name = "Start_AccountNotifications";
      kind = "bool";
      description = "Show account-related notifications in Start.";
    }

    # ── Explorer ──
    {
      loc = [
        "explorer"
        "compactView"
      ];
      path = adv;
      name = "UseCompactMode";
      kind = "bool";
      description = "Use compact view (less space between items) in Explorer.";
    }
    {
      loc = [
        "explorer"
        "showProtectedOsFiles"
      ];
      path = adv;
      name = "ShowSuperHidden";
      kind = "bool";
      description = "Show protected operating system files.";
    }
    {
      loc = [
        "explorer"
        "itemCheckBoxes"
      ];
      path = adv;
      name = "AutoCheckSelect";
      kind = "bool";
      description = "Use check boxes to select items.";
    }
    {
      loc = [
        "explorer"
        "separateProcess"
      ];
      path = adv;
      name = "SeparateProcess";
      kind = "bool";
      refresh = "explorer";
      description = "Launch folder windows in a separate process.";
    }
    {
      loc = [
        "explorer"
        "restoreFoldersAtSignIn"
      ];
      path = adv;
      name = "PersistBrowsers";
      kind = "bool";
      refresh = "signout";
      description = "Restore previous folder windows at sign-in.";
    }
    {
      loc = [
        "explorer"
        "showStatusBar"
      ];
      path = adv;
      name = "ShowStatusBar";
      kind = "bool";
      description = "Show the status bar in Explorer windows.";
    }
    {
      loc = [
        "explorer"
        "navigationPane"
        "showAllFolders"
      ];
      path = adv;
      name = "NavPaneShowAllFolders";
      kind = "bool";
      description = "Show all folders in the navigation pane.";
    }
    {
      loc = [
        "explorer"
        "navigationPane"
        "expandToCurrentFolder"
      ];
      path = adv;
      name = "NavPaneExpandToCurrentFolder";
      kind = "bool";
      description = "Expand the navigation pane to the open folder.";
    }
    (navPaneEntry "{f874310e-b6b7-47dc-bc84-b9e6b38f5903}" "home")
    (navPaneEntry "{e88865ea-0e1c-4e20-9aa6-edcd0212c87c}" "gallery")
    (navPaneEntry "{018D5C66-4533-4307-9B53-224DE2ED1FE6}" "oneDrive")
    {
      loc = [
        "explorer"
        "quickAccess"
        "showFrequentFolders"
      ];
      path = explorerKey;
      name = "ShowFrequent";
      kind = "bool";
      description = "Show frequently used folders in Quick Access / Home.";
    }
    {
      loc = [
        "explorer"
        "quickAccess"
        "showRecentFiles"
      ];
      path = explorerKey;
      name = "ShowRecent";
      kind = "bool";
      description = "Show recently used files in Quick Access / Home.";
    }
    {
      loc = [
        "explorer"
        "quickAccess"
        "showCloudFiles"
      ];
      path = explorerKey;
      name = "ShowCloudFilesInQuickAccess";
      kind = "bool";
      description = "Show files from Office.com in Quick Access / Home.";
    }
    {
      loc = [
        "explorer"
        "classicContextMenu"
      ];
      path = clsid;
      name = "{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}";
      kind = {
        type = lib.types.bool;
        values = v: if v then { InprocServer32."" = ""; } else { _delete = true; };
      };
      refresh = "explorer";
      description = "Use the classic (Windows 10) right-click menu instead of \"Show more options\".";
    }
    {
      loc = [
        "explorer"
        "automaticFolderTypeDiscovery"
      ];
      path = "HKCU\\Software\\Classes\\Local Settings\\Software\\Microsoft\\Windows\\Shell\\Bags\\AllFolders\\Shell";
      name = "FolderType";
      kind = {
        type = lib.types.bool;
        values = v: if v then null else "NotSpecified";
      };
      description = "Let Explorer guess folder types (disable to avoid slow Downloads views).";
    }

    # ── Multitasking / Snap ──
    {
      loc = [
        "multitasking"
        "snapWindows"
      ];
      path = "HKCU\\Control Panel\\Desktop";
      name = "WindowArrangementActive";
      kind = "boolString";
      refresh = "signout";
      description = "Snap windows (master switch).";
    }
    {
      loc = [
        "multitasking"
        "snapAssist"
      ];
      path = adv;
      name = "SnapAssist";
      kind = "bool";
      description = "When a window is snapped, show what can be snapped next to it.";
    }
    {
      loc = [
        "multitasking"
        "snapLayoutsOnMaximizeHover"
      ];
      path = adv;
      name = "EnableSnapAssistFlyout";
      kind = "bool";
      description = "Show snap layouts when hovering over a window's maximize button.";
    }
    {
      loc = [
        "multitasking"
        "snapBar"
      ];
      path = adv;
      name = "EnableSnapBar";
      kind = "bool";
      description = "Show snap layouts when dragging a window to the top of the screen.";
    }
    {
      loc = [
        "multitasking"
        "snapGroups"
      ];
      path = adv;
      name = "EnableTaskGroups";
      kind = "bool";
      description = "Show snapped windows as groups in the taskbar and Alt+Tab.";
    }
    {
      loc = [
        "multitasking"
        "shakeToMinimize"
      ];
      path = adv;
      name = "DisallowShaking";
      kind = "invbool";
      description = "Minimize other windows when shaking a window's title bar.";
    }
    {
      loc = [
        "multitasking"
        "altTabBrowserTabs"
      ];
      path = adv;
      name = "MultiTaskingAltTabFilter";
      kind = {
        enum = {
          recent20 = 0;
          recent5 = 1;
          recent3 = 2;
          none = 3;
        };
      };
      description = "Browser tabs shown in Alt+Tab.";
    }

    # ── Clipboard ──
    {
      loc = [
        "clipboard"
        "history"
      ];
      path = "HKCU\\Software\\Microsoft\\Clipboard";
      name = "EnableClipboardHistory";
      kind = "bool";
      description = "Clipboard history (Win+V).";
    }
    {
      loc = [
        "clipboard"
        "cloudSync"
      ];
      path = "HKCU\\Software\\Microsoft\\Clipboard";
      name = "EnableCloudClipboard";
      kind = "bool";
      description = "Sync clipboard history across devices.";
    }
  ];

  active = settings.activeRows cfg rows;
in
{
  options.system.defaults = settings.mkOptions rows;

  config = {
    system.registry = lib.mkIf (active != [ ]) (settings.toRegistry active);
    system.refresh = {
      explorer = lib.optional (settings.hasRefresh "explorer" active) (
        settings.fingerprint "explorer" active
      );
      signout = lib.optional (settings.hasRefresh "signout" active) (
        settings.fingerprint "signout" active
      );
    };
  };
}
