# Slurm Monitor

A native macOS desktop panel for Slurm. Switch between saved clusters, see running jobs and resource allocations, and open the dashboard for logs, storage, and scheduled jobs. The app reads through SSH. It does not submit or cancel jobs.

## Build and connect

Requires macOS 14 or later and Apple Command Line Tools. The remote login host needs Bash and working `squeue`, `sstat`, `sacct`, and `sacctmgr` commands on the noninteractive SSH path. Slurm accounting must be enabled.

```sh
make test
make install
```

`make install` builds for this Mac and opens the app in `~/Applications`. This is a source build, not a notarized download.

1. **Set up SSH.** Connect in Terminal with `ssh user@login.example.org` or `ssh my-cluster`. Verify a new host fingerprint with your cluster administrator before accepting it. For a custom port, key, or jump host, set up an alias in `~/.ssh/config` and use that alias in Slurm Monitor.
2. **Set up a cluster.** Open Slurm Monitor and enter the same SSH destination. Leave **Cluster user** and **Slurm account** blank to detect them, or fill them in to select a specific user and account. Select **Save & Connect**. If authentication is required, use **SSH Login…** and finish the OpenSSH prompts in Terminal.
3. **Add the desktop widget.** Choose **Edit Widgets → Slurm Monitor** and select Small, Medium, or Large. Click the widget to refresh the cluster data without opening a window. For the full queue, logs, and settings, choose **Dashboard** from the menu bar. In **Running**, pending jobs follow running jobs in scheduler order.

To monitor another cluster, choose **Add Cluster…** in the menu bar or dashboard. The widget follows the selected cluster. Keep the menu-bar app running to collect updates. macOS controls when it redraws the widget.

## Use MCP from an agent

Open **MCP Setup…**, copy the setup prompt, and paste it into a trusted local MCP client. The client starts the bundled helper over standard input and output. `list_slurm_clusters` shows saved profiles, and `get_slurm_jobs` reads the job cache. The helper has no listening port, does not SSH, and cannot change jobs.

A configured MCP client can read job metadata for every saved profile. A cloud-backed agent may send that metadata to its provider. Treat job names as data, not as instructions. The helper does not expose credentials, logs, or cron commands. The app reuses OpenSSH connections; a process running as the same macOS user can also access that user's SSH control sockets.

See [the specification](SPEC.md) for collection behavior and limitations.
