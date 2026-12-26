# Setup

## What you need
- A Windows PC with [Bun](https://bun.sh).
- An iPhone (iOS 17 or later).
- To build the app: a Mac with Xcode, or [xtool](https://github.com/xtool-org/xtool) on Linux / WSL. A free Apple account works, but the app then expires every 7 days.

## 1. The hub (on the PC)
```bash
cd hub
bun install
bun hub-server.ts
```
Open `http://localhost:18800`. On first run it writes `hub/config.json`: put your websites, links and city there. `hub/ssh-setup.ps1` is optional.

## 2. The phone gateway
```bash
cd channel
bun install
bun server.ts
```
It creates a token and listens on port 18790. `hub/phone-routes.json` lists what the phone may call. On the same Wi-Fi, use your PC's address. From outside, use a private network such as Tailscale, or your own tunnel, and set `VISIONCLAUDE_PUBLIC_URL`.

## 3. The iPhone app
```bash
bash scripts/copy-pages.sh
cd ios
xtool dev        # or open ClaudeVision.xcodeproj in Xcode
```
Set your own team and bundle identifier. The glasses feature uses the Meta Wearables SDK and needs your own Meta app ID and client token in `ClaudeVision/Info.plist`. Then enter your server address and token in the app's settings.

## Optional services
Add them from the app or the hub: Stripe (read-only key), mail (app password), banks through Enable Banking, a Jellyfin server for your own films.
