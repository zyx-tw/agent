# Chat page

`agent-web` serves a chat page for the owner. On a phone you add it to the Home Screen, and it works like an app: you send messages, answer the agent's questions and permission requests, and get a notification when the agent answers.

## Give it HTTPS

`agent-web` listens on `127.0.0.1:8790` (`web.listen` in the [config file](config.md)). Browsers allow notifications only over HTTPS, so put a proxy in front of it. Pick one:

| Proxy | Command | Who can reach the page |
|---|---|---|
| Tailscale | `tailscale serve --bg 8790` | Your own devices on your tailnet |
| Caddy | `reverse_proxy 127.0.0.1:8790` in the site block of your domain | Anyone who has the address |
| A host domain from your provider | Point the domain at port 8790 and set `web.listen` to `0.0.0.0:8790` | Anyone who has the address |

The page asks for a sign-in either way. Tailscale keeps the page off the internet, so start there when you can.

## Sign in

1. Open an ssh session to the host.
2. Run `agent-web code`. It prints a code such as `K7QM-3XPA`.
3. Open the page on your phone and type the code within 10 minutes.

A code works once. Five wrong tries end it, and you make a new one. The browser stays signed in while you use it, and is signed out after 30 days without opening the page. The cookie is set by the server, so Safari's 7-day limit on storage that scripts write does not end it.

To sign out every browser, run `agent-web sign-out` in an ssh session.

## Add it to the Home Screen

On iPhone, notifications work only for a page on the Home Screen:

1. Open the page in Safari.
2. Tap Share, then Add to Home Screen.
3. Open it from the Home Screen and sign in there. The Home Screen app keeps its own sign-in.
4. Tap Turn on when the page offers notifications, then Allow.

On Android and on a computer, Chrome and Edge show notifications from the page in a tab too.

## What it shows

- Your messages and the agent's answers. Tool calls stay in the terminal.
- A card when the agent waits on you:
  - A question with options: tap one, or pick several and tap Send.
  - A permission request with numbered choices: tap one.
  - A form for a secret: the card asks you to answer on the host. The page never takes a secret.

A notification comes when a turn of the main conversation ends with words for you, and when it starts to wait on a question. The app icon counts the notifications you have not seen; opening the chat clears them.

The page also copes with a phone's network:

- A message waits on the phone until the host has it, also when you close the app, and goes once.
- After the phone sleeps or comes back online, the page reconnects and shows what came meanwhile.
- With no network at all, the app opens to its own "No connection" screen and tries again when the network is back.

## Change its look

The page's colors and font come from one theme file, `theme.json` beside the page. To use your own, copy it, edit it, and name it in `web.theme` in the config file, then restart `agent-web.service`.

```json
{
  "font": "system",
  "colors": {
    "light": { "background": "oklch(0.993 0.001 90)", "foreground": "oklch(0.24 0.012 60)" },
    "dark": { "background": "oklch(0.2 0.004 60)", "foreground": "oklch(0.93 0.004 90)" }
  }
}
```

- `font` is `system` (the phone's own face) or `maple-mono`. The page loads Maple Mono from ui.zyx.tw, so it needs that site to open.
- `colors.light` and `colors.dark` take `background`, `foreground`, `primary`, `primary-foreground`, `muted`, `muted-foreground`, `destructive`, `border`, `input` and `ring`, each a CSS color. A color left out keeps the page's own.
- Without `dark`, the page stays light under a dark phone setting.
- The agent's name on the page and on the Home Screen comes from `name` in the config file.

The page shows its words in Traditional Chinese or English, by the phone's language.

The page's components come from the [ui.zyx.tw](https://ui.zyx.tw) kit. The page keeps its own copy (`kit.js` and `kit.css`), so the Home Screen app opens without a network; `scripts/kit.sh` refreshes it.

## How it keeps the owner apart

The daemon takes a message as the owner's only from your ssh session or from this page. The page earns that trust in 3 steps:

1. Only an ssh session makes a sign-in code. `agent-web code` asks the running page over its own socket, and the page checks that the caller descends from your ssh session. A tab's programs descend from the daemon, so they get no code.
2. The code lives in the page's memory only, and the page keeps only a hash of each browser's token.
3. The daemon checks that the caller is the `agent-web` binary beside its own, run by `agent-web.service`. A copy that a tab starts runs outside that service, so the daemon takes its messages as a program's, not the owner's.

A tab runs as your user today, so it could still change your files or your services. Separate users for tabs come with the safety defaults.

Every change through the page also needs the page's own origin: the server refuses a request whose `Origin` names another site. The session cookie is `HttpOnly`, `Secure` and `SameSite=Strict`.

Web Push messages are encrypted for your browser (RFC 8291). The push service carries them but cannot read them. The host signs each push with its own key (RFC 8292), kept in `paths.state/web/push-key`.

## Files

| Path | Holds |
|---|---|
| `~/.local/bin/agent-web` | The server |
| `~/.local/share/agent/web/` | The page, its icons, its service worker, its copy of the kit and its theme |
| `paths.state/web/state.json` | Token hashes of signed-in browsers, push subscriptions |
| `paths.state/web/push-key` | The host's push key |
| `$XDG_RUNTIME_DIR/agent-web.sock` | The socket `agent-web code` asks |

Every file is readable by your user only.
