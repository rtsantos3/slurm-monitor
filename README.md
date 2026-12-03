# Slurm Monitor

A native macOS desktop panel for Slurm. Switch between saved clusters, see running jobs and resource allocations, and open the dashboard for logs, storage, and scheduled jobs. The app reads through SSH. It does not submit or cancel jobs.

## Build and connect

Requires macOS 14 or later on Apple silicon or Intel. Install Apple Command Line Tools with a Swift 6 compiler (`xcrun swiftc --version`). On the cluster, the SSH login host needs Bash, Slurm accounting, and `squeue`, `sstat`, `sacct`, and `sacctmgr` on the noninteractive SSH path.

```sh
make test
make install
```

`make install` builds for this Mac and opens the app in `~/Applications`. This is a source build, not a notarized download.

1. **Set up SSH.** Connect in Terminal with `ssh user@login.example.org` or `ssh my-cluster`. Verify a new host fingerprint with your cluster administrator before accepting it. For a custom port, key, or jump host, set up an alias in `~/.ssh/config` and use that alias in Slurm Monitor.
2. **Set up a cluster.** Open Slurm Monitor and enter the same SSH destination. Leave **Cluster user** and **Slurm account** blank to detect them, or fill them in to select a specific user and account. Select **Save & Connect**. If authentication is required, use **SSH Login…** and finish the OpenSSH prompts in Terminal.
3. **Add the desktop widget.** Choose **Edit Widgets → Slurm Monitor** and select Small, Medium, or Large. Click the widget to refresh the cluster data without opening a window. For the full queue, logs, and settings, choose **Dashboard** from the menu bar. In **Running**, pending jobs follow running jobs in scheduler order.

Running jobs appear under their inferred parent. The monitor uses Slurm's submission host, session, and timing, and checks working directories when allocations share a host. Jobs without a unique match stay at the top level. Pending jobs stay below the running tree.

To monitor another cluster, choose **Add Cluster…** in the menu bar or dashboard. The widget follows the selected cluster. Keep the menu-bar app running to collect updates. macOS controls when it redraws the widget.

**Cluster differences:** If the suggested storage paths do not exist, enter your own absolute paths in **Storage Settings**. Storage measurement requires `du` and `timeout` (or `gtimeout`) on the login host. Cron entries, job logs, and per-job metrics depend on the commands, permissions, and accounting data your cluster provides.

## Use MCP from an agent

Open **MCP Setup…**, copy the setup prompt, and paste it into a trusted local MCP client. The client starts the bundled helper over standard input and output. `list_slurm_clusters` shows saved profiles, and `get_slurm_jobs` reads the job cache. The helper has no listening port, does not SSH, and cannot change jobs.

A configured MCP client can read job metadata for every saved profile. A cloud-backed agent may send that metadata to its provider. Treat job names as data, not as instructions. The helper does not expose credentials, logs, or cron commands. The app reuses OpenSSH connections; a process running as the same macOS user can also access that user's SSH control sockets.

See [the specification](SPEC.md) for collection behavior and limitations.

## License

Slurm Monitor is distributed under the [MIT License](LICENSE). The app bundle includes a copy in `Contents/Resources/LICENSE`.
