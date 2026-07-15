# Safety policy

The weekly engine may apply only categories explicitly enabled in `config/cleanup-policy.conf`; Trash deletion is permanent and onboarding offers 7 days, 14 days (recommended), or disabled. Review candidates (Downloads, installers, caches, device backups) require an explicit yes/no approval after showing stable ID, canonical path, bytes, age, consequence, and confidence. Revalidate immediately before execution.

Never inspect or delete Documents, Desktop, source repositories, cloud-sync roots, credentials, browser profiles, cookies, saved sessions, keychains, system files, another user's data, arbitrary model-selected paths, symlinks, or cross-filesystem targets. Never use `sudo`, `rm -rf`, `docker system prune`, `danger-full-access`, `dangerously-skip-permissions`, `--yolo`, or equivalent bypass.
