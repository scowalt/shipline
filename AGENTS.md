# Agent instructions

Read [README.md](README.md) and [docs/PLAN.md](docs/PLAN.md) first.

- Source is comment-free. Put intent in names, types and tests, and prose in
  Markdown. Read `.comment-policy/README.md` before touching lint directives.
- Run `mise run setup` once per checkout so gitleaks and the comment check run
  before every commit. Never bypass them.
- Carrier API keys, Amazon cookies and APNs keys never enter this public
  repository. Secrets live in Infisical project `shipline`.
- Model shipment state as discriminated unions. Carrier status strings stay
  inside the carrier adapter that reads them.
- Use no third-party Swift packages. The Worker follows the workspace
  dependency standard: Fable, FSharp.Core and the pinned test packages only.
