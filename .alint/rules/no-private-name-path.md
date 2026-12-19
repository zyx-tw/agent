---
id: no-private-name-path
engine: path
files: ["**"]
pattern: "[Kk][Ii][Ll][Oo]"
source: backlog issue 47, decision of 2026-12-19
---

The same rule as `no-private-name`, for file and folder names. A file name
must not carry the private name, spelled k, i, l, o in any case.

## Bad

A script or unit file whose name starts with the private name.

## Good

`scripts/agentd`, `systemd/agent.service`
