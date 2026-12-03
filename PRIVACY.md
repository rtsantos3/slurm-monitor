# Slurm Monitor privacy policy

Slurm Monitor has no developer-operated service, advertising, analytics, or tracking. You do not need a Slurm Monitor account. The developer does not receive your cluster credentials, job data, or usage history through the app.

**Cluster connections.** When you configure a cluster, the app uses macOS OpenSSH to connect to the SSH destination you specify. Your cluster and any configured jump host receive the connection and authentication information needed to provide that service. Their operators control their own logs and policies. The app reads scheduler data and, when requested, job output or storage usage. It does not submit or cancel jobs.

**On your Mac.** Slurm Monitor saves cluster settings, recent resource readings, and the last scheduler snapshot so the panel and widget can display them between connections. Snapshots can contain account names, job names and IDs, resource usage, paths, and schedule commands. The Mac App Store build shares this cache with its widget and bundled helper in a macOS App Group. The app does not save the answers to SSH authentication prompts. OpenSSH manages host trust and its connections separately. If you grant access to SSH files, the Store app retains a local permission bookmark so you do not need to select them on every launch.

**Optional MCP integration.** Nothing is sent to an AI service by default. If you configure another application to run the bundled MCP helper, that application can read cached job metadata from your saved clusters. A cloud-backed client may send that data to its provider under its own privacy policy. The helper does not expose passwords, private keys, job logs, or cron commands. Remove the helper from the client to stop that integration.

**Retention and deletion.** The app keeps its local data between launches. Removing a cluster removes its cached profile. To stop all collection, quit Slurm Monitor and disable Launch at Login if enabled. To remove all Store data, quit the app and its MCP clients, then remove only Slurm Monitor's app containers and shared group container from your Mac. Removing the app alone may leave settings behind. This does not delete anything from your cluster or from clients with which you previously shared data.

**Support.** Contact the maintainers through the [Slurm Monitor support tracker](https://github.com/rtsantos3/slurm-monitor/issues). Issues are public. Do not post credentials, private host names, or unredacted job logs.
