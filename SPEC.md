# Slurm account monitor: specification

## Goal

Build a native macOS Slurm monitor. The desktop widget and full panel share one overview. Click the widget to refresh the selected cluster. The menu-bar app reads the cluster over SSH. It never submits, cancels, or changes jobs or files.

## Start-up

1. On first launch, open Connection Settings. Enter an SSH destination, for example `user@login.example.org`, or select an alias from `~/.ssh/config`.
2. Leave the cluster user blank to use the remote `whoami`. Leave the Slurm account blank to select an account from the association and queue data.
3. Set the refresh interval in minutes. The default is 2.
4. Save the settings locally, alongside the last snapshot.
5. To monitor another host, choose **Add Cluster…** in the dashboard or menu-bar overview. Each cluster keeps its own SSH settings, last snapshot, and refresh schedule.

Connection rules:

- Use macOS OpenSSH with the user's existing config, keys, agent, and ControlMaster socket. If the host has no socket configured, create a private local socket for the monitor.
- Background refresh uses `BatchMode=yes`. If SSH needs a password, host-key confirmation, or MFA, use **SSH Login** to complete the OpenSSH prompt in Terminal. The monitor does not collect credentials or repeat authentication prompts.
- Run all regular remote commands in one SSH call per refresh. Put a timeout on each refresh. Run refreshes outside the UI thread and show the age of the data. Storage uses a separate read.

## Panels

### 1. Account limits and use

- Get the limits from `sacctmgr -n -P show assoc user=<user> format=Account,User,GrpTRES,MaxTRES,GrpJobs,MaxJobs,MaxSubmit`.
- Collect running and pending jobs in one `squeue` query for the monitored user. For the selected account, sum the CPUs and requested memory of running jobs.
- Show one bar for CPUs and one for memory, reserved against the limit. Also show the job count against MaxJobs if it is set.
- Normalize memory units (`512M`, `4G`, `600G`) to GiB.

### 2. Running jobs

- One row per running job, with job ID, name, partition, node, elapsed time, CPUs, and requested memory.
- Actual use: run `sstat -n -P -a -j <ids> -o JobID,MaxRSS,AveCPU` for the running job IDs. Show peak RSS against requested memory as a bar. If `sstat` gives no data for a job, show "n/a". Do not show 0.
- Show Slurm's peak bytes written by one task (`sstat MaxDiskWrite`). The disk bar compares that value with the largest reported value among running jobs. It is not a transfer rate.
- In the overview and Running tab, nest children below their inferred running parent. Slurm reports the submitting host and session, not a parent ID. Consider running allocations on that batch host that started before the first observed submission from the session. If several qualify, use one only when its working directory uniquely contains the session's job directories. Keep unresolved jobs at the top level and retain scheduler order among siblings. Do not change individual job IDs or count a job twice.

### 3. Pending jobs

- List pending jobs from that same queue snapshot, with one row per array task.
- Show the reason (`%r`, for example `Resources`, `Dependency`, `BeginTime`) and the expected start time (`%S`).
- In **Running**, show all running jobs first, followed by **Pending Jobs** in the order returned by `squeue`. Use one vertical list so users can scroll through the whole queue.

### 4. Recent ends and failures

- `sacct -X -n -P -u <user> -S now-24hours -o JobID,JobName%60,State,ExitCode,Start,End,Elapsed,MaxRSS,ReqMem`.
- List FAILED, CANCELLED, TIMEOUT, OUT_OF_MEMORY, and NODE_FAIL in the last 24 hours. Put the newest first.
- Highlight a job that is new since the previous refresh.

### 5. Scheduled (cron) jobs

Detect recurring jobs without a configured list when the login host allows reading `scrontab` or `crontab`.

- Slurm cron: use `scrontab -l`. Parse each non-comment line into a schedule and a command.
- Match each entry to its pending Slurm job with reason `BeginTime`. Use `scontrol show job <id>` to read `Restarts`, `EligibleTime`, and `StdOut`.
- For each matched entry, show the schedule, the next run time, and the last three results from `sacct -D -j <id>`. Flag a failed last run.
- User crontab: if `crontab -l` is unavailable or denied, show “crontab: not available on this host”.

### 6. Storage

- Show the use of the user's work and group directories, for example `/work/<user>` and `/hpc/group/<group>/users/<user>`. Prompt for these paths at first start-up. Offer defaults that exist on the host. Save them in the config.
- Measure storage in the background once per hour. Scan unmeasured directories first and give each directory up to 20 minutes. Keep earlier readings if a directory times out. Show the time of the last successful measurement.
- Show thresholds from the config. The defaults are a warning at 10 TB and a cap at 20 TB.

## Display

- Offer one Slurm Monitor widget in Small, Medium, and Large. The menu-bar app must not open a second window on the desktop at startup.
- Use the same panel design in each size. Where space permits, show resource limits, storage, trends, queue counts, recent failures, scheduled jobs, and individual job cards. Show the snapshot age. A widget click refreshes the cluster; only an explicit dashboard action opens the full panel.
- Select a cluster in the menu bar or dashboard. Register another cluster with **Add Cluster…**. Window settings and widget size do not change which jobs the collector reads.
- The **Current** tab plots CPU, allocated RAM, and changes in Slurm's reported disk-write counters. It keeps up to two hours of samples per cluster. The write trend does not measure filesystem throughput.
- **Account Limits and Use** includes storage. Use **Storage Settings** to enter absolute cluster paths and change the warning and cap, which default to 10 TB and 20 TB.
- The dashboard opens on **Current** and requests a fresh snapshot. **Running** lists running jobs followed by pending jobs. Open **Logs** or click a running job’s log button to read its output. Use **Details → Cluster Options → Failures only** to filter the details.
- Use green below 70% of a resource limit, yellow from 70%, and red from 90% or for failures. Storage uses its configured thresholds.
- Truncate long job names in the middle.

## Implementation constraints

- On macOS 14 or later with Apple Command Line Tools installed, run `make install`. Keep the menu-bar app running to collect data. Add the panel with **Edit Widgets → Slurm Monitor**. macOS controls when the widget redraws.
- Detect the available Slurm and cron commands on the host. Use standard Slurm tools and core utilities. Install nothing on the cluster.
- Parse `-P` (pipe-separated) output. Do not parse column widths.
- Put the cluster-specific values (host, user, paths, thresholds) in the config file, not in the code.
- Tests: parse synthetic `squeue`, `sacct`, `sstat`, `sacctmgr`, and `scrontab` samples. Cover `K`, `M`, `G`, `T`, empty fields, `Unknown` times, and `CANCELLED by <uid>` states.

## Acceptance

1. On first launch, the app offers the SSH aliases and prompts for a destination and optional user. After connecting, it shows all six panels within one refresh interval. Storage completes separately.
2. The account panel shows allocated CPU and memory against the limits reported by Slurm.
3. The cron panel lists entries without site-specific configuration and reports the last run when available.
4. A job that fails during a session appears in panel 4 at the next refresh.
5. If the SSH connection drops, the screen keeps the last data, marks it stale, and reconnects.
6. The tool makes no change on the cluster.

## Local MCP server

Open **MCP Setup…** from the dashboard or menu bar. Click **Copy Setup Prompt** and paste it into your agent. The prompt asks the agent to register the local stdio server if necessary, then check that the tools are available. If your client needs approval or a reload, the agent tells you what to do.

- `list_slurm_clusters`: list saved profiles and snapshot timestamps.
- `get_slurm_jobs`: read cached running, pending, or failed jobs. Select a profile by ID or SSH destination. If you omit the cluster, the tool uses the selected profile.

Keep Slurm Monitor running to refresh the cache. Check `stale` and `updatedAt` before relying on job state. The MCP server does not open network connections, request credentials, or change jobs.
