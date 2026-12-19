---
id: no-private-name
engine: grep
files: ["**"]
pattern: "[Kk][Ii][Ll][Oo]"
source: backlog issue 47, decision of 2026-12-19
---

This product came out of one person's own agent, which has a private name.
That name, spelled k, i, l, o in any case, must not appear in the product:
not in code, commands, paths, docs, UI text or config. The substring counts
too, so write `KB`, not the unit spelled out. Each owner names their agent in
the config file.

## Bad

A unit, a socket or a tag that carries the private name.

## Good

`agent.service`, `$XDG_RUNTIME_DIR/agent.sock`, and the owner's own `name`
from `config.json`.
