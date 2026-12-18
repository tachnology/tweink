---
name: Bug or Hardware Compatibility Report
about: Report a bug or share diagnostics for an E-Ink monitor or USB-C touch controller
title: ""
labels: ""
---

## Environment
- **macOS version:** (e.g., macOS 15.3 / Sequoia)
- **Mac hardware:** (Apple Silicon / Intel)
- **Monitor & touch controller:** (e.g., DASUNG Paperlike 103, Boox Mira, Bigme B13, Modos, Waveshare)
- **Install method:** (e.g., `Tweink-1.2.0-universal.dmg` from Releases / built from source)
- **Connection:** (full-featured USB-C cable directly to Mac? Which monitor USB-C port?)

## Description
What happened vs. what you expected?

## Diagnostics (Redacted)
Please paste the output of one of the commands below (redacted support bundles automatically scrub macOS usernames, serial numbers, emails, ports, and private IPs):

```bash
/Applications/Tweink.app/Contents/MacOS/DasungTouch --inspect
# or export a full redacted JSON diagnostic bundle:
/Applications/Tweink.app/Contents/MacOS/DasungTouch --export-support-bundle
```
