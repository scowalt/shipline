# Every package ScoBot finds in email or Smart Package Room notices reaches Shipline

## Proof
`proof` reads ScoBot's database on beegent (`/home/ScoBot/ScoBot/knowledge.db`, read-only) and fails when any row in `package_tracking` or `smart_package_room_shipline` has `shipline_status = 'unsupported'`. ScoBot sets that status only when Shipline has no carrier for the package, so no such rows means every package found was sent to Shipline or is still waiting to be sent. It also fails when the database is missing, unreadable, empty, or lacks either table, so a moved or broken database cannot pass silently.

## Allowed
- Add the missing carrier to Shipline the way GOFO was added in #40 and #42: the relay reads the carrier's public tracking page or the public endpoint behind it, and the Worker, app, fixtures and docs gain the carrier. Follow AGENTS.md, which rules out official carrier APIs and developer accounts.
- Open the PR and merge it once CI is green, then wait for the deploy workflow to finish.
- Reinstall the relay with `relay/install`.
- Edit ScoBot's `/home/ScoBot/ScoBot/package_tracking.py` to map the carrier in `SHIPLINE_CARRIERS` or `_detect_shipline_carrier`, and update `test_package_tracking.py`, keeping its tests passing (`.venv/bin/pytest`). Back up both files first.
- Set the affected rows' `shipline_status` from `unsupported` to `pending`, and push them with ScoBot's `push_shipline` or `push_smart_package_room_shipline`.
- Check through the Shipline API that each package appears with the carrier's events.

## Ask first
- Changing `proof` or this file.
- A carrier with no public tracking page or public endpoint that plain HTTP or the relay's browser can read.
- Marking a row as anything other than `pending`, or deleting rows, to make the check pass.
- Deleting or editing shipments already in Shipline, beyond re-adding one the repair itself created.
- Any change to other ScoBot files or other tables.
