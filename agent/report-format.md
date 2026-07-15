# Report and review format

For each candidate show **ID**, category and canonical location, size, age, consequence, and confidence. Say that scanning did not delete review items. Ask “Approve ID `<id>`? (yes/no)”. Preview exact IDs with `scripts/clean-selected.sh --preview`, then execute only the confirmed IDs and record outcomes in `memory/cleanup-history.md`. Reject stale, changed, missing, symlinked, or out-of-bound candidates; never claim success after a non-zero status.
