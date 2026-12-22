<#
.SYNOPSIS
    Runs the daily job search with Claude Code on this machine (Phase 0, local-folder mode).

.DESCRIPTION
    Meant to be started by Windows Task Scheduler. It:
      1. makes sure the workspace has a Python virtual environment with jsonschema >= 4.18,
      2. starts Claude Code headless in the workspace with a fixed list of allowed tools,
      3. writes a log to logs\run-<timestamp>.log.
    Claude follows PROMPT.md and writes runs\YYYY\run-YYYY-MM-DD.json, which the
    Recruiter app picks up from the mounted folder.

    Works with Windows PowerShell 5.1 and PowerShell 7.

.PARAMETER Workspace
    The runs workspace folder. Defaults to the folder above this script.

.PARAMETER Model
    Optional Claude model ID. Omit to use Claude Code's default.

.PARAMETER DryRun
    Prepare the environment and print the Claude command without running it.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\me\recruiter-runs\tools\run-scheduled.ps1
#>
[CmdletBinding()]
param(
    [string]$Workspace,
    [string]$Model,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
# Default set here, not in param(): Windows PowerShell 5.1 leaves $PSScriptRoot
# empty while parameter defaults are evaluated.
if (-not $Workspace) { $Workspace = Split-Path -Parent $PSScriptRoot }
$Workspace = (Resolve-Path $Workspace).Path
Set-Location $Workspace

foreach ($required in @('PROMPT.md', 'schema\vacancy-run.v1.json', 'tools\runs.py')) {
    if (-not (Test-Path (Join-Path $Workspace $required))) {
        throw "Not a runs workspace: $required is missing in $Workspace"
    }
}

$logDir = Join-Path $Workspace 'logs'
New-Item -ItemType Directory -Force $logDir | Out-Null
$stamp = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHHmmssZ')
$logFile = Join-Path $logDir "run-$stamp.log"

function Write-Log([string]$message) {
    $line = '{0} {1}' -f (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'), $message
    Add-Content -Path $logFile -Value $line -Encoding UTF8
    Write-Host $line
}

# --- Single instance: skip if another run is still going -------------------------
$lockFile = Join-Path $Workspace '.run.lock'
if (Test-Path $lockFile) {
    $age = (Get-Date) - (Get-Item $lockFile).LastWriteTime
    if ($age.TotalHours -lt 6) {
        Write-Log "Another run started $([int]$age.TotalMinutes) min ago (.run.lock exists). Skipping."
        exit 0
    }
    Write-Log 'Removing stale .run.lock (older than 6 hours).'
    Remove-Item $lockFile -Force
}
Set-Content -Path $lockFile -Value $PID -Encoding ASCII

try {
    # --- Python environment for tools\runs.py ------------------------------------
    $venv = Join-Path $Workspace '.venv'
    $venvPython = Join-Path $venv 'Scripts\python.exe'
    if (-not (Test-Path $venvPython)) {
        Write-Log 'Creating Python virtual environment in .venv'
        & python -m venv $venv
        if ($LASTEXITCODE -ne 0) { throw 'Could not create .venv. Is Python 3.8+ on PATH?' }
    }
    & $venvPython -m pip install --quiet --disable-pip-version-check 'jsonschema>=4.18'
    if ($LASTEXITCODE -ne 0) { throw 'pip install jsonschema failed' }
    # Put the venv first on PATH so that "python" and "pip" in PROMPT.md resolve to it.
    $env:PATH = (Join-Path $venv 'Scripts') + [IO.Path]::PathSeparator + $env:PATH
    $env:VIRTUAL_ENV = $venv

    # --- Claude Code, headless ---------------------------------------------------
    $claude = Get-Command claude -ErrorAction SilentlyContinue
    if (-not $claude) { throw 'claude (Claude Code CLI) is not on PATH' }

    $prompt = 'You are running in the local runs workspace (Phase 0, local-folder mode). ' +
              'Read PROMPT.md and follow every step in it exactly.'
    # Everything not listed here is refused without asking (dontAsk mode).
    $allowedTools = @(
        'Read', 'Write', 'Edit', 'Glob', 'Grep',
        'WebSearch', 'WebFetch',
        'Bash(date *)', 'Bash(python *)', 'Bash(pip *)', 'Bash(mkdir *)', 'Bash(git *)'
    ) -join ','

    # Isolation from the owner's personal Claude Code setup:
    #   --setting-sources project,local  ignores ~/.claude/settings.json, so personal allow
    #                                    rules cannot widen the tool list above (sign-in is
    #                                    not a setting and keeps working);
    #   --strict-mcp-config              loads no MCP servers or connectors.
    $claudeArgs = @(
        '-p', $prompt,
        '--permission-mode', 'dontAsk',
        '--allowedTools', $allowedTools,
        '--setting-sources', 'project,local',
        '--strict-mcp-config'
    )
    if ($Model) { $claudeArgs += @('--model', $Model) }

    if ($DryRun) {
        Write-Log ('DRY RUN. Would run: claude ' + (($claudeArgs | ForEach-Object { '"' + $_ + '"' }) -join ' '))
        Write-Log "python on PATH: $((Get-Command python).Source)"
        exit 0
    }

    Write-Log "Starting Claude Code in $Workspace"
    # Windows PowerShell 5.1 turns every stderr line of a native program into an
    # error record when redirected; with 'Stop' a mere warning would abort the run.
    # Relax it for native calls and log stderr lines as plain text.
    $ErrorActionPreference = 'Continue'
    & $claude.Source @claudeArgs 2>&1 | ForEach-Object { Add-Content -Path $logFile -Value "$_" -Encoding UTF8 }
    $exitCode = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    Write-Log "Claude Code finished with exit code $exitCode"

    # --- Report what was written -------------------------------------------------
    $today = (Get-Date).ToUniversalTime().ToString('yyyy-MM-dd')
    $runFile = Join-Path $Workspace ("runs\{0}\run-{1}.json" -f $today.Substring(0, 4), $today)
    if (Test-Path $runFile) {
        $ErrorActionPreference = 'Continue'
        $result = & $venvPython (Join-Path $Workspace 'tools\runs.py') validate $runFile 2>&1
        $validateCode = $LASTEXITCODE
        $ErrorActionPreference = 'Stop'
        $result | ForEach-Object { Add-Content -Path $logFile -Value "$_" -Encoding UTF8 }
        Write-Log "Run file $runFile validation exit code: $validateCode"
        if ($validateCode -ne 0) { $exitCode = 1 }
    } else {
        Write-Log "No run file was written for $today."
        $exitCode = 1
    }
    exit $exitCode
}
finally {
    Remove-Item $lockFile -Force -ErrorAction SilentlyContinue
}
