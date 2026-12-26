<h1 align="center">atrio</h1>
<p align="center"><b>Your own PC, in your pocket.</b><br>Four hand-made hubs on your iPhone, served by a computer you own.</p>
<p align="center"><b>For iPhone only</b> (no Android) · <b>You need a Mac</b> to install it</p>
<p align="center">English · <a href="README.es.md">Español</a></p>

<p align="center"><img src="docs/hubs.png" alt="Work, padel and energy drink screens on three phones" width="100%"></p>

## Why
A phone full of apps, each with its own account, ads and subscription. atrio replaces a handful of them with four screens you control. There's no atrio cloud: it runs on your phone and your PC, and connects to outside services for features such as mail, banking or weather.

## The four hubs
| Hub | What's in it |
|---|---|
| **Sistemas** (Systems) | PC status, services, files, terminal, live screen, network |
| **Trabajo** (Work) | Habits and streaks, mail, calendar, notes, a small shop panel (Stripe) |
| **Banca** (Money) | Read-only balances and spending, subscriptions, orders, document vault, budgeting coach |
| **Ocio** (Leisure) | Films from your own library, music, padel, video editing, bike rides, an energy drink log |

<p align="center"><img src="docs/more.png" alt="Money and Systems screens" width="70%"></p>

*All names and numbers in the pictures are invented.*

## Works without the PC
Habits, notes, padel and the drink log are kept on the iPhone and sync back when your PC is reachable. This part is new and has not been tried on a real device yet.

## Status
An early, personal project that now welcomes others.
- The screens are in **Spanish** for now. An English translation is the most wanted contribution.
- **iPhone only.** There is no Android version.
- **Installing the app needs a Mac** with Xcode. From Windows you would need extra third-party tools, not covered here.
- The server has only been used on **Windows**.
- The Mac install steps are new: nobody has followed them on a Mac yet. Please report what breaks.
- Some widgets (calendar, Gmail, Spotify, WhatsApp) come from a separate assistant app that is not included. Without it they show as not connected.
- Every service is optional: you add your own keys in the app.

## Get started
See **[SETUP.md](SETUP.md)**.

```
iPhone app  ──►  gateway (channel/, token protected)  ──►  hub (hub/, this PC only)
```

## Safety
- The hub listens on your PC only (`127.0.0.1`) and needs a key.
- The phone goes through a gateway with a token and a list of allowed routes.
- Banking is read-only: nothing here can move money.
- Never expose the hub port to the internet.

## Contributing
Issues and pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md).

## Credits and licence
Built on [VisionClaude](https://github.com/mrdulasolutions/visionclaude) by MR Dula Solutions, MIT licensed. atrio keeps that licence: see [LICENSE](LICENSE).
