# Setup

**iPhone only.** There is no Android version.
**You need a Mac to put the app on your iPhone.** Apple's Xcode only runs on macOS; doing it from Windows needs extra third-party tools, which this guide does not cover.

## What you need
- An iPhone with iOS 17 or later (the widgets need iOS 18).
- A Mac with the latest Xcode, and a cable.
- An Apple account. A free one works, but the app then stops opening after 7 days until you install it again.
- A computer at home for the server, with [Bun](https://bun.sh). So far the server has **only been tested on Windows**.

## 1. Download
```bash
git clone https://github.com/Javimoa95/atrio.git
cd atrio
```

## 2. The server (on the computer that stays at home)
Two programs, each in its own terminal window.

```bash
cd hub
bun install
bun hub-server.ts
```
The hub answers on `http://localhost:18800`, on that computer only. On first run it writes `hub/config.json`: put your websites, links and city there.

```bash
cd channel
bun install
bun server.ts
```
This is the gateway the iPhone talks to, on port 18790. It prints a **Channel Token**: you need it in step 4. `hub/phone-routes.json` lists what the phone may ask for.

## 3. The app (on the Mac)
```bash
git clone https://github.com/Javimoa95/atrio.git   # if the server is on another computer
cd atrio
bash scripts/copy-pages.sh
bash scripts/set-id.sh com.yourname.atrio
open ios/Atrio.xcodeproj
```
In Xcode:
1. Select the **Atrio** target → *Signing & Capabilities* → choose your **Team**. Do the same for the widget target.
2. Plug in the iPhone and select it at the top, then press **Run**.
3. The first time, on the iPhone: turn on *Settings → Privacy & Security → Developer Mode*, and trust your certificate under *Settings → General → VPN & Device Management*.

If Xcode says your account cannot use a capability (HealthKit, for example), remove it under *Signing & Capabilities*.

## 4. Link the app to your computer
The screens are in Spanish. On the first screen tap **Introducir dirección y token a mano** (type address and token by hand), enter your computer's address (it looks like `192.168.x.x`) and the Channel Token, then **Guardar y entrar**.

The phone and the computer must be on the same Wi-Fi. To use it away from home, put both on a private network such as [Tailscale](https://tailscale.com). Never open port 18800 to the internet.

## Optional
- **Services:** Stripe (read-only key), mail (app password), banks through Enable Banking, a Jellyfin server for your own films. Add them in the app or the hub.
- **Glasses:** the Meta Ray-Ban feature needs [Claude Code](https://claude.com/claude-code), your own Meta app ID and client token in `ios/Atrio/Info.plist`, and `claude --dangerously-load-development-channels server:atrio` started in the repo folder. Close the `bun server.ts` window first: Claude Code starts the gateway itself.
