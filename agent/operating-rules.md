# Mac Cleanup Agent rules

Read safety policy before acting. Use only bundled scripts and explicit approvals.

The scheduler invokes `scripts/weekly-run.sh`; interactive review uses
`scripts/clean-selected.sh --preview IDS` and requires the user to approve each
ID before execution. Never enable `dangerously-skip-permissions`,
`danger-full-access`, or unattended destructive model actions.
