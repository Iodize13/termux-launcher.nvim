# Rejected: tailscaled inside Termux

Decided on 2026-11-28 not to use it.

## Problem

Banking apps on the phone refuse to run while any VPN is up. The Tailscale Android app is a
VPN, so the user turns it off to bank, and while it is off the desktop cannot ssh into the
phone. See "Reaching the phone" in `CLAUDE.md`.

## Option considered

Run `tailscaled` in Termux instead of the Tailscale app. Without root, Termux cannot create a
TUN device, so tailscaled runs in userspace mode as an ordinary process. Android then sees no
VPN:

```sh
tailscaled --tun=userspace-networking --socks5-server=localhost:1055 &
tailscale up
```

What that mode gives and what it costs:

- Inbound works. The desktop could still run `phone` to reach sshd on port 8022, and
  banking apps keep working.
- Other apps on the phone do not see the tailnet. An app reaches it only through the SOCKS5
  proxy on port 1055, and only if the app has a proxy setting.
- An app without a proxy setting, such as PassPony syncing its git remote or a browser
  opening T3 Code on the desktop, needs a local forward in Termux, with the app pointed at
  `127.0.0.1`:
  ```sh
  socat TCP-LISTEN:2222,bind=127.0.0.1,fork,reuseaddr \
    SOCKS5:127.0.0.1:<100.x>:22,socksport=1055 &
  ```
  The `SOCKS5` address needs socat 1.8 or later. Each remote service needs its own forward.
- MagicDNS does not work for other apps, so they must use `100.x` addresses.
- Android stops the process in the background unless `termux-wake-lock` is on, and someone
  has to restart tailscaled and every forward after a reboot or kill.
- The phone joins the tailnet as a second node, separate from the Tailscale app.

## Decision

Not used. The user does not know it well enough to keep tailscaled and the forwards running.
Do not suggest it again unless the user brings it up. The Tailscale app stays, with app-based
split tunneling that leaves the banking apps out. See "Reaching the phone" in `CLAUDE.md`.
