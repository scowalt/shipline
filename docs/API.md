# Worker API

Every `/v1` route needs `Authorization: Bearer $SHIPLINE_API_TOKEN` (Infisical
project `shipline`, `prod`). `/health` is public.

| Route | Body | Answer |
| --- | --- | --- |
| `POST /v1/shipments` | `{"carrier":"ups"\|"fedex"\|"usps","tracking_number":"…","label":"…"?}` | `201` with the shipment. Adding a known number again un-archives it. |
| `GET /v1/shipments` | | `{"shipments":[…]}`, newest first, each with `events` newest first |
| `GET /v1/relay/requests?wait=20` | | `{"requests":[{"id","carrier","tracking_number"}]}`. Waits up to `wait` seconds (max 20) for work and claims it for 10 minutes. |
| `POST /v1/relay/results` | `{"results":[{"id","body"} or {"id","error"}]}` | `{"recorded":n}` |

A shipment's `status` is `unknown` until its first readable page, then the
status of its newest event: `PreTransit`, `InTransit`, `OutForDelivery`,
`Delivered`, `AttemptFailed`, `Exception` or `ReturnedToSender`. An unreadable
page sets `last_error` and keeps the old status.

Event summaries and locations are cleaned when stored: `DELIVERED` reads
`Delivered`, and `NEW YORK, NY, US` reads `New York, NY`.

## Polling

A cron runs every 5 minutes. It queues each shipment whose `next_poll_at` has
passed for the relay, and archives shipments delivered more than 3 days ago.
After each poll, `next_poll_at` moves by the status:

| Status | Next poll |
| --- | --- |
| `PreTransit`, `ReturnedToSender` | 6 h |
| `InTransit`, `AttemptFailed`, `Exception`, `unknown` | 1 h |
| `OutForDelivery` | 10 min |
| `Delivered` | never |

FedEx is never polled more often than every 30 minutes.

## Relay

`relay/relay.ts` runs on beegent as the `shipline-relay` systemd user service.
It long-polls for requests and loads each page with `stealthfox` through
`scripts/record_tracking.py`, one page at a time. Install or update it with
`relay/install`, which also writes `~/.config/shipline/relay.env` from
Infisical. Logs: `journalctl --user -u shipline-relay`.
