# Windows 11 configuration surfaces for nix-windows

Research notes on what else in Windows 11 can be configured declaratively and
idempotently from WSL (bash activation script, PowerShell 5.1 via
`powershell.exe`, elevated `admin-*.ps1` scripts). Collected 2026-11-30.

Already covered by nix-windows and not re-proposed here: `system.defaults`
(explorer: file extensions, hidden files, full path, LaunchTo, recent files;
taskbar: alignment, Task View, Widgets, search mode; appearance: app and
system theme, transparency; input: key repeat rate and delay, mouse
sensitivity and acceleration), `system.registry`, `system.services`,
`windows.tasks`, `environment.variables` and `environment.userPath`,
`windows.fonts`, `windows.file`, `programs.winget` (DSC), `programs.wsl`,
`windows.adminScripts` (uncommitted work in progress), plus the per-app
modules.

## Legend and test environment

Each claim carries a confidence tag:

| Tag | Meaning |
|---|---|
| **[doc]** | Checked against a Microsoft Learn or Microsoft Support page during this research |
| **[local]** | Key or value observed on the reference machine (read only, nothing written) |
| **[community]** | Widely cited by tweak guides and tools, but not documented by Microsoft |
| **[unverified]** | From memory or a single source. Test before shipping |

Reference machine: **Windows 11 Education N, DisplayVersion 26H2, build
26300**. Two facts about it matter for the rest of this document:

- **Education is an Enterprise-class edition.** Policies marked
  "Enterprise/Education only" (for example `AllowTelemetry=0`,
  `DisableWindowsConsumerFeatures`, `NoLockScreen`, `RemoveMicrosoftCopilotApp`)
  work on this machine but are ignored on Pro or Home. Modules should carry
  edition metadata.
- **`UCPD` (UserChoice Protection Driver) is running** (`sc query ucpd` shows
  RUNNING) **[local]**, and `UserChoiceLatest` exists next to `UserChoice` under
  `HKCU\...\UrlAssociations\https` **[local]**. Both affect default apps and,
  reportedly, `TaskbarDa` (see the taskbar and default apps sections).

---

## 0. Cross-cutting mechanics (read first)

### 0.1 How a change takes effect

| Mechanism | Used by | How to trigger from activation |
|---|---|---|
| Registry watched live by the shell | Many `Explorer\Advanced` taskbar values (TaskbarAl, ShowTaskViewButton, ShowSecondsInSystemClock, SearchboxTaskbarMode) **[community]** | Nothing, or broadcast `WM_SETTINGCHANGE` with lParam `"TraySettings"` **[unverified]** |
| Read when an Explorer window opens | Most Explorer view settings (HideFileExt, Hidden, UseCompactMode, NavPane*) | New windows pick them up. Existing windows need `SHChangeNotify(SHCNE_ASSOCCHANGED)` or an Explorer restart |
| Read only when Explorer starts | Classic context menu CLSID, StuckRects3 (auto-hide), Shell Extensions\Blocked, namespace pins (Home, Gallery) | `Stop-Process -Name explorer -Force` (Explorer restarts itself). Make it opt-in, because it closes open Explorer windows |
| `SystemParametersInfo` (SPI) | Everything under `HKCU\Control Panel\{Desktop,Mouse,Keyboard,Cursors,Accessibility}` | Call SPI with `SPIF_UPDATEINIFILE | SPIF_SENDCHANGE` (0x3). **Writing only the registry applies at next sign-in** |
| `WM_SETTINGCHANGE` + lParam string | `"ImmersiveColorSet"` (theme and accent), `"intl"` (regional formats), `"Environment"` (already used), `"Policy"` (policy keys), `"WindowsThemeElement"` | `SendMessageTimeout(HWND_BROADCAST, 0x1A, 0, "<string>", SMTO_ABORTIFHUNG, 5000)` |
| Sign-out | Display language, some accessibility values, the taskbar layout XML on older builds | Report "sign-out required" |
| Reboot | Scancode Map, i8042prt keyboard layout, system code page (UTF-8), LongPathsEnabled (for already running processes), EnableLUA, HwSchMode, optional features | Report "reboot required". `Enable-WindowsOptionalFeature` returns `RestartNeeded` |

**Recommendation:** add an apply-hook layer. Each generated setting declares a
`refresh` kind (`none | spi | broadcast:<lParam> | explorer | signout | reboot`).
Activation collects the kinds that actually changed and runs each refresh once:
all SPI calls, then deduplicated broadcasts, then an optional Explorer restart
(`system.defaults.restartExplorer = "never" | "ifNeeded"`). It ends by printing
sign-out or reboot notices. This also fixes an existing gap (0.3).

### 0.2 Idempotence and ownership patterns

1. **Compare, then set.** Read the current value and write only when it
   differs. Count the changes so refreshes run only when needed. Setting an
   identical value is harmless but makes "changed?" reporting impossible.
2. **Managed block.** For text files that the user or OS also edits (hosts),
   own only a block between `# BEGIN nix-windows` and `# END nix-windows`.
3. **Ownership record (state file) for pruning.** Additive sets (Defender
   exclusions, firewall rules, Run keys, context-menu verbs, PATH entries,
   removed appx) cannot be pruned safely unless you know what *you* added.
   Store the managed set per generation, for example in
   `%ProgramData%\nix-windows\state\<module>.json` (admin) or the existing
   `$NW_STATE_DIR`. On the next activation, remove items that are in the old
   set but not the new one. Firewall rules can use `-Group 'nix-windows'`
   instead of a state file.
4. **Never prune what you do not own.** Optional features, appx packages and
   services must be listed explicitly with `enable`/`disable` (or
   `present`/`absent`). Do not disable everything that is not listed.
5. **Admin scripts are hash-gated** (`admin.nix`). They re-run only when the
   script text changes, so drift (the user flips a setting back) is not
   corrected. For drift-prone items such as WU policies and Defender, consider
   a "verify" pass that runs non-elevated and reports drift (reads are mostly
   unprivileged, except `Get-MpPreference` exclusions).

### 0.3 Gaps found in existing modules while researching

| Module | Issue | Suggested fix |
|---|---|---|
| `defaults.input` | Writes `KeyboardSpeed`, `KeyboardDelay`, `MouseSensitivity`, `MouseSpeed` to the registry only. These are SPI-backed and **do not apply until the next sign-in** **[doc: SystemParametersInfo]** | After the registry write, call `SPI_SETKEYBOARDSPEED` (0x000B), `SPI_SETKEYBOARDDELAY` (0x0017), `SPI_SETMOUSESPEED` (0x0071) and `SPI_SETMOUSE` (0x0004) |
| `defaults.input.mouseAcceleration` | "Enhance pointer precision" is the triple `MouseSpeed`/`MouseThreshold1`/`MouseThreshold2` = `1/6/10` (on) or `0/0/0` (off). Only `MouseSpeed` is written. On this machine the values are 1/6/10 **[local]** | Write all three and apply with `SPI_SETMOUSE` and an `int[3]` |
| `defaults.taskbar.showWidgets` (`TaskbarDa`) | Third-party analysis of `UCPD.sys` lists `TaskbarDa` among protected values, and users report "Access is denied" when writing it with reg.exe or PowerShell on 24H2+ **[community]**. Because `registry.nix` throws on the first failure, one denied write can abort the whole HKCU batch | Use policy `HKLM\SOFTWARE\Policies\Microsoft\Dsh\AllowNewsAndInterests = 0` (admin), or make the write non-fatal with a warning. Test on the reference machine with an identical-value write |
| `registry.nix` | No way to **delete** a value or key. Several toggles are "the key exists" (classic context menu, namespace pins) and reverting them needs deletion | Support `null` for "delete value" and `{ _delete = true; }` for "delete key", plus an ownership record for pruning |
| `registry.nix` binary type | `formatPsValue` quotes strings. A binary value must be passed as a list of byte ints (`@('0','29',...)`, which PowerShell coerces to `byte[]`). A string value would fail | Document "binary = list of ints 0-255", or accept a hex string and convert it in Nix |
| `environment.userPath` | Append-only, so removed entries are never pruned | Keep an ownership record of the entries you added |
| `registry.nix` protected HKCU | Only `HKCU\Software\Policies` is routed to admin. `HKCU\Software\Microsoft\Windows\CurrentVersion\Policies\*` (Explorer `NoDriveTypeAutoRun`, `System\Wallpaper`) is a different key, and appears to be user-writable **[unverified]** | Test both, and document which policy roots need elevation |

### 0.4 Group Policy vs. direct registry writes; edition gating

- **Direct writes to `...\Policies\...` keys** (what `system.registry` does
  today) work for nearly every ADMX-backed policy. The consuming component reads
  the registry, not `Registry.pol`. Downsides: the writes are invisible to
  `gpedit.msc` and `gpresult`, and are "tattooed" (removing them from the
  config does not remove them unless you prune). A GP refresh overwrites them
  if the same setting is also configured in the local GPO.
- **`Registry.pol` route:** use `LGPO.exe` (Microsoft Security Compliance
  Toolkit, Microsoft-signed, needs a download) or the `PolicyFileEditor` PSGallery
  module, then run `gpupdate /force`. Settings show up in `gpedit` and are
  removed cleanly when you remove them. Home has no `gpedit.msc`. Whether Home
  processes `Registry.pol` is **[unverified]**, and it does not matter for
  edition-gated settings (below).
- **The edition gate is in the consumer, not the delivery.** Windows
  components check the SKU. Examples: WU for Business deferrals (Pro+),
  `AllowTelemetry=0` (Ent/Edu), `DisableWindowsConsumerFeatures` (Ent/Edu),
  `NoLockScreen` (Ent/Edu), `ConfigureStartPins` (Pro/Ent/Edu, per the Admx
  StartMenu CSP page), `RemoveMicrosoftCopilotApp` (Ent/Edu per the CSP table)
  **[doc]**. On the wrong edition, writing these keys is harmless but does
  nothing.
- **MDM-only policies (CSP without ADMX)**, such as Start `AllowPinnedFolder*`
  and the Start power-button hides, cannot be set by registry in a supported
  way. The supported local route is the **WMI Bridge provider**
  (`root\cimv2\mdm\dmmap`, `MDM_Policy_Config01_<Area>02` classes), which must
  run as SYSTEM (for example via a one-shot scheduled task). Writing
  `HKLM\SOFTWARE\Microsoft\PolicyManager\current\device\<Area>` works in
  practice but is overwritten by the policy manager **[community]**.
- **Recommendation:** read `HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\EditionID`
  in `checks.nix`. Let curated options declare `editions = [ "Professional" "Enterprise" "Education" ]`,
  and emit a warning (not an error) when they do not match.

### 0.5 Alternative backend: WinGet DSC resources

`programs.winget.resources` already accepts arbitrary DSC resources. The
`Microsoft.Windows.Developer` PSGallery module provides `DeveloperMode`,
`EnableDarkMode`, `Taskbar`, `WindowsExplorer`, `ShowSecondsInClock`,
`EnableLongPathSupport`, `UserAccessControl`, `EnableRemoteDesktop` and
`OsVersion`. `Microsoft.Windows.Settings` provides a `WindowsSettings`
resource (TaskbarAlignment, AppColorMode, SystemColorMode, DeveloperMode)
**[unverified: resource names]**. They are useful as a no-code fallback, but slower
(a module download plus `winget configure` per run), and they hide the refresh
semantics. Native PowerShell generation remains the better primary path.

---

## 1. Settings app items backed by the registry

All of these are under HKCU and need no admin unless noted. Types: `DWORD`
unless noted; `SZ` = REG_SZ string (Control Panel values are strings even when
numeric).

### 1.1 Taskbar (`HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced` unless noted)

| Setting | Value | Notes |
|---|---|---|
| Show seconds in clock | `ShowSecondsInSystemClock` 0/1 | [local] present (=1). Applies live [community] |
| "End task" in taskbar right-click menu | `...\Explorer\Advanced\TaskbarDeveloperSettings\TaskbarEndTask` 0/1 | Settings > System > For developers [community]. Subkey path [unverified] |
| Combine buttons and hide labels (main) | `TaskbarGlomLevel` 0 = always, 1 = when full, 2 = never | [local] present. Explorer restart may be needed |
| Combine buttons (other displays) | `MMTaskbarGlomLevel` 0/1/2 | [local] |
| Show taskbar on all displays | `MMTaskbarEnabled` 0/1 | [local] |
| Where buttons appear on multiple displays | `MMTaskbarMode` 0 = all taskbars, 1 = main + where window is open, 2 = where window is open | [community] |
| Click far corner to show desktop | `TaskbarSd` 0/1 | [local] |
| Badges on taskbar apps | `TaskbarBadges` 0/1 | [local] |
| Flashing taskbar apps | `TaskbarFlashing` 0/1 | [community] |
| Smaller taskbar buttons | `TaskbarSmallIcons` 0/1 (observed =1) | [local]; newer builds reintroduced the option. Semantics [unverified] |
| Copilot button (23H2 era) | `ShowCopilotButton` 0/1 | Obsolete once Copilot became an appx (24H2) [unverified] |
| Chat/Teams button | `TaskbarMn` 0/1 | Removed in 24H2. Harmless [local] |
| Auto-hide | `HKCU\...\Explorer\StuckRects3\Settings` REG_BINARY, byte 8: `0x03` auto-hide, `0x02` normal | Needs an Explorer restart [community]. **Better:** `SHAppBarMessage(ABM_SETSTATE=0x0A, ABS_AUTOHIDE=0x1)` from PowerShell applies live and persists [unverified]. Read with `ABM_GETSTATE` for idempotence |
| Always show a tray icon | `HKCU\Control Panel\NotifyIconSettings\<numeric id>\IsPromoted` = 1 | Win11 22H2+ [local: key exists]. IDs are opaque per app. Match subkeys by their `ExecutablePath` value, then set `IsPromoted`. The entry appears only after the app has shown an icon once. Live |
| Widgets board entirely off | `HKLM\SOFTWARE\Policies\Microsoft\Dsh\AllowNewsAndInterests` = 0 | Admin. Avoids the `TaskbarDa` UCPD problem [community] |
| Taskbar pins | see 7.6 | |

### 1.2 Start menu

| Setting | Mechanism | Notes |
|---|---|---|
| Layout (more pins / more recommendations) | `Explorer\Advanced\Start_Layout` 0 default, 1 more pins, 2 more recommendations | [community]. The redesigned 2025 Start may ignore it [unverified] |
| Recently opened items in Start/Jump Lists/Explorer | `Start_TrackDocs` | Already in `defaults.explorer.showRecentFiles` |
| Most used apps | `Start_TrackProgs` 0/1 | [local]. Also disables app-launch tracking privacy-wise |
| Recommendations for tips, shortcuts, new apps | `Start_IrisRecommendations` 0/1 | [community] |
| Account-related notifications in Start | `Start_AccountNotifications` 0/1 | [community]. Policy: `DisableAccountNotifications` (Notifications CSP) [doc] |
| Hide Recommended section | Policy "Remove Recommended section from Start Menu", value `HideRecommendedSection`=1 under `HKLM|HKCU\SOFTWARE\Policies\Microsoft\Windows\Explorer` | [doc: policy exists] [unverified: value location]. Historically honored only on SE/Education |
| Hide recently added apps | Policy `HideRecentlyAddedApps`=1, same key | [doc: policy] [unverified: value location] |
| Show or hide Most used | Policy `ShowOrHideMostUsedApps` 1 show / 2 hide | [doc: policy] |
| Hide category view (new Start) | Policy, 24H2 + KB5067036 | [doc] |
| Folders next to the power button | User setting: `HKCU\...\Start\VisiblePlaces` (REG_BINARY, concatenated known-folder GUIDs) [community]. Policy: `AllowPinnedFolder*` is **CSP-only** (no GPO) [doc] | Binary blob. Medium effort. WMI Bridge for the policy route |
| Start pins | see 7.6 | |

### 1.3 Notifications, Focus and Do Not Disturb

| Setting | Mechanism | Notes |
|---|---|---|
| All notifications on/off | `HKCU\Software\Microsoft\Windows\CurrentVersion\PushNotifications\ToastEnabled` 0/1 | [community]. May need an Explorer restart or sign-out |
| Per-app notifications | `HKCU\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings\<AUMID or app key>\Enabled` = 0; `ShowInActionCenter` = 0 | [community]. The key name is the AUMID (for example `Microsoft.SkyDrive.Desktop`). Live |
| Do Not Disturb / Focus | **Not declaratively settable.** State lives in the CloudStore binary blob (`HKCU\Software\Microsoft\Windows\CurrentVersion\CloudStore\Store\...`). Community value `NOC_GLOBAL_SETTING_DND` under `...\Notifications\Settings` is reported **not** to work | [community, negative]. Recommend not supporting it |
| "Show the Windows welcome experience" / "Suggest ways to finish setting up" / "Tips and suggestions" | `HKCU\...\ContentDeliveryManager\SubscribedContent-310093Enabled`=0, `HKCU\Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement\ScoobeSystemSettingEnabled`=0, `ContentDeliveryManager\SubscribedContent-338389Enabled`=0 | [community]. Live |

### 1.4 Appearance and personalization (beyond the existing theme options)

| Setting | Mechanism | Refresh | Notes |
|---|---|---|---|
| Accent color | `HKCU\Software\Microsoft\Windows\DWM\AccentColor` (DWORD, 0xAABBGGRR), `ColorizationColor` (0xAARRGGBB); `HKCU\...\Explorer\Accent\AccentPalette` (REG_BINARY 32 bytes = 8 RGBA shades), `AccentColorMenu`, `StartColorMenu` | `WM_SETTINGCHANGE "ImmersiveColorSet"` | [community]. The palette is derived by Windows when set through Settings. Writing only `AccentColor` gives inconsistent shades. The most robust declarative route is a generated `.theme` file (below) |
| Automatic accent from wallpaper | `HKCU\Control Panel\Desktop\AutoColorization` SZ "0"/"1" | ImmersiveColorSet | [community] |
| Accent on Start and taskbar | `Themes\Personalize\ColorPrevalence` 0/1 | ImmersiveColorSet | Only effective in dark system mode |
| Accent on title bars | `HKCU\Software\Microsoft\Windows\DWM\ColorPrevalence` 0/1 | ImmersiveColorSet | [community] |
| Wallpaper | `SystemParametersInfo(SPI_SETDESKWALLPAPER=0x0014, 0, "<path>", 0x3)`. Before calling, set `HKCU\Control Panel\Desktop\WallpaperStyle` SZ (`"10"` fill, `"6"` fit, `"2"` stretch, `"0"` center/tile, `"22"` span) and `TileWallpaper` SZ "0"/"1" | SPI applies live | [doc: SPI]. Deploy the image with `windows.file` to a stable path first. Idempotence: compare `HKCU\Control Panel\Desktop\WallPaper` and the file hash. Set `JPEGImportQuality` DWORD 100 to avoid recompression [community]. Per-monitor wallpapers need the `IDesktopWallpaper` COM interface. Windows Spotlight on the desktop overrides it |
| Solid-color background | `HKCU\Control Panel\Colors\Background` SZ `"R G B"` and an empty wallpaper through SPI | SPI | |
| Mouse cursor scheme | `HKCU\Control Panel\Cursors`: `(Default)` = scheme name; values `Arrow, Help, AppStarting, Wait, Crosshair, IBeam, NWPen, No, SizeNS, SizeWE, SizeNWSE, SizeNESW, SizeAll, UpArrow, Hand, Pin, Person` (REG_EXPAND_SZ paths to .cur/.ani); `Scheme Source` DWORD (0 Windows default, 1 user, 2 system) | `SystemParametersInfo(SPI_SETCURSORS=0x0057, 0, NULL, 0x3)` | [doc: SPI_SETCURSORS]. Cursor files can be deployed by `windows.file` |
| Cursor size | `HKCU\Control Panel\Cursors\CursorBaseSize` DWORD (32..256) and `HKCU\Software\Microsoft\Accessibility\CursorSize` DWORD 1..15 | SPI_SETCURSORS; may need sign-out | [community] |
| Sound scheme | `HKCU\AppEvents\Schemes\(Default)` = `.None` (no sounds) or `.Default`; **plus** each event `HKCU\AppEvents\Schemes\Apps\<App>\<Event>\.Current\(Default)` = wav path or empty | Live (read when a sound plays) | [community]. Setting only the scheme name does nothing. The Control Panel copies `.<scheme>` into `.Current` for every event, and you must do the same |
| Startup sound | `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\LogonUI\BootAnimation\DisableStartupSound` = 1 | Next boot | Admin [community] |
| Screen saver | `HKCU\Control Panel\Desktop`: `ScreenSaveActive` SZ "0"/"1", `ScreenSaveTimeOut` SZ seconds, `ScreenSaverIsSecure` SZ "0"/"1", `SCRNSAVE.EXE` SZ path | `SPI_SETSCREENSAVEACTIVE` (0x0011), `SPI_SETSCREENSAVETIMEOUT` (0x000F) | [doc: SPI]. For "lock after N minutes" the better tool is the machine inactivity limit `HKLM\...\Policies\System\InactivityTimeoutSecs` (admin) [community] |
| Visual effects / animations | `SPI_SETCLIENTAREAANIMATION` (0x1043), `SPI_SETANIMATION` (0x0049, `MinAnimate`), `HKCU\Control Panel\Desktop\MenuShowDelay` SZ ms; `HKCU\...\Explorer\VisualEffects\VisualFXSetting` (0 auto, 1 appearance, 2 performance, 3 custom) | SPI | `UserPreferencesMask` (binary bitfield) should be changed **only through SPI**, never by hand |
| Text size (accessibility) | `HKCU\Software\Microsoft\Accessibility\TextScaleFactor` DWORD 100-225 | Sign-out [unverified] | |
| Theme bundle | A `.theme` INI file (wallpaper, colors, cursors, sounds) under `%LOCALAPPDATA%\Microsoft\Windows\Themes\` | Applying runs `rundll32 themecpl.dll,OpenThemeAction <file>` or starts the file, which **opens the Settings window** | [community]. One file can carry accent, wallpaper and cursors coherently. Cost: a visible window and less granular idempotence |

### 1.5 Input: keyboard, mouse, touchpad, accessibility keys

| Setting | Mechanism | Refresh | Notes |
|---|---|---|---|
| NumLock at startup | `HKCU\Control Panel\Keyboard\InitialKeyboardIndicators` SZ "2" (on) / "0"; also `HKU\.DEFAULT\...` for the sign-in screen (admin) | Next sign-in | [community] |
| Caret blink rate | `HKCU\Control Panel\Desktop\CursorBlinkRate` SZ ms ("-1" = no blink) | `SetCaretBlinkTime` | [community] |
| Caret width | `HKCU\Control Panel\Desktop\CaretWidth` DWORD | `SPI_SETCARETWIDTH` (0x2007) | [doc: SPI] |
| Swap mouse buttons | `HKCU\Control Panel\Mouse\SwapMouseButtons` SZ "0"/"1" | `SPI_SETMOUSEBUTTONSWAP` (0x0021) | [doc: SPI] |
| Double-click speed | `HKCU\Control Panel\Mouse\DoubleClickSpeed` SZ ms | `SetDoubleClickTime` / `SPI_SETDOUBLECLICKTIME` (0x0020) | [doc: SPI] |
| Wheel scroll lines | `HKCU\Control Panel\Desktop\WheelScrollLines` SZ ("-1" = one screen) | `SPI_SETWHEELSCROLLLINES` (0x0069) | [doc: SPI] |
| Scroll inactive windows on hover | `HKCU\Control Panel\Desktop\MouseWheelRouting` DWORD 2 (on) / 0 (off) | Sign-out [unverified] | [community] |
| Snap pointer to default button | `HKCU\Control Panel\Mouse\SnapToDefaultButton` SZ | `SPI_SETSNAPTODEFBUTTON` (0x0060) | |
| Focus follows mouse (X-mouse) | `SPI_SETACTIVEWINDOWTRACKING` (0x1001), `SPI_SETACTIVEWNDTRKTIMEOUT` (0x2003); persisted into `UserPreferencesMask` | SPI only | [doc: SPI]. Do not hand-edit `UserPreferencesMask` |
| Sticky Keys shortcut prompt (Shift x5) | `HKCU\Control Panel\Accessibility\StickyKeys\Flags` SZ "506" (prompt off; default "510"); `ToggleKeys\Flags` "58"; `Keyboard Response\Flags` "122" (Filter Keys hotkey off) | `SPI_SETSTICKYKEYS`/`SPI_SETTOGGLEKEYS`/`SPI_SETFILTERKEYS`, or sign-out | [community]. A common developer tweak |
| Touchpad | `HKCU\Software\Microsoft\Windows\CurrentVersion\PrecisionTouchPad`: `AAPThreshold` (sensitivity), `TapsEnabled`, `TwoFingerTapEnabled`, `RightClickZoneEnabled`, `PanEnabled`, `ScrollDirection`, `ZoomEnabled`, `ThreeFingerSlideEnabled`... (enabled is often `0xFFFFFFFF`) | Settings calls an internal API; registry-only changes apply at sign-out [unverified] | [community]. Low priority, and only matters on laptops |

### 1.6 Clipboard, multitasking and Snap

| Setting | Mechanism | Notes |
|---|---|---|
| Clipboard history (Win+V) | `HKCU\Software\Microsoft\Clipboard\EnableClipboardHistory` 0/1 | [community]. The value does not exist on the reference machine until toggled [local]. Policy: `HKLM\SOFTWARE\Policies\Microsoft\Windows\System\AllowClipboardHistory`=0 |
| Cloud clipboard sync | `HKCU\Software\Microsoft\Clipboard\EnableCloudClipboard` 0/1; policy `AllowCrossDeviceClipboard` | [community] |
| Snap windows (master switch) | `HKCU\Control Panel\Desktop\WindowArrangementActive` SZ "0"/"1" | Apply with `SPI_SETWINARRANGING` (0x0083) [doc: SPI] |
| Show what can be snapped next to a window | `Explorer\Advanced\SnapAssist` 0/1 | [community] |
| Snap layouts on maximize-button hover | `Explorer\Advanced\EnableSnapAssistFlyout` 0/1 | [community] |
| Snap layouts on drag to top of screen | `Explorer\Advanced\EnableSnapBar` 0/1 | [community] |
| Snap groups in taskbar and Alt+Tab | `Explorer\Advanced\EnableTaskGroups` 0/1 | [local] present (=0) |
| Resize adjacent snapped windows | `Explorer\Advanced\JointResize` 0/1 | [community] |
| Title-bar shake to minimize | `Explorer\Advanced\DisallowShaking` 1 = off | [community] |
| Alt+Tab shows Edge tabs | `Explorer\Advanced\MultiTaskingAltTabFilter` 3 = windows only (0 = 20 tabs, 1 = 5, 2 = 3) | [community] |
| Virtual desktops: taskbar/Alt+Tab show windows of all desktops | `Explorer\Advanced\VirtualDesktopTaskbarFilter`, `VirtualDesktopAltTabFilter` | [community]. Semantics of 0/1 [unverified] |

### 1.7 File Explorer (beyond the existing options)

| Setting | Mechanism | Refresh | Notes |
|---|---|---|---|
| Compact view | `Explorer\Advanced\UseCompactMode` 0/1 | New windows | [community] |
| Show protected OS files | `Explorer\Advanced\ShowSuperHidden` 0/1 | New windows | [local] |
| Item check boxes | `Explorer\Advanced\AutoCheckSelect` 0/1 | New windows | [local] |
| Separate process per folder window | `Explorer\Advanced\SeparateProcess` 0/1 | Next Explorer start | [local] |
| Restore previous folder windows at sign-in | `Explorer\Advanced\PersistBrowsers` 0/1 | Next sign-in | [community] |
| Navigation pane: show all folders / expand to current | `Explorer\Advanced\NavPaneShowAllFolders`, `NavPaneExpandToCurrentFolder` | New windows | [community] |
| Status bar | `Explorer\Advanced\ShowStatusBar` | | [local] |
| Show encrypted/compressed files in color | `Explorer\Advanced\ShowCompColor` | | [local] |
| Show drive letters first | `HKCU\...\Explorer\ShowDriveLettersFirst` 0-4 | | [community] |
| Quick Access: frequent folders / recent files / Office.com files | `HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\ShowFrequent`, `ShowRecent`, `ShowCloudFilesInQuickAccess` 0/1 | New windows | [community]. `ShowRecent` overlaps with `Start_TrackDocs` |
| Hide "Home" in the navigation pane | `HKCU\Software\Classes\CLSID\{f874310e-b6b7-47dc-bc84-b9e6b38f5903}\System.IsPinnedToNameSpaceTree` = 0 | Explorer restart | [community]. Reverting needs value deletion |
| Hide "Gallery" | `HKCU\Software\Classes\CLSID\{e88865ea-0e1c-4e20-9aa6-edcd0212c87c}\System.IsPinnedToNameSpaceTree` = 0 | Explorer restart | [community] |
| Hide OneDrive in the navigation pane | `HKCU\Software\Classes\CLSID\{018D5C66-4533-4307-9B53-224DE2ED1FE6}\System.IsPinnedToNameSpaceTree` = 0 | Explorer restart | [community] |
| Desktop icons (This PC, Recycle Bin, user folder, Network, Control Panel) | `HKCU\...\Explorer\HideDesktopIcons\NewStartPanel\{GUID}` = 0 show / 1 hide. This PC `{20D04FE0-3AEA-1069-A2D8-08002B30309D}`, Recycle Bin `{645FF040-5081-101B-9F08-00AA002F954E}`, User files `{59031a47-3f72-44a7-89c5-5595fe6b30ee}`, Network `{F02C1A0D-BE21-4350-88B0-7367FC96EF3C}`, Control Panel `{5399E694-6CE5-4D6C-8FCE-1D8870FDCBA0}` | Desktop refresh (F5) or `SHChangeNotify` | [community] |
| Hide all desktop icons | `Explorer\Advanced\HideIcons` 0/1 | Explorer restart | [local] |
| **Classic (Win10) context menu** | Create `HKCU\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32` with an empty `(Default)` REG_SZ | **Explorer restart** | [community]. Reverting means **deleting** the CLSID key, so `registry.nix` needs key deletion. Very high demand |
| Disable automatic folder-type discovery (slow "Downloads" views) | `HKCU\Software\Classes\Local Settings\Software\Microsoft\Windows\Shell\Bags\AllFolders\Shell\FolderType` SZ `NotSpecified` | New windows | [community] |
| Per-folder view state (Bags/BagMRU) | Binary, per path | | **Not feasible.** Do not attempt |

### 1.8 Lock screen and sign-in

| Setting | Mechanism | Notes |
|---|---|---|
| Spotlight on lock screen / "fun facts, tips" | `HKCU\...\ContentDeliveryManager\RotatingLockScreenEnabled`, `RotatingLockScreenOverlayEnabled`, `SubscribedContent-338387Enabled` = 0 | [community] |
| Lock-screen image | `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\PersonalizationCSP`: `LockScreenImagePath`, `LockScreenImageUrl` (SZ), `LockScreenImageStatus` = 1 | Admin. Personalization CSP. Documented for Ent/Edu, reported to work on Pro [community]. Policy alternative `HKLM\SOFTWARE\Policies\Microsoft\Windows\Personalization\LockScreenImage` (Ent/Edu) |
| Skip the lock screen | `HKLM\SOFTWARE\Policies\Microsoft\Windows\Personalization\NoLockScreen` = 1 | Admin. Ent/Edu only [community] |
| Plain sign-in background (no acrylic) | `HKLM\SOFTWARE\Policies\Microsoft\Windows\System\DisableAcrylicBackgroundOnLogon` = 1 | Admin [community] |
| Lock-screen app status / weather | Settings > Personalization > Lock screen. Stored in CloudStore | Not declarative |

### 1.9 Privacy, telemetry and suggestions

| Setting | Mechanism | Notes |
|---|---|---|
| Advertising ID | `HKCU\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo\Enabled` = 0 | [community] |
| Tailored experiences | `HKCU\Software\Microsoft\Windows\CurrentVersion\Privacy\TailoredExperiencesWithDiagnosticDataEnabled` = 0 | [community] |
| Websites see the language list | `HKCU\Control Panel\International\User Profile\HttpAcceptLanguageOptOut` = 1 | [community] |
| Suggested content in Settings | `ContentDeliveryManager\SubscribedContent-338393Enabled`, `-353694Enabled`, `-353696Enabled` = 0 | [community] |
| Silent install of "suggested" apps | `ContentDeliveryManager\SilentInstalledAppsEnabled`, `PreInstalledAppsEnabled`, `OemPreInstalledAppsEnabled`, `ContentDeliveryAllowed`, `SystemPaneSuggestionsEnabled`, `SoftLandingEnabled` = 0 | [community]. Plus the policy `HKLM\SOFTWARE\Policies\Microsoft\Windows\CloudContent\DisableWindowsConsumerFeatures` = 1 (**Ent/Edu only**) |
| Diagnostic data level | `HKLM\SOFTWARE\Policies\Microsoft\Windows\DataCollection\AllowTelemetry` (0 = Security, **Ent/Edu only**; 1 = Required on Pro/Home) | Admin. Also stop the `DiagTrack` service with `system.services` |
| Feedback frequency | `HKCU\Software\Microsoft\Siuf\Rules\NumberOfSIUFInPeriod` = 0 | [community] |
| Inking and typing personalization | `HKCU\Software\Microsoft\InputPersonalization\RestrictImplicitInkCollection` = 1, `RestrictImplicitTextCollection` = 1; `...\TrainedDataStore\HarvestContacts` = 0 | [community] |
| Activity history | `HKLM\SOFTWARE\Policies\Microsoft\Windows\System\PublishUserActivities` = 0, `UploadUserActivities` = 0 | Admin |
| **App permissions** (location, camera, microphone, contacts...) | `HKCU\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\<capability>\Value` SZ `Allow`/`Deny`. Per app: subkeys with the package family name, plus `NonPackaged\<path#with#hashes>`. Device-wide: same path under HKLM (admin). Policy: `HKLM\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy\LetAppsAccess<Capability>` (0 user, 1 allow, 2 deny) | [community]. Clean and declarative: `privacy.capabilities.microphone = "deny"` |

### 1.10 Copilot, Windows AI, widgets and search

| Setting | Mechanism | Notes |
|---|---|---|
| Recall snapshots off | `HKLM` or `HKCU\SOFTWARE\Policies\Microsoft\Windows\WindowsAI\DisableAIDataAnalysis` = 1 | [doc] Pro/Ent/Edu, 24H2 + KB5055627. HKCU Policies needs admin (already routed) |
| Remove the Recall component | `HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsAI\AllowRecallEnablement` = 0 | [doc] Removes the bits and **deletes snapshots**. Needs a restart. Alternative: `Disable-WindowsOptionalFeature -Online -FeatureName Recall` [community] |
| Click to Do off | `...\WindowsAI\DisableClickToDo` = 1 | [doc] (Insider-era table) |
| Settings agent off | `HKLM\...\WindowsAI\DisableSettingsAgent` = 1 | [doc] Ent/Edu |
| Paint AI (Cocreator, generative fill, Image Creator) | `HKLM\Software\Microsoft\Windows\CurrentVersion\Policies\Paint\DisableCocreator`, `DisableGenerativeFill`, `DisableImageCreator` = 1 | [doc] Note the non-`Policies\Microsoft` path |
| Copilot key remap | `HKCU\SOFTWARE\Policies\Microsoft\Windows\CopilotKey` (AUMID string) | [doc: key]. Value name [unverified]. Policy, so admin |
| Uninstall the Copilot app | Policy `RemoveMicrosoftCopilotApp` (Ent/Edu; only when M365 Copilot is also installed, the user did not install Copilot, and it was not launched for 28 days) | [doc]. Registry location not documented on the CSP page [unverified]. **Simpler:** remove the appx (section 12) |
| `TurnOffWindowsCopilot` | `HKCU\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot\TurnOffWindowsCopilot` = 1 | [doc] **Deprecated**, and does not cover the new Copilot app. Do not build an option on it |
| Web/Bing results in Start search | `HKCU\SOFTWARE\Policies\Microsoft\Windows\Explorer\DisableSearchBoxSuggestions` = 1 | Admin (HKCU Policies). Explorer restart [community]. The legacy `HKCU\...\Search\BingSearchEnabled`=0 does not work on Win11 [community] |
| Search highlights | `HKCU\Software\Microsoft\Windows\CurrentVersion\SearchSettings\IsDynamicSearchBoxEnabled` = 0; policy `HKLM\SOFTWARE\Policies\Microsoft\Windows\Windows Search\EnableDynamicContentInWSB` = 0 | [community] |
| Cloud content search (MSA, Entra) | `SearchSettings\IsMSACloudSearchEnabled`, `IsAADCloudSearchEnabled` = 0 | [community] |
| Search history on this device | `SearchSettings\IsDeviceSearchHistoryEnabled` = 0 | [community] |
| Fully disable the Search UI | Policy "Fully disable Search UI" (Search CSP `DisableSearch`) | [doc] |
| Indexer locations | `Microsoft.Search.Interop` CrawlScopeManager COM | Medium effort, low value. Service on/off via `system.services.WSearch` |

### 1.11 Gaming and graphics

| Setting | Mechanism | Notes |
|---|---|---|
| Game Mode | `HKCU\Software\Microsoft\GameBar\AutoGameModeEnabled` 0/1 | [community] |
| Controller Xbox button opens Game Bar | `HKCU\Software\Microsoft\GameBar\UseNexusForGameBarEnabled` 0/1 | [community] |
| Game DVR / background recording | `HKCU\System\GameConfigStore\GameDVR_Enabled` = 0; `HKCU\Software\Microsoft\Windows\CurrentVersion\GameDVR\AppCaptureEnabled` = 0; policy `HKLM\SOFTWARE\Policies\Microsoft\Windows\GameDVR\AllowGameDVR` = 0 | [community] |
| **Per-app GPU preference** | `HKCU\Software\Microsoft\DirectX\UserGpuPreferences\<full exe path>` SZ `"GpuPreference=2;"` (0 = let Windows decide, 1 = power saving, 2 = high performance) | [community]. Clean and declarative. Applies at next app start |
| Windowed-game optimizations / Auto HDR | `HKCU\Software\Microsoft\DirectX\UserGpuPreferences\DirectXUserGlobalSettings` SZ `"SwapEffectUpgradeEnable=1;AutoHDREnable=1;"` | [community]. A semicolon-separated string, so merge with care |
| Hardware-accelerated GPU scheduling | `HKLM\SYSTEM\CurrentControlSet\Control\GraphicsDrivers\HwSchMode` 2 on / 1 off | Admin, **reboot** [community] |

### 1.12 Storage Sense

User values, observed on the reference machine **[local]**:
`HKCU\Software\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy`

| Value name (DWORD) | Meaning | Confidence |
|---|---|---|
| `01` | Storage Sense on | [local] + [community] |
| `2048` | Run cadence: 0 = when disk space is low, 1 = daily, 7 = weekly, 30 = monthly | [community] |
| `04` | Delete temp files that apps aren't using | [community] |
| `08` | Recycle Bin cleanup enabled | [community] |
| `256` | Recycle Bin age in days (observed 30) | [local] + [community] |
| `32` | Downloads cleanup enabled | [community] |
| `512` | Downloads age in days | [community] |
| `02`, `128`, `1024` | Cloud-content dehydration related | [unverified] |

Policy alternative (admin), Storage CSP: `HKLM\SOFTWARE\Policies\Microsoft\Windows\StorageSense`:
`AllowStorageSenseGlobal`, `ConfigStorageSenseGlobalCadence`,
`AllowStorageSenseTemporaryFilesCleanup`,
`ConfigStorageSenseRecycleBinCleanupThreshold`,
`ConfigStorageSenseDownloadsCleanupThreshold`,
`ConfigStorageSenseCloudContentDehydrationThreshold` **[community: names from the Storage CSP]**.
No refresh is needed; the values are read when Storage Sense runs.

### 1.13 Language, IME, region and time

| Setting | Mechanism | Admin | Refresh | Notes |
|---|---|---|---|---|
| Language list and input methods | `Set-WinUserLanguageList -LanguageList (New-WinUserLanguageList ja-JP) ... -Force` (International module). Each language object has `.InputMethodTips` (for example `0411:{03B5835F-F03C-411B-9CE2-AA23E1171E36}{A76C93D9-5523-4E90-AAFA-4DB112F9AC76}` = Microsoft IME Japanese) | No | Live for input; display language needs sign-out | Idempotence: compare `(Get-WinUserLanguageList).LanguageTag` and the tips. `-Force` replaces the whole list. Changing the list sometimes resets the default input method |
| Install a language pack / FoD | `Install-Language ja-JP` (LanguagePackManagement module, Win11) | Yes | | Downloads from WU |
| Display language | `Set-WinUILanguageOverride -Language ja-JP` (user); `Set-SystemPreferredUILanguage` (admin) | | Sign-out | |
| Default input method | `Set-WinDefaultInputMethodOverride -InputTip "<tip>"` | No | Live | |
| Formats (date, time, numbers) | `Set-Culture ja-JP` or individual values under `HKCU\Control Panel\International` (`sShortDate`, `sLongDate`, `sShortTime`, `sTimeFormat`, `iFirstDayOfWeek`, `sDecimal`...) | No | `WM_SETTINGCHANGE "intl"` | [doc: Set-Culture] |
| Region (home location) | `Set-WinHomeLocation -GeoId 122` (Japan) (writes `HKCU\Control Panel\International\Geo\Nation`) | No | Live | Affects Store and region-gated features (EEA behaviour) |
| System locale (non-Unicode code page) | `Set-WinSystemLocale ja-JP` | Yes | **Reboot** | |
| **UTF-8 system code page ("Beta: Use Unicode UTF-8")** | `HKLM\SYSTEM\CurrentControlSet\Control\Nls\CodePage`: `ACP`, `OEMCP`, `MACCP` = SZ "65001" | Yes | **Reboot** | [community]. Big win for CLI tooling, but **breaks some Shift_JIS-only Japanese apps**. Make it opt-in |
| Copy settings to the welcome screen / new users | `Copy-UserInternationalSettingsToSystem -WelcomeScreen $true -NewUser $true` | Yes | | Win11 22H2+ [doc: cmdlet exists] |
| Language-switch hotkeys | `HKCU\Keyboard Layout\Toggle`: `Hotkey`, `Language Hotkey`, `Layout Hotkey` SZ ("3" = none) | No | Sign-out | [community]. Prevents accidental Alt+Shift layout switches |
| Microsoft IME (Japanese) options | `HKCU\Software\Microsoft\IME\15.0\IMEJP\MSIME\*` | No | IME restart | [unverified]. The key-assignment data is mostly binary. "Use previous version of Microsoft IME" is reported at `HKCU\Software\Microsoft\Input\TSF\Tsf3Override\{03b5835f-f03c-411b-9ce2-aa23e1171e36}\NoTsf3Override5` = 1 [unverified, and the value name changed across builds] |
| Time zone | `Set-TimeZone -Id 'Tokyo Standard Time'` (or `tzutil /s`) | No: standard users hold `SeTimeZonePrivilege` by default [unverified] | Live | Idempotence: `(Get-TimeZone).Id` |
| Set the time zone automatically | Service `tzautoupdate`: Start 3 = on, 4 = off | Yes | | Use `system.services.tzautoupdate.startupType` |
| Time sync | `w32tm /config /manualpeerlist:"ntp.nict.jp,0x9" /syncfromflags:manual /update`; `HKLM\SYSTEM\CurrentControlSet\Services\W32Time\Parameters\NtpServer`, `Type` | Yes | `w32tm /resync` | |
| **RTC in UTC (dual-boot with Linux)** | `HKLM\SYSTEM\CurrentControlSet\Control\TimeZoneInformation\RealTimeIsUniversal` DWORD 1 (QWORD on some guides) | Yes | Reboot | [community]. Relevant to a Nix user who dual-boots |

---

## 2. Optional features and capabilities

**Mechanism** (admin, elevated `admin-features.ps1`):

```powershell
# Optional features (DISM "features")
$f = Get-WindowsOptionalFeature -Online -FeatureName 'Microsoft-Windows-Subsystem-Linux'
if ($f.State -ne 'Enabled') {
  $r = Enable-WindowsOptionalFeature -Online -FeatureName $f.FeatureName -All -NoRestart
  if ($r.RestartNeeded) { $restart = $true }
}
# Disable: Disable-WindowsOptionalFeature -Online -FeatureName X -NoRestart
# Capabilities (Features on Demand)
$c = Get-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0'
if ($c.State -ne 'Installed') { Add-WindowsCapability -Online -Name $c.Name }
# Remove: Remove-WindowsCapability -Online -Name X
```

| Feature / capability name | What | Edition | Notes |
|---|---|---|---|
| `Microsoft-Windows-Subsystem-Linux` | WSL | All | Already present if you use nix-windows. `wsl --install --no-distribution` is the modern path |
| `VirtualMachinePlatform` | Needed by WSL2 | All | Reboot |
| `HypervisorPlatform` | WHPX for QEMU, Android emulators, VMware | All | Reboot |
| `Microsoft-Hyper-V-All` | Hyper-V | **Pro/Ent/Edu** | Reboot. Needs `-All` for the parent features |
| `Containers-DisposableClientVM` | Windows Sandbox | **Pro/Ent/Edu** | Reboot. Pair with `.wsb` config files deployed via `windows.file` |
| `Containers` | Windows containers | Pro+ | |
| `Client-ProjFS` | Projected File System (VFS for Git, some tools) | All | |
| `NetFx3` | .NET 3.5 | All | Pulls from WU. Fails on WSUS without the `RepairContentServerSource` policy |
| `TelnetClient`, `TFTP` | | All | |
| `SMB1Protocol` | **Disable** | All | Security hardening |
| `MicrosoftWindowsPowerShellV2Root` | PowerShell 2.0, **disable** | | Removed from Win11 24H2+ images in 2025. `Get-` returns nothing, so treat "absent" as satisfied |
| `Recall` | Recall component | Copilot+ PCs | Disable to remove it (see 1.10) |
| Capability `OpenSSH.Client~~~~0.0.1.0` | ssh client | All | Installed by default on Win11 |
| Capability `OpenSSH.Server~~~~0.0.1.0` | sshd | All | Then set `sshd` to Automatic and configure (9.7) |
| Capability `Language.Basic~~~ja-JP~0.0.1.0`, `Language.Handwriting~~~`, `Language.OCR~~~`, `Language.Speech~~~`, `Language.TextToSpeech~~~` | Language FoDs | All | Or `Install-Language` |
| Capability `Tools.Graphics.DirectX~~~~0.0.1.0` | Graphics Tools (D3D debug layer) | All | Developer use |
| Capability `WMIC~~~~` | Deprecated WMIC | All | Candidate for removal |
| Capabilities `Media.WindowsMediaPlayer~~~~`, `App.StepsRecorder~~~~`, `MathRecognizer~~~~`, `Print.Fax.Scan~~~~`, `Browser.InternetExplorer~~~~` | Legacy | All | Debloat candidates |

**Pitfalls:** names are case-insensitive but exact (use the
`Get-WindowsOptionalFeature -Online` and `Get-WindowsCapability -Online` output).
FoDs need Windows Update or a FoD ISO. `Enable-*` without `-NoRestart` can
prompt to restart. `RestartNeeded` should drive a "reboot required" notice.
Each call takes 5-60 s, so check the state before calling. Pruning: only manage
features that are listed with an explicit desired state.

**Proposed shape:**

```nix
windows.optionalFeatures = {
  VirtualMachinePlatform = true;
  Containers-DisposableClientVM = true;   # hyphens are valid in Nix attr names
  SMB1Protocol = false;
};
windows.capabilities = { "OpenSSH.Server~~~~0.0.1.0" = true; "WMIC~~~~" = false; };
```

---

## 3. Default apps and file associations

**Why it is hard:**

- Per-user choices live in
  `HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\<.ext>\UserChoice`
  and `HKCU\Software\Microsoft\Windows\Shell\Associations\UrlAssociations\<proto>\UserChoice`
  as `ProgId` + `Hash`. The hash is a proprietary function of the extension,
  user SID, ProgId, key timestamp and a salt string. A wrong hash makes Windows
  reset the association ("An app default was reset") **[community; Mozilla
  `WindowsUserChoice.cpp`]**.
- **UCPD.sys** (Feb 2024, KB5034765 and later) blocks writes to the `UserChoice`
  keys for `http`, `https` and `.pdf` (and their `UserChoiceLatest` and
  `UserChoicePrevious` variants) from non-allowlisted processes, including
  `powershell.exe` and `reg.exe` **[community: Kolbicz, Neowin, Techzine]**.
  On the reference machine the driver is running **[local]**.
- **`UserChoiceLatest`** (2025 builds) is a newer key with a different hash
  scheme. It exists on the reference machine for `https` **[local]**. Hash
  details are not public, and older SetUserFTA versions are reportedly
  defeated by it **[community]**.

**Options, best first:**

1. **Policy `DefaultAssociationsConfiguration` [doc]** (Pro/Ent/Edu, device
   scope). Set the GP value under `HKLM\SOFTWARE\Policies\Microsoft\Windows\System`
   (GP element "Default Associations Configuration File"; the value name is
   commonly `DefaultAssociationsConfiguration`, a path to an XML file
   **[unverified: value name]**). Export the XML once with
   `dism /online /export-defaultappassociations:C:\appassoc.xml`, or generate it
   from Nix:

   ```xml
   <DefaultAssociations Version="1">
     <Association Identifier=".txt" ProgId="Applications\code.exe" ApplicationName="VS Code" />
     <Association Identifier="https" ProgId="FirefoxURL-308046B0AF4A39CB" ApplicationName="Firefox" Suggested="true" />
   </DefaultAssociations>
   ```

   It is applied at **sign-in**. Since 22H2, `Suggested="true"` makes an
   association apply once per `Version` (users can change it later). Without it,
   the association is re-applied at **every** sign-in **[doc]**. This is the
   only supported declarative route. It needs admin, works on Education/Pro,
   and requires that the ProgIds exist (the app is installed). The CSP doc
   mentions Microsoft Entra-joined devices for the MDM route. The GPO route
   applies to local machines **[community]**.
2. **`Dism /Online /Import-DefaultAppAssociations:file.xml` [doc].** Applies
   only to **new user profiles** at first sign-in. It is useless for the
   current user.
3. **SetUserFTA / SetDefaultBrowser** (closed-source third-party tools). They
   compute the hash. Protected types need the commercial edition or have to
   work around UCPD. **Not recommended** for an open-source project. Disabling
   UCPD (service `ucpd` Start=4 plus disabling the `UCPD velocity` scheduled
   task) is possible but weakens a security control, so do not automate it.
4. **ProgId registration (does work, and is fully supported):** apps you build
   or script can register `HKCU\Software\Classes\<ProgId>\shell\open\command`,
   `HKCU\Software\Classes\.ext\OpenWithProgids\<ProgId>`, and
   `HKCU\Software\Classes\Applications\<exe>\SupportedTypes`. They then appear
   in "Open with". The user picks the default once. After changing
   associations, call `SHChangeNotify(SHCNE_ASSOCCHANGED)`.

**Recommendation:** `windows.defaultApps.associations = { ".txt" = "Applications\\code.exe"; https = "ChromeHTML"; };`.
Generate the XML into `%ProgramData%\nix-windows\appassoc.xml` and set the
policy value (admin). Document that changes appear at the next sign-in, and
that the option has no effect on Home.

---

## 4. Power

All via `powercfg.exe`. The values are per power scheme (machine-wide).
Standard users can usually change values of the active scheme
**[unverified]**, but put these in an admin script for predictability.

| Setting | Command | Notes |
|---|---|---|
| Screen off / sleep / hibernate timeouts | `powercfg /change monitor-timeout-ac 10`, `monitor-timeout-dc`, `standby-timeout-ac 0` (0 = never), `standby-timeout-dc`, `hibernate-timeout-ac/dc`, `disk-timeout-ac/dc` (minutes) | Applies to the active scheme, live |
| Lid action | `powercfg /setacvalueindex SCHEME_CURRENT SUB_BUTTONS LIDACTION 0` (0 nothing, 1 sleep, 2 hibernate, 3 shut down); `/setdcvalueindex` for battery; then `powercfg /setactive SCHEME_CURRENT` | Aliases: `powercfg /aliases`. `PBUTTONACTION` (power button), `SBUTTONACTION` (sleep button) |
| Active plan | `powercfg /setactive SCHEME_BALANCED | SCHEME_MIN (high performance) | SCHEME_MAX (power saver)` | On **Modern Standby (S0)** systems only Balanced exists |
| Ultimate Performance | `powercfg /duplicatescheme e9a42b02-d5df-448d-aa00-03f14749eb61` | **Not idempotent.** Each call creates a new GUID. Look the scheme up by name in `powercfg /list` first, or pass an explicit destination GUID (`/duplicatescheme <src> <dst>`) |
| Power mode slider (S0 / Balanced) | `powercfg /overlaysetactive <guid>`: best efficiency `961cc777-2547-4f9d-8174-7d86181b8a7a`, balanced `00000000-0000-0000-0000-000000000000`, best performance `ded574b5-45a0-4f42-8737-46345c09c238` | [unverified, undocumented switch] |
| Hibernation | `powercfg /hibernate off|on` | Admin. Off deletes `hiberfil.sys` **and disables Fast Startup** |
| Fast Startup | `HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Power\HiberbootEnabled` = 0 | Admin, next shutdown [community]. Turn off for dual boot (NTFS consistency) |
| Energy Saver threshold | `powercfg /setdcvalueindex SCHEME_CURRENT SUB_ENERGYSAVER ESBATTTHRESHOLD 20` | Laptops |
| USB selective suspend, PCIe ASPM, wake timers | `SUB_USB USBSELECTIVESUSPEND`, `SUB_PCIEXPRESS ASPM`, `SUB_SLEEP RTCWAKE` | |
| Device wake | `powercfg /devicedisablewake "<device name>"` / `/deviceenablewake` | Admin. Names are localized |

**Idempotence:** compare with `powercfg /query SCHEME_CURRENT SUB_SLEEP STANDBYIDLE`
(parse "Current AC Power Setting Index"). Re-setting the same value is
harmless. **Pitfalls:** OEM utilities (Lenovo Vantage, Armoury Crate) rewrite
plans. `SCHEME_CURRENT` changes if the user switches plans. Setting values on a
named GUID is more deterministic.

**Proposed shape:**

```nix
system.power = {
  plan = "balanced";                        # or { guid = "..."; }
  ac = { displayOff = 15; sleep = 0; hibernate = 0; lid = "nothing"; };
  dc = { displayOff = 5; sleep = 15; lid = "sleep"; };
  hibernate = false; fastStartup = false;
};
```

---

## 5. Security: Microsoft Defender and Windows Firewall

### 5.1 Defender (admin, `admin-defender.ps1`)

| Item | Mechanism | Notes |
|---|---|---|
| Path, process and extension exclusions | `Add-MpPreference -ExclusionPath 'C:\src' -ExclusionProcess 'node.exe' -ExclusionExtension '.o'`; `Remove-MpPreference ...` | `Add` is idempotent (no duplicates). Pruning needs an ownership record. Since 2022, `Get-MpPreference` shows exclusions only to admins |
| Cloud and sample submission | `Set-MpPreference -MAPSReporting Advanced -SubmitSamplesConsent SendSafeSamples` | |
| PUA protection | `Set-MpPreference -PUAProtection Enabled` | |
| Controlled folder access | `Set-MpPreference -EnableControlledFolderAccess Enabled`; `Add-MpPreference -ControlledFolderAccessAllowedApplications <exe>` | Breaks git and toolchains writing to Documents. Default off |
| ASR rules | `Add-MpPreference -AttackSurfaceReductionRules_Ids <guid> -AttackSurfaceReductionRules_Actions Enabled` | |
| **Dev Drive performance mode** | `Set-MpPreference -PerformanceModeStatus Enabled`, then `fsutil devdrv trust D:` | Defender scans asynchronously on trusted Dev Drives. Better than broad exclusions |

**Pitfalls:** **Tamper Protection** silently ignores changes to protected
settings (real-time monitoring and similar). It cannot be toggled
programmatically; only the Windows Security UI or Intune can. With third-party
AV, Defender is passive and the cmdlets fail. Exclusions are a security
trade-off, so document it.

### 5.2 Windows Firewall (admin)

```powershell
$name = 'nix-windows-sshd'
$rule = Get-NetFirewallRule -Name $name -ErrorAction SilentlyContinue
if ($rule) { Remove-NetFirewallRule -Name $name }   # simplest exact convergence
New-NetFirewallRule -Name $name -DisplayName 'sshd (nix-windows)' -Group 'nix-windows' `
  -Direction Inbound -Action Allow -Protocol TCP -LocalPort 22 -Profile Private
# prune
Get-NetFirewallRule -Group 'nix-windows' | Where-Object Name -notin $desired | Remove-NetFirewallRule
```

- Use `-Group 'nix-windows'` for ownership. **Do not** match built-in rules by
  `-DisplayGroup`, because display names are **localized** ("ファイルとプリンターの共有").
  Use the resource-string group (for example
  `Enable-NetFirewallRule -Group '@FirewallAPI.dll,-28502'`) **[community]**.
- Profiles: `Set-NetFirewallProfile -Profile Domain,Private,Public -Enabled True -DefaultInboundAction Block -NotifyOnListen False`.
- **WSL / Hyper-V firewall** (relevant to `programs.wsl` with mirrored
  networking): `Set-NetFirewallHyperVVMSetting -Name '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}' -DefaultInboundAction Allow`,
  or `New-NetFirewallHyperVRule` **[community: GUID is the WSL VM creator id]**.
- Network category (affects which rules apply):
  `Set-NetConnectionProfile -InterfaceAlias 'Wi-Fi' -NetworkCategory Private` (admin, live).
  It is per network, so key it by `Name` from `Get-NetConnectionProfile`.

### 5.3 UAC and Administrator Protection

`HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System`:
`ConsentPromptBehaviorAdmin` (0 elevate without prompting ... 5 default),
`PromptOnSecureDesktop` 0/1 (live), `EnableLUA` (**never set to 0**; reboot,
breaks appx). "Administrator protection" (2025) uses
`TypeOfAdminApprovalMode` = 2 **[unverified]**. Expose it at most as
`security.uac.dimDesktop`. Lowering UAC is a security regression.

---

## 6. Networking: hosts, DNS, proxy

### 6.1 hosts file

- Path `C:\Windows\System32\drivers\etc\hosts`. **Admin** is required to write
  it, so `windows.file` from WSL cannot write it (`/mnt/c` honours the NTFS ACL).
- Use the **managed-block** pattern: replace the text between
  `# BEGIN nix-windows` and `# END nix-windows`, keep the rest. Write ASCII or
  UTF-8 **without BOM** (a BOM corrupts the first entry) **[community]**. Then
  run `Clear-DnsClientCache`.
- **Pitfall:** Defender flags hosts entries that redirect Microsoft telemetry
  or update domains (`SettingsModifier:Win32/HostsFileHijack`) and may revert
  the file **[community]**.
- WSL generates `/etc/hosts` from the Windows hosts file (`generateHosts`), so
  entries propagate to the distro.

### 6.2 DNS (admin)

- `Set-DnsClientServerAddress -InterfaceAlias 'Ethernet' -ServerAddresses 1.1.1.1,1.0.0.1`;
  revert with `-ResetServerAddresses` (back to DHCP).
- DNS over HTTPS (Win11): `Add-DnsClientDohServerAddress -ServerAddress 1.1.1.1 -DohTemplate 'https://cloudflare-dns.com/dns-query' -AllowFallbackToUdp $false -AutoUpgrade $true`.
  The per-interface DoH toggle lives under
  `HKLM\SYSTEM\CurrentControlSet\Services\Dnscache\InterfaceSpecificParameters\{if-GUID}\DohInterfaceSettings\...` **[unverified]**.
  Policy: `HKLM\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient\DoHPolicy` (0-3) **[community]**.
- Suffix search list: `Set-DnsClientGlobalSetting -SuffixSearchList @('corp.example')`.
  NRPT rules: `Add-DnsClientNrptRule`.
- **Pitfalls:** interface aliases are **localized** ("イーサネット") and
  user-renamable. Select by `InterfaceDescription`, by MAC
  (`Get-NetAdapter | ? MacAddress -eq ...`), or "all physical up adapters".
  VPN clients override DNS.

### 6.3 Proxy

- WinINet (per user, no admin):
  `HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings`:
  `ProxyEnable` DWORD, `ProxyServer` SZ (`host:port` or `http=h:p;https=h:p`),
  `ProxyOverride` SZ (`<local>;*.example.com`), `AutoConfigURL` SZ,
  `AutoDetect`.
- **Pitfall:** WinINet and the Settings app also keep a binary copy in
  `...\Internet Settings\Connections\DefaultConnectionSettings`, and the binary
  can win. Robust apply: call
  `InternetSetOption(INTERNET_OPTION_PER_CONNECTION_OPTION)` (writes both),
  then `INTERNET_OPTION_SETTINGS_CHANGED` (39) and `INTERNET_OPTION_REFRESH`
  (37) through P/Invoke **[community]**.
- WinHTTP (services, BITS, some updaters; admin):
  `netsh winhttp set proxy proxy-server="h:p" bypass-list="<local>"` or
  `netsh winhttp import proxy source=ie`; reset with `netsh winhttp reset proxy`.
- CLI tools: `HTTP_PROXY`, `HTTPS_PROXY`, `NO_PROXY` via `environment.variables`.
  WSL can inherit via `autoProxy` (wslconfig).

---

## 7. Startup apps, context menus, Send To, shortcuts, pins

### 7.1 Startup apps (Run keys)

- `HKCU\Software\Microsoft\Windows\CurrentVersion\Run\<Name>` SZ = `"C:\path\app.exe" --args`
  (no admin). HKLM `Run` is admin and applies to all users. `RunOnce` runs once.
- **StartupApproved** (the Task Manager and Settings toggle):
  `HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run\<same Name>`
  REG_BINARY 12 bytes. First byte `02` = enabled, `03` = disabled; bytes 4-11 =
  FILETIME of when it was disabled. On the reference machine, entries with first
  byte `02` and `03` were both observed **[local]**. **Pitfall:** if the user
  once disabled an app, rewriting the Run value does not re-enable it. A
  declarative `enable = true` must also write `02 00 00 00 00 00 00 00 00 00 00 00`
  (or delete the StartupApproved value).
- Startup folder: `%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup\*.lnk`,
  with a matching `StartupApproved\StartupFolder\<file.lnk>`.
- Elevated startup programs: use a scheduled task with a logon trigger and
  `-RunLevel Highest` (already possible with `windows.tasks`).
- Startup delay: `HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Serialize\StartupDelayInMSec` = 0 **[community]**.
- Packaged (Store) app startup tasks: state under
  `HKCU\Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\SystemAppData\<PFN>\<TaskId>\State`
  (0/1 disabled, 2 enabled) **[unverified]**.
- Live: takes effect at next sign-in. Pruning: keep an ownership record of the
  names you manage.

### 7.2 Context menu entries (shell verbs)

```
HKCU\Software\Classes\<target>\shell\<VerbKey>
    (Default) or MUIVerb = "Open with VS Code"
    Icon      = "C:\...\Code.exe,0"
    Extended  = ""          (only with Shift+right-click)
    Position  = "Top" | "Bottom"
    SeparatorBefore / SeparatorAfter = ""
HKCU\Software\Classes\<target>\shell\<VerbKey>\command
    (Default) = "\"C:\...\Code.exe\" \"%1\""    (%V for Directory\Background)
```

- Targets: `*` (all files), `.ext` or `SystemFileAssociations\.ext`,
  `Directory`, `Directory\Background`, `Drive`, `AllFilesystemObjects`, `Folder`.
- No admin is needed (`HKCU\Software\Classes` overlays HKCR), and changes are
  live. **Win11:** these appear only under "Show more options" unless the
  classic menu is enabled (1.7). Appearing in the new menu requires an
  `IExplorerCommand` implementation plus package identity (a sparse MSIX), which
  is out of scope.
- Cascading menus: `SubCommands=""` + `shell\<sub>` keys, or `ExtendedSubCommandsKey`.
- Hide unwanted shell extensions (for example "Edit with Clipchamp", "Ask
  Copilot"): `HKCU\Software\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked\{CLSID}` = ""
  (Explorer restart; CLSIDs vary, **[unverified]**). Hide a static verb: add a
  `LegacyDisable` or `ProgrammaticAccessOnly` SZ value.
- "New" menu templates: `HKCU\Software\Classes\.ext\ShellNew\NullFile` = "".
- Reverting requires **key deletion** (registry module gap).

### 7.3 Send To

`%APPDATA%\Microsoft\Windows\SendTo\*.lnk`. Plain `.lnk` files are binary, so
generate them with the shortcut helper below.

### 7.4 Shortcuts (.lnk) and .url

```powershell
$sh = New-Object -ComObject WScript.Shell
$lnk = $sh.CreateShortcut("$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Tool.lnk")
$lnk.TargetPath = 'C:\Tools\tool.exe'; $lnk.Arguments = '--flag'
$lnk.WorkingDirectory = 'C:\Tools'; $lnk.IconLocation = 'C:\Tools\tool.exe,0'
$lnk.Hotkey = 'CTRL+ALT+T'; $lnk.WindowStyle = 1
$lnk.Save()
```

- Idempotence: read back the same properties and compare; otherwise always
  rewrite (only the mtime changes).
- Locations: user Start menu `%APPDATA%\Microsoft\Windows\Start Menu\Programs`,
  all users `%ProgramData%\Microsoft\Windows\Start Menu\Programs` (admin),
  Desktop, Startup, SendTo.
- **Pitfalls:** `WScript.Shell` cannot set `System.AppUserModel.ID` (needed for
  toasts and some taskbar grouping). That requires `IPropertyStore` through
  C# `Add-Type`. Shortcut hotkeys work only for shortcuts in the Start menu or
  on the Desktop.
- `.url` files are INI text (`[InternetShortcut]\nURL=...`), so plain
  `windows.file` deployment works.

### 7.5 Taskbar pins (supported, policy-based) [doc]

- Write a `LayoutModification.xml` with `<CustomTaskbarLayoutCollection PinListPlacement="Replace">`
  and `<taskbar:UWA AppUserModelID=...>` or
  `<taskbar:DesktopApp DesktopApplicationID=... | DesktopApplicationLinkPath=...>`.
  Since 24H2 + KB5060829, `PinGeneration="N"` lets users unpin without the pin
  being re-added until N changes.
- Deploy via the GPO "Start Layout" (User or Computer). Registry:
  `HKCU|HKLM\SOFTWARE\Policies\Microsoft\Windows\Explorer\StartLayoutFile` (REG_EXPAND_SZ path)
  and `LockedStartLayout` = 1 **[community: value names from the Win10 ADMX]**.
  GPO is re-applied when the file timestamp changes, at sign-in. Builds
  26200.5722+ apply it instantly **[doc]**. Without the policy, copying to
  `C:\Users\Default\AppData\Local\Microsoft\Windows\Shell\LayoutModification.xml`
  affects **new profiles only**.
- `Import-StartLayout` is not supported for the taskbar on Win11 **[doc]**.
- Unsupported user-level alternative (fragile): the `Taskband\Favorites` binary
  plus `.lnk` files in `%APPDATA%\Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar`.

### 7.6 Start pins

- Supported: **`ConfigureStartPins`** with a JSON
  `{"pinnedList":[{"packagedAppId":"Microsoft.WindowsTerminal_8wekyb3d8bbwe!App"},{"desktopAppLink":"%APPDATA%\\Microsoft\\Windows\\Start Menu\\Programs\\Tool.lnk"}]}`.
  CSP on 22H2+, GPO "Configure Start Pins" only from **24H2 + KB5062660** [doc].
  Editions: Pro/Ent/Edu [doc]. The GPO's registry value location is
  **[unverified]** (likely `SOFTWARE\Policies\Microsoft\Windows\Explorer`,
  value `ConfigureStartPins`, REG_SZ JSON). Confirm by setting it once in
  `gpedit` and reading the registry. A "persistent vs. apply-once" option was
  reported for 24H2 **[community]**.
- Unsupported: copy a captured `start2.bin` (or `start.bin`) to
  `%LOCALAPPDATA%\Packages\Microsoft.Windows.StartMenuExperienceHost_cw5n1h2txyewy\LocalState\`
  and restart `StartMenuExperienceHost`. The blob is opaque and build-specific
  **[community]**.

---

## 8. Keyboard remapping (no runtime daemon)

### 8.1 Scancode Map

`HKLM\SYSTEM\CurrentControlSet\Control\Keyboard Layout\Scancode Map` (REG_BINARY), admin, **reboot required** (sign-out is not enough):

```
00 00 00 00  00 00 00 00   header (version, flags)
NN 00 00 00                count = mappings + 1 (DWORD LE)
<new> <old>                each entry: WORD new scancode, WORD old scancode (LE)
00 00 00 00                terminator
```

- CapsLock to Left Ctrl: `00000000 00000000 02000000 1D003A00 00000000`.
- Swap CapsLock and Ctrl: count 3, entries `1D00 3A00` and `3A00 1D00`.
- Extended keys use the `E0` prefix in the high byte: Right Ctrl `E0 1D` is
  stored as `1D E0`; Right Alt `38 E0`. Disable a key by mapping it to `0000`.
- Japanese keys: 無変換 `0x7B`, 変換 `0x79`, カタカナひらがな `0x70`,
  半角/全角 `0x29` (JIS), 英数/CapsLock `0x3A`.
- Applies to every keyboard and user, including the sign-in screen. Per-user
  `HKCU\Keyboard Layout\Scancode Map` is **not honoured** on modern NT
  **[community]**.
- Idempotence: compare bytes. Removing the mapping means deleting the value.
  This is a static complement to `programs.kanata` and `programs.autohotkey`,
  and it also works in elevated windows, UAC prompts and games.

### 8.2 Hardware keyboard layout (JIS vs. US)

`HKLM\SYSTEM\CurrentControlSet\Services\i8042prt\Parameters` (admin, reboot):

| Layout | `LayerDriver JPN` (SZ) | `OverrideKeyboardIdentifier` (SZ) | `OverrideKeyboardSubtype` (DWORD) | `OverrideKeyboardType` (DWORD) |
|---|---|---|---|---|
| US 101/102 | `kbd101.dll` | `PCAT_101KEY` | 0 | 7 |
| JIS 106/109 | `kbd106.dll` | `PCAT_106KEY` | 2 | 7 |

**[community]**. Settings > Time & language > Japanese > Options > Hardware
keyboard layout writes these values. This is very relevant for a Japanese-locale
machine with a US keyboard (or the reverse). Proposed:
`i18n.hardwareKeyboardLayout = "us" | "jis";`.

---

## 9. Developer settings

| Item | Mechanism | Admin | Refresh | Notes |
|---|---|---|---|---|
| **Developer Mode** | `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock\AllowDevelopmentWithoutDevLicense` = 1 (also `AllowAllTrustedApps` = 1) | Yes | Live | [community; MS "Enable your device for development" describes the toggle]. Enables **unprivileged symlinks** (`SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE`, which git, pnpm and Nix-ish tools use) and loose-file appx sideloading. Policy twin: `HKLM\SOFTWARE\Policies\Microsoft\Windows\Appx\AllowDevelopmentWithoutDevLicense` |
| **Long paths** | `HKLM\SYSTEM\CurrentControlSet\Control\FileSystem\LongPathsEnabled` DWORD 1 | Yes | New processes (reboot recommended) | [doc: "Maximum Path Length Limitation"]. Apps also need a `longPathAware` manifest. git needs `core.longpaths=true` (git module) |
| **sudo for Windows** | `sudo config --enable normal` (inline) / `forceNewWindow` / `disableInput` / `disable`; registry `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Sudo\Enabled` 0 off, 1 new window, 2 input disabled, 3 inline | Yes | Live | [community for the value mapping; doc: Sudo CSP default 3]. Policy cap: `HKLM\SOFTWARE\Policies\Microsoft\Windows\Sudo` [doc: key] (value name [unverified]). Key absent on the reference machine (sudo disabled) [local]. Win11 24H2+ |
| Symlink right without Developer Mode | `SeCreateSymbolicLinkPrivilege` via `secedit /export` + edit + `secedit /configure /areas USER_RIGHTS` | Yes | Sign-out | Admins still need elevation (filtered token). Prefer Developer Mode |
| **Default terminal** | `HKCU\Console\%%Startup\DelegationConsole` and `DelegationTerminal` (SZ GUIDs). Windows Terminal: `{2EACA947-7F5F-4CFA-BA87-8F7FBEEFBE69}` / `{E12CFF52-A866-4C77-9A90-F570A7AA2C6B}`; conhost: `{B23D10C0-E52E-411E-9D5B-C09FDF709C7D}` for both; "Let Windows decide": `{00000000-0000-0000-0000-000000000000}` | No | New consoles | [community]. Natural option for `programs.windows-terminal.setAsDefault` |
| conhost defaults | `HKCU\Console\VirtualTerminalLevel` = 1 (ANSI escapes in conhost), `FaceName`, `FontSize`, `QuickEdit`, `CodePage` (65001 per console) | No | New consoles | [community] |
| PowerShell execution policy | 5.1: `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` (writes `HKCU\Software\Microsoft\PowerShell\1\ShellIds\Microsoft.PowerShell\ExecutionPolicy`). 7.x: `~\Documents\PowerShell\powershell.config.json` with `{"Microsoft.PowerShell:ExecutionPolicy":"RemoteSigned"}` | No | New sessions | [doc: about_Execution_Policies / about_PowerShell_Config]. Fits `programs.powershell.executionPolicy` |
| OpenSSH server config | `%ProgramData%\ssh\sshd_config`; `HKLM\SOFTWARE\OpenSSH\DefaultShell` = `C:\Program Files\PowerShell\7\pwsh.exe` | Yes | `Restart-Service sshd` | [doc: OpenSSH server configuration]. **Pitfall:** `administrators_authorized_keys` and `sshd_config` must be owned by and only writable by Administrators and SYSTEM, or sshd ignores them. Files deployed by `windows.file` from WSL as the user will have the wrong ACL, so set it with `icacls` in the admin script |
| **Dev Drive** | `Format-Volume -DriveLetter D -DevDrive` (destructive) or a VHDX; `fsutil devdrv trust D:`; `fsutil devdrv setfiltersallowed "PrjFlt, bindFlt, wcifs"`; Defender performance mode | Yes | | Only `trust` and filters are safe to manage declaratively. Never format automatically |
| Per-directory case sensitivity | `fsutil file setCaseSensitiveInfo <dir> enable` | No (owner) | Live | Useful for repos shared with WSL |
| **System environment and PATH** | `[Environment]::SetEnvironmentVariable(n, v, 'Machine')` (writes `HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Environment`) + `WM_SETTINGCHANGE "Environment"` | Yes | Broadcast | Extends `environment.*` to machine scope |
| Windows Sandbox configs | `.wsb` XML files (`<Configuration><MappedFolders>...<LogonCommand>`) | No | | Pure files. Trivial with `windows.file` and a typed generator |
| Remote Desktop host | `HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server\fDenyTSConnections` = 0 + `Enable-NetFirewallRule -Group '@FirewallAPI.dll,-28752'` | Yes | Live | Pro/Ent/Edu only [community: group id] |

---

## 10. Windows Update and Delivery Optimization (admin)

| Setting | Mechanism | Edition | Notes |
|---|---|---|---|
| Active hours (user preference) | `HKLM\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings\ActiveHoursStart` / `ActiveHoursEnd` (0-23), `SmartActiveHoursState` 0 | All | [community] |
| Active hours (policy) | `HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\SetActiveHours` = 1, `ActiveHoursStart`, `ActiveHoursEnd` | Pro+ | |
| Restart notifications | `UX\Settings\RestartNotificationsAllowed2` = 1 | All | [community] |
| "Get the latest updates as soon as they're available" | `UX\Settings\IsContinuousInnovationOptedIn` 0/1 | All | [unverified] |
| Feature/quality update deferral | Policy key above: `DeferFeatureUpdates` = 1 + `DeferFeatureUpdatesPeriodInDays` (0-365); `DeferQualityUpdates` = 1 + `DeferQualityUpdatesPeriodInDays` (0-30) | **Pro/Ent/Edu** (WUfB) | Home ignores them |
| Pin a feature version | `TargetReleaseVersion` = 1, `ProductVersion` = "Windows 11", `TargetReleaseVersionInfo` = "25H2" | Pro+ (Home [unverified]) | Must be updated when the pinned release reaches end of service |
| No drivers via WU | `ExcludeWUDriversInQualityUpdate` = 1 | Pro+ | |
| No auto-restart while signed in | `...\WindowsUpdate\AU\NoAutoRebootWithLoggedOnUsers` = 1 | Pro+ | Legacy. Behaviour varies on modern builds |
| Pause updates | `UX\Settings\PauseUpdatesExpiryTime` and similar | | Time-relative, so **not declarative**. Skip |
| Store auto-update | `HKLM\SOFTWARE\Policies\Microsoft\WindowsStore\AutoDownload` = 2 (off) / 4 (on) | Ent/Edu | [community] |
| Delivery Optimization mode | Policy `HKLM\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization\DODownloadMode`: 0 HTTP only, 1 LAN, 2 Group, 3 Internet, 99 Simple, 100 Bypass (deprecated) | All | [doc: key path and CSP name; value table from memory, re-check against the DO reference]. The Settings-UI value lives at `HKU\S-1-5-20\Software\Microsoft\Windows\CurrentVersion\DeliveryOptimization\Settings\DownloadMode` [unverified]. Restart `DoSvc` or reboot |
| DO bandwidth | `DOMaxForegroundDownloadBandwidth`, `DOMaxBackgroundDownloadBandwidth` (KB/s), `DOPercentageMaxForegroundBandwidth` | All | |

Refresh: WU re-reads its policies at its next scan; `UsoClient StartScan` is
undocumented. Verify with `Get-ItemProperty`. The Settings page shows "Some
settings are managed by your organization" once any `Policies` value exists;
document this so users are not surprised.

---

## 11. Group Policy applicability summary (Home vs. Pro vs. Ent/Edu)

| Edition | gpedit | Registry.pol / LGPO | Direct registry writes | Edition-gated consumers |
|---|---|---|---|---|
| Home | No | [unverified] | Work for non-gated policies | WUfB deferral, ConfigureStartPins, DefaultAssociationsConfiguration, Start Layout, Hyper-V and Sandbox features are unavailable |
| Pro | Yes | Yes | Yes | No `AllowTelemetry=0`, `DisableWindowsConsumerFeatures`, `NoLockScreen`, `RemoveMicrosoftCopilotApp`, Settings agent, several Recall knobs |
| Enterprise/Education (reference machine) | Yes | Yes | Yes | Full surface |

Recommendation: direct registry writes (the current approach) plus edition
warnings, with ownership-tracked pruning so that removing an option removes the
policy value. Offer an opt-in LGPO backend later only if users want `gpedit`
visibility.

---

## 12. Debloating: preinstalled appx

```powershell
# current user, no admin
Get-AppxPackage -Name 'Microsoft.BingNews' | Remove-AppxPackage
# all users + stop provisioning for new users (admin)
Get-AppxPackage -AllUsers -Name 'Microsoft.BingNews' | Remove-AppxPackage -AllUsers
Get-AppxProvisionedPackage -Online | Where-Object DisplayName -eq 'Microsoft.BingNews' |
  Remove-AppxProvisionedPackage -Online
```

- Idempotent by construction: if the package is absent, there is nothing to do.
  Removing a provisioned package records it under
  `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Appx\AppxAllUserStore\Deprovisioned\<PackageFamilyName>`,
  which prevents reinstallation at feature updates **[community]**.
- `NonRemovable` and system packages throw errors. Check
  `(Get-AppxPackage X).NonRemovable` and skip them with a warning.
- Common candidates: `Microsoft.BingNews`, `Microsoft.BingWeather`,
  `Microsoft.BingSearch`, `Microsoft.GetHelp`, `Microsoft.Getstarted` (Tips),
  `Microsoft.MicrosoftSolitaireCollection`, `Microsoft.WindowsFeedbackHub`,
  `Clipchamp.Clipchamp`, `Microsoft.Todos`, `Microsoft.PowerAutomateDesktop`,
  `Microsoft.MicrosoftOfficeHub`, `Microsoft.OutlookForWindows`,
  `MSTeams`, `Microsoft.Copilot`, `Microsoft.549981C3F5F10` (Cortana),
  `Microsoft.YourPhone`, `MicrosoftCorporationII.QuickAssist`, `Microsoft.ZuneMusic`.
- **Built-in denylist** (the module should refuse to remove these):
  `Microsoft.DesktopAppInstaller` (**this is winget**, which `programs.winget`
  needs), `Microsoft.WindowsStore`, `Microsoft.StorePurchaseApp`,
  `Microsoft.VCLibs.*`, `Microsoft.UI.Xaml.*`, `Microsoft.NET.Native.*`,
  `Microsoft.WindowsAppRuntime.*`, `Microsoft.SecHealthUI`,
  `Microsoft.WindowsTerminal` (if `programs.windows-terminal` is enabled).
- **Pitfalls:** removing `Microsoft.XboxGamingOverlay` produces
  `ms-gamebar` "you need a new app" popups unless Game DVR is also disabled.
  The Store and consumer features may push apps back (1.9). Edge is removable
  only in the EEA. OneDrive is a Win32 app (`winget uninstall Microsoft.OneDrive`,
  plus the policy `HKLM\SOFTWARE\Policies\Microsoft\Windows\OneDrive\DisableFileSyncNGSC` = 1).

---

## 13. Other app configs worth a module (only notable ones)

| App | Mechanism | Notes |
|---|---|---|
| Sysinternals | `HKCU\Software\Sysinternals\<Tool display name>\EulaAccepted` = 1 | Trivial. Avoids the EULA dialog on first run of every tool |
| Everything | `%APPDATA%\Everything\Everything.ini` (`Everything-1.5a.ini` for 1.5) | **Everything rewrites the ini on exit.** Stop it before deploying, or set values through `Everything.exe -install-config`. Search options, exclude lists and hotkeys are high value |
| 7-Zip | `HKCU\Software\7-Zip\Options` (`ContextMenu` bitmask, `CascadedMenu`) | Small |
| Docker Desktop | `%APPDATA%\Docker\settings-store.json` | JSON, but rewritten by the app |
| Windows Sandbox | `.wsb` files | See 9 |

---

## 14. Refresh requirement cheat sheet

| Needs | Items |
|---|---|
| Nothing (live) | Notifications per app, sound events, Run keys (next sign-in for effect), context-menu verbs, GPU preference, Storage Sense, clipboard history, privacy ConsentStore, most taskbar values |
| SPI call (else next sign-in) | Keyboard repeat and delay, mouse speed and acceleration, button swap, double-click, wheel lines, cursors, wallpaper, screensaver, Snap master switch, animations, X-mouse, sticky keys |
| `WM_SETTINGCHANGE` | `"ImmersiveColorSet"`: theme, accent. `"intl"`: formats. `"Environment"`: env vars. `"Policy"`: policy values |
| Explorer restart | Classic context menu, Home/Gallery/OneDrive namespace pins, blocked shell extensions, StuckRects3 auto-hide, Bing-in-search policy, some Explorer\Advanced values for already open windows |
| Sign-out | Display language, layout hotkeys, taskbar layout XML (pre-26200.5722), DefaultAssociationsConfiguration, some accessibility values, symlink user right |
| Reboot | Scancode Map, i8042prt layout, UTF-8 code page, system locale, optional features, HwSchMode, RealTimeIsUniversal, AllowRecallEnablement=0, EnableLUA |

---

## 15. Recommended next modules

Ranked by value to effort for nix-windows. "Admin" means it goes through
`windows.adminScripts` / `admin-*.ps1`.

| # | Module / option | Value | Effort | Admin | Proposed shape |
|---|---|---|---|---|---|
| 1 | **Apply-hook infrastructure** (SPI calls, deduplicated `WM_SETTINGCHANGE`, optional Explorer restart, sign-out/reboot notices) and registry **deletion** support. Fixes `defaults.input` not applying live | High: unlocks most items below | Low-medium | No | `system.defaults.restartExplorer = "ifNeeded";` `system.registry.HKCU.Software.Foo.Bar = null; # delete` |
| 2 | **`system.defaults` expansion: taskbar, Start, Explorer, multitasking** (pure HKCU registry) | High | Low | No | `system.defaults.taskbar = { showSeconds = true; endTask = true; combineButtons = "never"; autoHide = false; };` `system.defaults.explorer = { compactView = true; classicContextMenu = true; hideHome = true; hideGallery = true; showProtectedOsFiles = false; quickAccess.showFrequent = false; };` `system.defaults.start.showRecommendations = false;` `system.defaults.multitasking = { snapLayouts = false; altTabTabs = "none"; shakeToMinimize = false; };` |
| 3 | **`system.defaults.privacy` + suggestions/ads** (ContentDeliveryManager, AdvertisingInfo, tailored experiences, ConsentStore capabilities) | High | Low | Mostly no | `system.defaults.privacy = { advertisingId = false; tailoredExperiences = false; suggestions = false; silentAppInstalls = false; };` `privacy.capabilities.microphone = "allow";` |
| 4 | **`system.developer`**: Developer Mode, long paths, sudo, default terminal, execution policy, conhost VT | High (developer audience) | Low | Mixed | `system.developer = { developerMode = true; longPaths = true; sudo = "inline"; };` `programs.windows-terminal.setAsDefault = true;` `programs.powershell.executionPolicy = "RemoteSigned";` |
| 5 | **`windows.optionalFeatures` / `windows.capabilities`** | High (WSL, Sandbox, Hyper-V, OpenSSH, SMB1 off) | Low-medium | Yes | `windows.optionalFeatures = { VirtualMachinePlatform = true; "Containers-DisposableClientVM" = true; SMB1Protocol = false; };` `windows.capabilities."OpenSSH.Server~~~~0.0.1.0" = true;` |
| 6 | **`system.keyboard.remap`** (Scancode Map) + hardware layout | High for keyboard users; static, works in UAC and games | Low (binary encoder in Nix) | Yes, reboot | `system.keyboard.remap = { CapsLock = "LeftCtrl"; RightAlt = "Kana"; };` `i18n.hardwareKeyboardLayout = "us";` |
| 7 | **`system.defaults.ai` / curated policies** (Recall, Click to Do, Copilot key, Paint AI, widgets board, Bing in search, search highlights) with edition metadata | High (popular, fast-moving) | Low | Yes (policies) | `system.defaults.ai = { recall = "removed"; clickToDo = false; copilotKey = "Microsoft.WindowsTerminal_8wekyb3d8bbwe!App"; };` `system.defaults.search = { webResults = false; highlights = false; };` `system.defaults.widgets.enable = false;` |
| 8 | **`windows.startup`** (Run keys + StartupApproved, ownership pruning) | Medium-high | Low | No | `windows.startup.Flow = { command = ''"%LOCALAPPDATA%\FlowLauncher\Flow.Launcher.exe"''; enable = true; };` `windows.startup.OneDrive.enable = false;` |
| 9 | **`system.power`** (powercfg) | Medium-high (laptops, desktops left on) | Low-medium | Yes | See section 4 shape |
| 10 | **`windows.shortcuts`** (.lnk generation for Start menu, Desktop, SendTo, Startup) | Medium | Medium | No | `windows.shortcuts."%APPDATA%/Microsoft/Windows/Start Menu/Programs/Tool.lnk" = { target = "C:\\Tools\\tool.exe"; args = "--x"; icon = "..."; hotkey = "Ctrl+Alt+T"; };` |
| 11 | **`windows.contextMenu`** (shell verbs, blocked extensions) | Medium | Low (needs key deletion from #1) | No | `windows.contextMenu.directoryBackground.openTerminalHere = { label = "Open WezTerm here"; command = ''wezterm-gui.exe start --cwd "%V"''; icon = "..."; };` |
| 12 | **`networking.hosts` + `networking.firewall`** (managed block; `-Group nix-windows` rules with pruning; Hyper-V/WSL firewall default) | Medium | Medium | Yes | `networking.hosts."127.0.0.1" = [ "dev.local" ];` `networking.firewall.rules.sshd = { direction = "in"; protocol = "tcp"; port = 22; profile = [ "private" ]; };` `networking.firewall.wslInbound = "allow";` |
| 13 | **`security.defender`** (exclusions with ownership record, PUA, Dev Drive trust and performance mode) | Medium (big build speedups) | Low-medium | Yes | `security.defender = { exclusions.paths = [ "C:\\src" ]; exclusions.processes = [ "cargo.exe" ]; devDrive.trust = [ "D:" ]; performanceMode = true; };` |
| 14 | **`windows.appx.remove`** (debloat with denylist guard) | Medium | Medium | Partial | `windows.appx.remove = [ "Microsoft.BingNews" "Clipchamp.Clipchamp" "Microsoft.Copilot" ]; windows.appx.deprovision = true;` |
| 15 | **`i18n` / `time`** (language list, IME tip, culture, home location, time zone, UTF-8 ACP, RTC UTC, layout hotkeys) | Medium (high for a ja-JP user) | Medium | Mixed | `i18n = { languages = [ "ja-JP" "en-US" ]; defaultInputMethod = "ms-ime-ja"; culture = "ja-JP"; homeLocation = 122; utf8 = false; disableLayoutHotkeys = true; };` `time = { timeZone = "Tokyo Standard Time"; rtcIsUtc = true; };` |
| 16 | **`system.defaults.appearance` extended**: wallpaper (SPI), accent, cursor scheme, sounds off, screensaver | Medium | Medium | No | `system.defaults.appearance = { wallpaper = { source = ./wall.png; style = "fill"; }; accentColor = "#4C6EF5"; accentOnTitleBars = true; cursorScheme = { name = "Bibata"; files = ./cursors; }; sounds = "none"; };` |
| 17 | **Taskbar pins / Start pins** (LayoutModification.xml + StartLayoutFile policy; ConfigureStartPins JSON on 24H2+) | Medium | Medium | Yes | `windows.taskbar.pins = [ { aumid = "Microsoft.WindowsTerminal_8wekyb3d8bbwe!App"; } { link = "%APPDATA%/.../Tool.lnk"; } ]; windows.taskbar.pinsReplaceDefaults = true;` `windows.start.pins = [ ... ];` |
| 18 | **`windows.defaultApps`** via the `DefaultAssociationsConfiguration` policy | Medium (high demand, but sign-in only, Pro+, and installed apps' ProgIds required) | Medium | Yes | `windows.defaultApps = { ".txt" = "Applications\\Code.exe"; https = { progId = "FirefoxURL-308046B0AF4A39CB"; suggested = true; }; };` |

**Do not pursue:** Do Not Disturb/Focus, Night light (CloudStore blobs),
Explorer per-folder views (Bags), writing UserChoice hashes or disabling UCPD,
pause-updates timestamps, and a general "disable all unlisted" pruning of
features, services or apps.

---

## Sources

- [WindowsAI Policy CSP](https://learn.microsoft.com/en-us/windows/client-management/mdm/policy-csp-windowsai) (Recall, Click to Do, Copilot key, Paint, TurnOffWindowsCopilot deprecation, editions)
- [ApplicationDefaults Policy CSP](https://learn.microsoft.com/en-us/windows/client-management/mdm/policy-csp-applicationdefaults) (DefaultAssociationsConfiguration, Version and Suggested attributes)
- [Export or Import Default Application Associations (DISM)](https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/export-or-import-default-application-associations)
- [Start policy settings](https://learn.microsoft.com/en-us/windows/configuration/start/policy-settings) (ConfigureStartPins GPO 24H2 + KB5062660, Recommended, AllowPinnedFolder CSP-only)
- [Policy CSP - ADMX StartMenu](https://learn.microsoft.com/en-us/windows/client-management/mdm/policy-csp-admx-startmenu) (ConfigureStartPins editions)
- [Configure the taskbar pinned apps](https://learn.microsoft.com/en-us/windows/configuration/taskbar/pinned-apps) (LayoutModification.xml, PinListPlacement, PinGeneration, refresh behaviour)
- [Policy CSP - Sudo](https://learn.microsoft.com/en-gb/windows/client-management/mdm/policy-csp-sudo) and [Sudo for Windows](https://learn.microsoft.com/en-us/windows/sudo/)
- [Delivery Optimization reference](https://learn.microsoft.com/en-us/windows/deployment/do/waas-delivery-optimization-reference) and [Policy CSP - DeliveryOptimization](https://learn.microsoft.com/en-us/windows/client-management/mdm/policy-csp-deliveryoptimization)
- [Neowin: UCPD driver blocks registry hacks for default apps](https://www.neowin.net/news/microsoft-quietly-adds-windows-ucpd-driver-to-block-registry-hacks-for-default-app-switches)
- [Techzine: new Windows driver blocks software that changes the default browser](https://www.techzine.eu/news/applications/118510/new-windows-driver-blocks-software-that-changes-default-web-browser) (UCPD key list incl. TaskbarDa)
- [NTLite forum: Access denied writing the News and Interests (TaskbarDa) value](https://ntlite.com/community/threads/error-5-access-is-denied-when-disabling-set-news-and-interests-taskbar-widget.4852/latest)
- [Binary Ninja: default browser and UCPD](https://binary.ninja/2025/03/25/default-browser-upcd.html)
- [Mozilla: Set Default (UserChoice hash)](https://firefox-source-docs.mozilla.org/widget/windows/shell/set-default.html)
- [Microsoft Tech Community: switching off Focus Assist / Do Not Disturb centrally](https://techcommunity.microsoft.com/discussions/microsoft-intune/how-to-centrally-switch-off-focus-assist--do-not-disturb/4336507) (negative result for DND registry)
- [Tom's Hardware: admins can uninstall Copilot on Pro/Ent/Edu](https://www.tomshardware.com/software/windows/admins-finally-get-the-power-to-uninstall-microsoft-copilot-on-windows-11-pro-enterprise-and-edu-versions-devices-must-meet-specific-conditions-to-allow-the-removal-of-the-ai-app)
- Microsoft docs consulted from memory, not re-fetched in this session: SystemParametersInfo (SPI constants), Maximum Path Length Limitation (LongPathsEnabled), Enable your device for development, OpenSSH Server configuration (DefaultShell, administrators_authorized_keys ACL), about_Execution_Policies, NetSecurity and DISM PowerShell modules. Re-check the exact constants before implementing.
