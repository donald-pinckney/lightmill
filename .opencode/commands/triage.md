---
description: List issues waiting for triage with recommendations
---

Follow the triage rules in `CLAUDE.md`. Run `python3 ../lightmill-cloud/tools/triage.py` from the repository root (with `--waiting` if the user asks for what needs triage only). Present each waiting issue with a recommended area, priority, and whether it belongs in the next release, with a one-line reason. Do not apply labels or milestones until the maintainer decides; then apply what they decide with `gh-bot issue edit`.
