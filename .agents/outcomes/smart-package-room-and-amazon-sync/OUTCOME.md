# Every Smart Package Room notice and Amazon order in ScoBot reaches Shipline without sync errors, room-number overwrites, or duplicate Amazon order placeholders

## Proof
`proof` reads ScoBot's database (`/home/ScoBot/ScoBot/knowledge.db`, read-only) and the live Shipline API (`https://shipline.scowalt.com/v1/shipments`, read-only with `SHIPLINE_API_TOKEN` from `/home/ScoBot/.config/scobot/integrations.env`). It fails closed (exit 2) when the database, tables, secrets, or Shipline response is missing, unreadable, unparseable, or empty. It fails (exit 1) when any of these conditions breaks:

- Any row in `smart_package_room_shipline` or `amazon_shipline` has `shipline_status` set to `rejected` or another unexpected value, has a non-empty `shipline_error`, or has been stuck `pending` for more than 90 minutes. Rows marked `unsupported` are excluded because `.agents/outcomes/email-carriers-tracked` owns unsupported carriers.
- Any Smart Package Room delivery email (`do-not-reply@smartpackageroom.com`, subject matching `have been delivered`) indexed in `email_index` within the last 7 days and older than 90 minutes is missing from `smart_package_room_shipline`.
- Any active Shipline shipment is a `carrier = 'amazon'` order-number placeholder (`NNN-NNNNNNN-NNNNNNN`) whose order number already appears in `order_id` or `order_ids` of a shipment with a real tracking number.
- Any Shipline shipment has `pickup.room` overwritten to the generic `"Package Room"` when `smart_package_room_shipline` recorded a specific room name (such as `"Package Room 3"`) for that tracking number.

## Allowed
- Edit Shipline Worker code, tests, and docs under `worker/` and `docs/` to fix order-entry absorption, pickup handling, or cron behavior.
- Open a PR in `scowalt/shipline`, merge it once CI is green, and wait for the Cloudflare Worker deploy workflow to finish and pass `/health`.
- Edit ScoBot's `/home/ScoBot/ScoBot/package_tracking.py` and `/home/ScoBot/ScoBot/test_package_tracking.py` (backing up both files first) and keep `/home/ScoBot/ScoBot/.venv/bin/pytest /home/ScoBot/ScoBot/test_package_tracking.py` passing.
- Repair duplicate, mispaired, or room-overwritten live Shipline rows through the Shipline API, and reset failed/stuck `smart_package_room_shipline` or `amazon_shipline` rows to `pending` so ScoBot re-pushes them.
- Verify through the live Shipline API and by re-running `proof` that the outcome holds again.

## Ask first
- Changing `proof` or this file.
- Deleting or modifying archived Shipline shipments other than restoring a room name overwritten by a reminder email.
- Changing other ScoBot files, cron jobs, or unrelated tables in `knowledge.db`.
- Any change to Shipline iOS or macOS app code (`Core/`, `Sources/`, `Mac/`).
