<#
.SYNOPSIS
    Creates or updates the local runs workspace (Phase 0, local-folder mode).

.DESCRIPTION
    Copies PROMPT.md, README.md, tools\, the vacancy-run.v1 schema and the example
    from the Recruiter project into the workspace. Run it again after changing any
    of them: it refreshes those files and never touches runs\ or logs\.

    With -RegisterTask it also creates a daily Windows Task Scheduler task that
    runs tools\run-scheduled.ps1. The task runs only while you are logged on (Claude
    Code needs your login) and starts as soon as possible after a missed time.

.PARAMETER Workspace
    Target folder. Must be outside the Recruiter project folder: Claude Code loads
    every CLAUDE.md from its working folder upwards, and the project's developer
    instructions must not leak into the scheduled search.

.PARAMETER RegisterTask
    Also register (or replace) the daily scheduled task.

.PARAMETER At
    Daily start time for the task, local time. Default 06:00.

.EXAMPLE
    .\runs-repo\setup-local.ps1 -Workspace "$env:USERPROFILE\recruiter-runs"
    .\runs-repo\setup-local.ps1 -Workspace "$env:USERPROFILE\recruiter-runs" -RegisterTask -At 06:30
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string]$Workspace,
    [switch]$RegisterTask,
    [string]$At = '06:00',
    [string]$TaskName = 'Recruiter daily job search'
)

$ErrorActionPreference = 'Stop'
$project = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$target = [IO.Path]::GetFullPath($Workspace)

# Refuse a workspace inside the project (CLAUDE.md would be inherited).
$projectPrefix = $project.TrimEnd('\') + '\'
if ($target.TrimEnd('\') -eq $project.TrimEnd('\') -or $target.StartsWith($projectPrefix, [StringComparison]::OrdinalIgnoreCase)) {
    throw "Choose a workspace outside the project folder ($project)."
}

$files = @(
    @{ From = 'runs-repo\PROMPT.md';                                         To = 'PROMPT.md' },
    @{ From = 'runs-repo\README.md';                                         To = 'README.md' },
    @{ From = 'runs-repo\tools\runs.py';                                     To = 'tools\runs.py' },
    @{ From = 'runs-repo\tools\run-scheduled.ps1';                           To = 'tools\run-scheduled.ps1' },
    @{ From = 'contracts\vacancy-run.v1.json';                               To = 'schema\vacancy-run.v1.json' },
    @{ From = 'contracts\examples\vacancy-run.v1.example.json';              To = 'examples\vacancy-run.v1.example.json' }
)

foreach ($dir in @('', 'tools', 'schema', 'examples', 'runs', 'logs')) {
    New-Item -ItemType Directory -Force (Join-Path $target $dir) | Out-Null
}
foreach ($f in $files) {
    Copy-Item -Force (Join-Path $project $f.From) (Join-Path $target $f.To)
    Write-Host "copied  $($f.To)"
}

$gitignore = Join-Path $target '.gitignore'
if (-not (Test-Path $gitignore)) {
    Set-Content -Path $gitignore -Encoding ASCII -Value @('logs/', '.venv/', '.run.lock')
    Write-Host 'created .gitignore'
}
$keep = Join-Path $target 'runs\.gitkeep'
if (-not (Test-Path $keep)) { New-Item -ItemType File $keep | Out-Null }

Write-Host "`nWorkspace ready: $target"

if ($RegisterTask) {
    $script = Join-Path $target 'tools\run-scheduled.ps1'
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' `
        -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$script`"" -WorkingDirectory $target
    $trigger = New-ScheduledTaskTrigger -Daily -At $At
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -DontStopIfGoingOnBatteries `
        -AllowStartIfOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 3) -MultipleInstances IgnoreNew
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings `
        -Principal $principal -Description 'Phase 0: Claude Code job search into the local runs workspace.' -Force | Out-Null
    Write-Host "Scheduled task '$TaskName' registered: daily at $At (runs when you are logged on; catches up after a missed start)."
} else {
    Write-Host 'No scheduled task registered. Re-run with -RegisterTask to create one.'
}
