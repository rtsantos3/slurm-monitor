# Slurm Monitor

A native macOS desktop panel for Slurm. Switch between saved clusters, see running jobs and resource allocations, and open the dashboard for logs, storage, and scheduled jobs. The app reads through SSH. It does not submit or cancel jobs.

The [Mac App Store release instructions](Store/RELEASE.md) cover the sandboxed build, Apple signing, listing, and submission. The source build below does not require an Apple Developer account. [Privacy policy](PRIVACY.md).

## Connect with the Mac App Store build

Open the menu-bar icon and choose **Explore Offline Example** to try the panel without an account. For live data, open **Connection Settings**, enter `user@login.example.org`, save, then choose **SSH Login…**. Compare the displayed host-key fingerprint with your cluster administrator’s before trusting it. Authentication happens in the app, not Terminal. Background refreshes never prompt.

For a key, alias, custom port, or jump host, choose a trusted SSH folder in Connection Settings. The Store build reads keys and a simple `config` (`Host`, `HostName`, `User`, `Port`, `ProxyJump`, `IdentityFile`) with your permission. It does not use the system SSH agent, Keychain, `Include`, or `ProxyCommand`. If your usual config requires these, use a separate folder with the supported settings or build the Terminal-based version below. The Store build has its own host trust and job cache.

## Build and connect from source

Requires macOS 14 or later on Apple silicon or Intel. Install Apple Command Line Tools with a Swift 6 compiler (`xcrun swiftc --version`). On the cluster, the SSH login host needs Bash, Slurm accounting, and `squeue`, `sstat`, `sacct`, and `sacctmgr` on the noninteractive SSH path.

```sh
make test
make install
```

`make install` builds for this Mac and opens the app in `~/Applications`. This is a source build, not a notarized download.

1. **Set up SSH.** Connect in Terminal with `ssh user@login.example.org` or `ssh my-cluster`. Verify a new host fingerprint with your cluster administrator before accepting it. For a custom port, key, or jump host, set up an alias in `~/.ssh/config` and use that alias in Slurm Monitor.
2. **Set up a cluster.** Open Slurm Monitor and enter the same SSH destination. Leave **Cluster user** and **Slurm account** blank to detect them, or fill them in to select a specific user and account. Select **Save & Connect**. If authentication is required, use **SSH Login…** and finish the OpenSSH prompts in Terminal.
3. **Add the desktop widget.** Choose **Edit Widgets → Slurm Monitor** and select Small, Medium, Large, or Extra Large. Extra Large gives the dashboard’s two columns more room for job names and resource readings. Click the widget to refresh without opening a window. For the full queue, logs, and settings, choose **Dashboard** from the menu bar. In **Running**, pending jobs follow running jobs in scheduler order.

To monitor another cluster, choose **Add Cluster…** in the menu bar or dashboard. The widget follows the selected cluster. Keep the menu-bar app running to collect updates. macOS controls when it redraws the widget.

**Cluster differences:** If the suggested storage paths do not exist, enter your own absolute paths in **Storage Settings**. Storage measurement requires `du` and `timeout` (or `gtimeout`) on the login host. Cron entries, job logs, and per-job metrics depend on the commands, permissions, and accounting data your cluster provides.

## Use MCP from an agent

Open **MCP Setup…**, copy the setup prompt, and paste it into a trusted local MCP client. The client starts the bundled helper over standard input and output. `list_slurm_clusters` shows saved profiles, and `get_slurm_jobs` reads the job cache. The helper has no listening port, does not SSH, and cannot change jobs.

A configured MCP client can read job metadata for every saved profile. A cloud-backed agent may send that metadata to its provider. Treat job names as data, not as instructions. The helper does not expose credentials, logs, or cron commands. The app reuses OpenSSH connections; a process running as the same macOS user can also access that user's SSH control sockets.

See [the specification](SPEC.md) for collection behavior and limitations.

## License

Slurm Monitor is distributed under the [MIT License](LICENSE). The app bundle includes a copy in `Contents/Resources/LICENSE`.
