# Windows Task Scheduler management
# Generates an admin PowerShell script for scheduled task registration.
{
  config,
  lib,
  deploy,
  ...
}:
let
  esc = deploy.escapePowerShell;
  tasksCfg = config.windows.tasks;
  hasTasks = tasksCfg != { };
  # All managed tasks live in this Task Scheduler folder so that tasks removed
  # from the configuration can be unregistered without touching anything else.
  taskPath = "\\nix-windows\\";

  psList = xs: "@(" + lib.concatMapStringsSep ", " (x: "'${esc x}'") xs + ")";

  scheduleToTrigger =
    name: sched:
    if sched.type == "daily" then
      "New-ScheduledTaskTrigger -Daily -At '${esc (toString sched.at)}'"
    else if sched.type == "weekly" then
      "New-ScheduledTaskTrigger -Weekly -DaysOfWeek ${psList sched.daysOfWeek} -At '${esc (toString sched.at)}'"
    else if sched.type == "logon" then
      "New-ScheduledTaskTrigger -AtLogOn -User \"$env:USERDOMAIN\$env:USERNAME\""
    else if sched.type == "interval" then
      "New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes ${toString sched.intervalMinutes})"
    else
      builtins.throw "windows.tasks.${name}: unknown schedule type '${sched.type}'";

  # Each task runs in its own script block so the task name never becomes part
  # of a PowerShell variable name (names may contain spaces, dashes, dots...).
  # Register-ScheduledTask -Force replaces an existing task in place, which keeps
  # this idempotent without Set-ScheduledTask (which has no -RunLevel parameter).
  mkTaskCommand =
    name: task:
    let
      escapedName = esc name;
      argsStr = lib.optionalString (task.arguments != null) " -Argument '${esc task.arguments}'";
      workDirStr = lib.optionalString (
        task.workingDirectory != null
      ) " -WorkingDirectory '${esc task.workingDirectory}'";
      principal =
        if task.runAs == "SYSTEM" then
          "New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest"
        else
          "New-ScheduledTaskPrincipal -UserId \"$env:USERDOMAIN\$env:USERNAME\" -LogonType Interactive -RunLevel ${
            if task.elevated then "Highest" else "Limited"
          }";
      descStr = lib.optionalString (task.description != null) " -Description '${esc task.description}'";
    in
    ''
      # Task: ${name}
      & {
        $trigger = ${scheduleToTrigger name task.schedule}
        $action = New-ScheduledTaskAction -Execute '${esc task.executable}'${argsStr}${workDirStr}
        $principal = ${principal}
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable
        $existed = [bool](Get-ScheduledTask -TaskName '${escapedName}' -TaskPath $taskPath -ErrorAction SilentlyContinue)
        Register-ScheduledTask -TaskName '${escapedName}' -TaskPath $taskPath -Trigger $trigger -Action $action -Principal $principal -Settings $settings${descStr} -Force | Out-Null
        ${
          if task.enabled then
            "Enable-ScheduledTask -TaskName '${escapedName}' -TaskPath $taskPath | Out-Null"
          else
            "Disable-ScheduledTask -TaskName '${escapedName}' -TaskPath $taskPath | Out-Null"
        }
        if ($existed) { Write-Host "  Updated task: ${esc name}" } else { Write-Host "  Registered task: ${esc name}" }
      }
    '';

  declaredNames = psList (lib.attrNames tasksCfg);

  script = ''
    $taskPath = '${esc taskPath}'
    ${lib.concatStringsSep "\n" (lib.mapAttrsToList mkTaskCommand tasksCfg)}
    # Remove tasks in the managed folder that are no longer declared
    $declared = ${declaredNames}
    Get-ScheduledTask -TaskPath $taskPath -ErrorAction SilentlyContinue | Where-Object { $declared -notcontains $_.TaskName } | ForEach-Object {
      Unregister-ScheduledTask -TaskName $_.TaskName -TaskPath $taskPath -Confirm:$false
      Write-Host "  Removed stale task: $($_.TaskName)"
    }
  '';

  scheduleSubmodule = lib.types.submodule {
    options = {
      type = lib.mkOption {
        type = lib.types.enum [
          "daily"
          "weekly"
          "logon"
          "interval"
        ];
        description = "Schedule trigger type.";
      };

      at = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "02:30AM";
        description = "Time of day for daily/weekly triggers.";
      };

      daysOfWeek = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [
          "Monday"
          "Wednesday"
          "Friday"
        ];
        description = "Days for weekly triggers.";
      };

      intervalMinutes = lib.mkOption {
        type = lib.types.nullOr lib.types.int;
        default = null;
        example = 30;
        description = "Repetition interval in minutes for interval triggers.";
      };
    };
  };
in
{
  options.windows.tasks = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          executable = lib.mkOption {
            type = lib.types.str;
            description = "Path to the executable to run.";
          };

          arguments = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Command-line arguments for the executable.";
          };

          workingDirectory = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            example = "C:\\Tools";
            description = "Working directory for the executable.";
          };

          schedule = lib.mkOption {
            type = scheduleSubmodule;
            description = "When to run the task.";
          };

          description = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Human-readable description of the task.";
          };

          runAs = lib.mkOption {
            type = lib.types.enum [
              "User"
              "SYSTEM"
            ];
            default = "User";
            description = "Account to run the task as.";
          };

          elevated = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = "Run with highest privileges (admin).";
          };

          enabled = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Whether the task is enabled after registration.";
          };
        };
      }
    );
    default = { };
    description = ''
      Windows scheduled tasks to manage.
      Generates an admin script that must be run from an elevated PowerShell.
    '';
  };

  config.assertions = lib.concatLists (
    lib.mapAttrsToList (name: task: [
      {
        assertion =
          !(builtins.elem task.schedule.type [
            "daily"
            "weekly"
          ])
          || task.schedule.at != null;
        message = "windows.tasks.${name}: schedule.at is required for ${task.schedule.type} triggers";
      }
      {
        assertion = task.schedule.type != "weekly" || task.schedule.daysOfWeek != [ ];
        message = "windows.tasks.${name}: schedule.daysOfWeek is required for weekly triggers";
      }
      {
        assertion = task.schedule.type != "interval" || task.schedule.intervalMinutes != null;
        message = "windows.tasks.${name}: schedule.intervalMinutes is required for interval triggers";
      }
    ]) tasksCfg
  );

  config.windows.adminScripts = lib.mkIf hasTasks {
    tasks = script;
  };
}
