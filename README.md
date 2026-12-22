# Job-search runs workspace (Phase 0)

This folder is the **template for the runs workspace**: the folder the scheduled job search works in. The search reads `PROMPT.md`, finds and checks vacancies, and writes one JSON file per day to `runs/`. The Recruiter app imports those files.

The workspace can be delivered to the app in two ways. The app's setting `recruiter.phase0.mode` (environment variable `PHASE0_MODE`) chooses between them:

| Mode | Who runs the search | How files reach the app | Use |
|---|---|---|---|
| `local-folder` **(default)** | Claude Code on this machine, started daily by Windows Task Scheduler | The workspace is a local folder, mounted read-only into the app's container | Development and testing; works on any Claude plan that includes Claude Code |
| `git-repo` | A Claude cloud scheduled task | The workspace is a private GitHub repo; the app clones and pulls it | Later, once the Claude GitHub app is available on your plan |

The workspace layout, `PROMPT.md`, the file format and the app's importer are the same in both modes. Switching mode changes only where the files come from.

This setup exists only for Phase 0. It is retired once the app has its own search (Phase 1).

## Contents

| Path | Source |
|---|---|
| `PROMPT.md` | This folder. The search instructions (`scheduled-search@v3`). |
| `tools/runs.py` | This folder. Builds the tracking register and validates run files. |
| `tools/run-scheduled.ps1` | This folder. Starts a local run (local-folder mode). |
| `schema/vacancy-run.v1.json` | **Copy** of `contracts/vacancy-run.v1.json` |
| `examples/vacancy-run.v1.example.json` | **Copy** of `contracts/examples/vacancy-run.v1.example.json` |
| `runs/YYYY/run-YYYY-MM-DD.json` | Written by the search. Never edited or moved afterwards. |
| `logs/`, `.venv/` | Local-folder mode only: run logs and the Python environment. Not committed. |

`setup-local.ps1` in this folder is not copied: you run it from the project to create or refresh a local workspace.

The schema's master copy lives in the project's `contracts/` folder. When it changes, refresh the workspace (local: re-run `setup-local.ps1`; git: copy it in and commit).

## Setup: local-folder mode (default)

Requirements on this machine:
- Claude Code (`claude`), signed in. For unattended daily runs, a normal sign-in can expire: run `claude setup-token` once to create a long-lived token for scheduled jobs. If a run fails with a sign-in error, the log in `logs\` says so.
- Python 3.8 or later on PATH
- Windows PowerShell 5.1 or PowerShell 7

1. **Create the workspace** from the Recruiter project root. Pick a folder **outside** the project, because Claude Code reads every `CLAUDE.md` from its working folder upwards, and the project's developer instructions must not reach the search:
   ```powershell
   .\runs-repo\setup-local.ps1 -Workspace "$env:USERPROFILE\recruiter-runs"
   ```
2. **Try it without searching.** A dry run creates `.venv`, installs the validator and shows the exact Claude command:
   ```powershell
   & "$env:USERPROFILE\recruiter-runs\tools\run-scheduled.ps1" -DryRun
   ```
3. **Do a first real run by hand**, and read the log in `logs\` and the file it wrote in `runs\`:
   ```powershell
   & "$env:USERPROFILE\recruiter-runs\tools\run-scheduled.ps1"
   ```
   Claude runs headless with a fixed list of allowed tools: read and write files in the workspace, web search and fetch, and `date`, `python`, `pip`, `mkdir` and `git` commands. Anything else is refused without asking.
4. **Schedule it daily**:
   ```powershell
   .\runs-repo\setup-local.ps1 -Workspace "$env:USERPROFILE\recruiter-runs" -RegisterTask -At 06:00
   ```
   The task runs only while you are logged on, because Claude Code uses your sign-in. If the PC was off or asleep at the set time, it starts as soon as possible afterwards.
5. **Point the app at it.** In the project's `.env`:
   ```
   PHASE0_MODE=local-folder
   RUNS_WORKSPACE_HOST_PATH=C:/Users/<you>/recruiter-runs
   ```
   Docker Compose mounts that folder read-only at `/data/runs-workspace`. The app looks for new files at startup and every 15 minutes.

To update the prompt, tools or schema later, edit them in the project and re-run step 1. It refreshes those files and never touches `runs\` or `logs\`.

## Setup: git-repo mode

Use this once the Claude GitHub app is available on your Claude plan.

1. **Create a private GitHub repository**, for example `job-search-runs`, with `main` as the default branch.
2. **Fill it from the workspace layout.** The quickest way is to run `setup-local.ps1` into an empty folder, then `git init` there, set `origin` to the new repository, commit and push. To carry over the runs you already have, copy your local workspace's `runs\` folder in as well; the register then continues where it left off. `logs/` and `.venv/` are excluded by `.gitignore`.
3. **Give Claude write access**: install the Claude GitHub app on this repository only.
4. **Create the scheduled task** (`/schedule` in Claude Code, or the scheduled tasks page on claude.ai):
   - **Repository:** this repository.
   - **Schedule:** daily, for example 06:00 Europe/Amsterdam.
   - **Prompt:**
     ```
     You are running in the job-search-runs repository. Read PROMPT.md and follow every step in it exactly.
     ```
5. **Give the app read access**: create a fine-grained GitHub token with **read-only Contents** permission on this repository only. In the project's `.env`:
   ```
   PHASE0_MODE=git-repo
   PHASE0_GIT_URL=https://github.com/<you>/job-search-runs.git
   PHASE0_GIT_TOKEN=<token>
   ```
6. **Disable the local task** so the two don't both search: `Disable-ScheduledTask -TaskName 'Recruiter daily job search'`.
7. **Do a first run by hand** to check the setup.

`PROMPT.md` tells the two modes apart by checking for an `origin` remote. It pushes only in git-repo mode.

## Checking a run by hand

```
pip install "jsonschema>=4.18"
python tools/runs.py register --today 2026-12-21
python tools/runs.py validate runs/2026/run-2026-12-21.json
```

In a local workspace, use `.venv\Scripts\python.exe` instead of `python`.

## Changing the search

- **Wording, rules or criteria:** edit `PROMPT.md` and increase the version (`scheduled-search@v3`) in both places it appears in that file. The app stores the version with every assessment, so results from different prompt versions can be compared.
- **The candidate profile or search criteria:** these are in `PROMPT.md`, section "Reference". The run's `search_profile` value must match a search profile name in the app.
