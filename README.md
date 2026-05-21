# Adobe Analytics MCP Server

An MCP (Model Context Protocol) server that exposes the [adobeanalyticsr](https://benrwoodard.github.io/adobeanalyticsr/) R package as MCP tools, built on top of [mcpr](https://mcpr.opifex.org/). Lets Claude Code (or any MCP client) drive Adobe Analytics 2.0 — pull freeform reports, list dimensions/metrics/segments, build segments and calculated metrics, and inspect Workspace projects.

Sibling project to [cjar_mcpr](https://github.com/benrwoodard/cjar_mcpr) (Customer Journey Analytics).

## Prerequisites

- **R** ≥ 4.1 on PATH (`Rscript` must be runnable from the shell Claude Code uses).
- **Adobe Analytics OAuth Server-to-Server credentials** as a JSON file. Adobe's older JWT flow was deprecated 2025-06-30; use S2S.
- **Claude Code** CLI installed.

## Install dependencies

```r
install.packages(c("pak", "jsonlite"))
pak::pkg_install("adobeanalyticsr")
pak::pkg_install("devOpifex/mcpr")
```

`adobeanalyticsr` is on CRAN. `mcpr` ships only from GitHub. `pak` resolves transitive deps (httr, httr2, jsonlite, dplyr, glue, lubridate, vctrs, openssl, R6, …).

### Windows without Rtools

`pak` insists on `pkgbuild::check_build_tools` even for pure-R installs, so the GitHub install of `mcpr` will fail with *"Could not find tools necessary to compile a package"* unless Rtools is present. Easiest workaround if you don't want Rtools:

```powershell
# Install the one compiled dep from a CRAN binary first
Rscript -e "install.packages('yyjsonr', repos='https://cloud.r-project.org', type='binary')"

# Then install mcpr directly from a source zip (no pkgbuild check)
$tmp = "$env:TEMP\mcpr_install"
Remove-Item -Recurse -Force $tmp -ErrorAction Ignore
New-Item -ItemType Directory -Path $tmp | Out-Null
Invoke-WebRequest "https://github.com/devOpifex/mcpr/archive/refs/heads/master.zip" -OutFile "$tmp\mcpr.zip" -UseBasicParsing
Expand-Archive "$tmp\mcpr.zip" -DestinationPath $tmp -Force
$src = (Get-ChildItem $tmp -Directory | Where-Object Name -like 'mcpr-*').FullName
$rexe = Join-Path (Split-Path (Get-Command Rscript).Source) 'R.exe'
& $rexe CMD INSTALL --no-multiarch --no-test-load $src
```

## Configure Adobe Analytics credentials

1. In Adobe Developer Console, create a project with **Adobe Analytics API** added, using **OAuth Server-to-Server** credentials.
2. Download the credentials JSON. The file must contain `CLIENT_ID`, `CLIENT_SECRETS`, `ORG_ID`, `SCOPES`.
3. Point env vars at it:

   ```powershell
   # PowerShell, persistent for the current user
   [Environment]::SetEnvironmentVariable('AW_AUTH_FILE', 'C:\path\to\aa_credentials.json', 'User')
   [Environment]::SetEnvironmentVariable('AW_COMPANY_ID', 'yourcompanyid', 'User')
   ```

   Optionally also set a default report suite so dimension/metric/freeform tools don't need it spelled out every call:

   ```powershell
   [Environment]::SetEnvironmentVariable('AW_REPORTSUITE_ID', 'mycompanyprod', 'User')
   ```

   Restart your terminal so new env vars are visible to child processes.

`AW_AUTH_TYPE` defaults to `s2s`. Set it to `oauth` only if you're using the legacy browser-based flow.

## Register the server with Claude Code

From any directory:

```bash
claude mcp add aa -- Rscript "C:/Users/ben.woodard/OneDrive - Accenture/Documents/adobeanalyticsr-mcpr/aa_mcp_server.R"
```

(Use forward slashes or escape backslashes in the path.)

Verify:

```bash
claude mcp list
```

You should see `aa` listed. Inside a Claude Code session, the tools appear as `mcp__aa__aw_get_reportsuites`, `mcp__aa__aw_freeform_table`, etc.

## Tools exposed

Auth / session:
- `aw_auth` — force reauth
- `aw_auth_with`, `aw_auth_path`, `aw_auth_name` — get/set session options

Metadata:
- `aw_get_me` — current user discovery info (good connectivity check)
- `aw_get_reportsuites` — list report suites
- `aw_get_dimensions`, `aw_get_metrics`, `aw_get_calculatedmetrics`
- `aw_get_segments`
- `aw_get_projects`, `aw_get_project_config`
- `aw_get_tags`, `aw_get_users`, `aw_get_usage_logs`
- `aw_get_cm_functions` — calculated metric formula functions

Reporting:
- `aw_freeform_table` — the main reporting tool, equivalent to a Workspace Freeform Table
- `aw_anomaly_report` — anomaly detection over a metric/date range
- `aw_segment_table` — compare metrics across segments
- `aw_workspace_report` — raw Workspace `/reports` request

Segment authoring:
- `seg_verbs` — list available operators
- `seg_rule` — build a single rule
- `seg_con` — combine rules into a container
- `seg_seq` — combine rules into a sequence
- `seg_then` — time-restriction object for sequences
- `seg_build` — assemble a complete segment (optionally POST it)
- `seg_val` — validate a segment JSON body

Calculated metric authoring:
- `cm_formula` — build a formula from a simple operator over metrics
- `cm_function` — wrap a metric in a function (col-sum, mean, etc.)
- `cm_build` — assemble a calculated metric (optionally POST it)
- `cm_val` — validate a calculated metric definition

The segment- and calculated-metric-authoring tools pass nested structures as JSON strings, since they originally compose R lists. Build them up step by step: `seg_rule` → JSON → pass that JSON as a string into `seg_con`'s `rules` arg, etc.

## How responses are shaped

Every tool returns a single text content block containing pretty-printed JSON. Data frames are serialized row-wise. `NA` becomes `null`. Large freeform queries can produce a lot of JSON — cap rows with the `top` argument or paginate via `page`.

## Optional: HTTP transport

The default `stdio` transport is what Claude Code uses when launched via `claude mcp add`. To run as a long-lived loopback HTTP server (e.g. to share one R process across multiple Claude Code sessions):

```powershell
$env:AA_MCP_TRANSPORT = "http"
$env:AA_MCP_PORT = "7576"     # default 7576
$env:AA_MCP_PATH = "/mcp"     # default /mcp
Rscript "C:/path/to/aa_mcp_server.R"
```

Then register as an HTTP server (`claude mcp add --transport http aa http://localhost:7576/mcp`). Loopback only — do not bind to a public interface without adding auth.

## Troubleshooting

- **"AW_AUTH_FILE not set"** in startup log — set the env var (see above) and restart Claude Code so the env propagates.
- **Server starts but every tool returns an auth error** — check the credentials JSON has all four expected fields and the Adobe Analytics API is enabled on the Adobe Console project. Verify `AW_COMPANY_ID` matches the company id in your Adobe org.
- **Tool call hangs** — `aw_freeform_table` with many breakdowns can take minutes. adobeanalyticsr logs estimated runtime to stderr (visible in Claude Code's MCP logs); consider reducing the dimension list or using `top` more aggressively.
- **`Rscript` not found** — check PATH; on Windows the typical install path is `C:\Program Files\R\R-4.4.x\bin\`. Either add it to PATH or use the full path in `claude mcp add`.
- **stdout pollution breaks the protocol** — the server is careful to send all logging through `message()` (stderr). If you fork this and add `print()`/`cat()` calls, route them through `message()` instead or the MCP handshake will fail.
- **Windows stdin gotcha** — the server includes a local `serve_io_persistent` that wraps `mcpr::serve_io`. mcpr's stock implementation calls `readLines("stdin", n = 1)` inside its loop, which on Windows Rscript reopens stdin each iteration and only ever sees the first line. The local wrapper opens `file("stdin")` once and reuses it, restoring the expected multi-request behavior.

## File layout

```
aa_mcp_server.R    # The MCP server (Rscript entry point)
README.md          # This file
```
