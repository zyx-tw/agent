# agent

Read [README.md](README.md) first.

## Rules

- The product name is `agent`. The owner names each agent in the config file, so no other agent name goes in the code.
- The alint rules in `.alint/rules/` ban one private name in every line and file name. Do not weaken them. Write `KB` for the unit.
- Never collect, store or forward Claude credentials. Sign-in goes through the official `claude` login only.
- One host has one owner and one Claude account. Do not add account switching.
- A config change goes in `schema/`, `docs/config.md` and `examples/` in the same pull request. Add a file to `test/invalid/` for each new rule the schema enforces.
- Documents use active voice and the README rules of [zyx1121/.github](https://github.com/zyx1121/.github).

## Verify

```sh
scripts/check-config.sh
scripts/check-alint-rules.sh
```

Both need `pipx` or Node 22 and print `ok` lines. CI runs both on every pull request and on main.
