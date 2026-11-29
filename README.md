# careerpilot-launcher

Launcher for my personal, non-commercial CareerPilot deployment on Oracle Cloud **Always Free** (UAE East / Dubai).

Oracle's free Ampere A1 hosts are often full. The workflow in `.github/workflows/` checks every 2 minutes (each run watches for ~5.5 hours, then starts the next one) and, as soon as a free A1 host opens, it:

1. launches one `VM.Standard.A1.Flex` VM (1 OCPU, 6 GB, Ubuntu 24.04 ARM). It refuses to go past Always Free limits.
2. deploys the app with Docker Compose. The app is built from a separate private repository.
3. sets up HTTPS (Caddy + Let's Encrypt), sign-in, persistent data, and nightly backups (on the VM and in Oracle Object Storage).
4. checks HTTPS, sign-in, that a test record survives an app restart, and the backup. Then it switches itself off.

Account IDs, IP addresses and the app URL are masked in the public logs.

CareerPilot is based on [JobOps](https://github.com/DaKheera47/job-ops) (AGPL-3.0 with the Commons Clause). The app's original LICENSE and attribution ship unchanged with every deployment. This repository only contains deployment scripts.
