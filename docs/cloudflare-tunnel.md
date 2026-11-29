# Rejected: Cloudflare Tunnel to the phone

Decided on 2026-11-29 not to use it.

## Problem

Banking apps on the phone refuse to run while any VPN is up. The Tailscale Android app is a
VPN, so the user turned it off to bank, and while it was off the desktop could not ssh into
the phone.

## Option considered

Reach sshd through a Cloudflare Tunnel. cloudflared runs in Termux as an ordinary process,
not a VPN, so banking keeps working:

```
desktop ssh -> cloudflared access (ProxyCommand) -> Cloudflare -> cloudflared on the phone -> sshd :8022
```

The steps it needed, with `<host>` for the hostname:

1. On the phone, in the `claude` tmux session: `cloudflared tunnel login`, then
   `cloudflared tunnel create phone`, `cloudflared tunnel route dns phone <host>`, and keep
   `termux-wake-lock; cloudflared tunnel run --url ssh://localhost:8022 phone` running.
   Without the wake lock, Android stops it when the screen goes off.
2. On the desktop, add to `~/.ssh/config`:
   ```
   Host phone
     HostName <host>
     User <user>
     ProxyCommand cloudflared access ssh --hostname %h
   ```
3. Add a Cloudflare Access application for `<host>` that allows only the user's account.
   Without it, anyone who knows the hostname reaches sshd.

Only two steps got done. `cloudflared` 2026.11.2 is installed in Termux, and sshd no
longer accepts passwords. `cloudflared tunnel login` on the phone ended with `Failed to fetch resource`
and wrote no `~/.cloudflared/cert.pem`. A named tunnel also needs a domain on Cloudflare,
and the user never picked one.

## Decision

Not used. The Tailscale Android app has app-based split tunneling. Leaving the banking apps
out of it lets them run with Tailscale on, so `phone` keeps working and no tunnel is needed.
See "Reaching the phone" in `CLAUDE.md`.

sshd still accepts keys only. Key login from the desktop works, so there is no reason to
turn passwords back on.
