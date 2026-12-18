# Remotely

An original universal TV remote for iPhone (SwiftUI, iOS 17+). Controls **Samsung (Tizen, 2016+), LG webOS, Roku and Android / Google TV** over your Wi-Fi.

## What's in it

- D-pad, OK, back, home, menu, volume and channel rockers with press-and-hold repeat, media keys, number pad, colour keys, input and guide
- Touchpad: moves a real cursor on Samsung and LG, turns swipes into arrow keys on Roku and Android TV
- Keyboard: type on the phone, it appears in the TV's search box
- App launcher (Samsung, LG, Roku list the installed apps; Android TV has common apps plus "open any package or link")
- Channel list and tune (Roku TVs and LG), number entry everywhere
- Cast photos and videos to Samsung, LG and some Android TVs (DLNA)
- Siri Shortcuts ("Mute the TV with Remotely") and an interactive Home Screen widget
- Wake-on-LAN power on (add the TV's Wi-Fi MAC address; Samsung and Roku fill it in automatically when found by scan)
- TV discovery by scanning your Wi-Fi, plus add-by-IP

## Build it

**Option A: GitHub (no Xcode needed)**
1. Create a new GitHub repo and push this folder to it.
2. Open the Actions tab, run "Build unsigned IPA" (it also runs on every push).
3. Download the `Remotely-ipa` artifact and install `Remotely.ipa` with Sideloadly or AltStore.
4. The widget and Shortcuts need the App Group `group.com.reuben.remotely`. If your sideloader can't keep app groups, the app still works but the widget will say "Add a TV".

**Option B: Xcode**
1. `brew install xcodegen`, then `xcodegen generate` in this folder.
2. Open `Remotely.xcodeproj`, set your Team under Signing for both targets, change the bundle IDs and the App Group ID (in `project.yml` and `Shared/Store.swift`) to ones you own, and run.

## First connection

- **Samsung / LG:** a prompt appears on the TV. Press Allow / OK with the TV remote. The token is saved.
- **Android / Google TV:** the app shows a pairing screen; type the 6-character code from the TV.
- **Roku:** nothing. If it doesn't respond, turn on Settings > System > Advanced system settings > External control > Network access = Permissive.
- Allow Local Network access when iOS asks.

## Known limits

- Written from the public protocol documentation of each brand; **not yet tested against real TVs**. Expect a few fixes on first run.
- Fire TV isn't supported (it uses a different protocol).
- Android TV can't list installed apps over its remote protocol, so the app list is a built-in set plus custom links.
- Roku doesn't accept DLNA casts.
- Samsung app list and Roku channel list only work on models that expose them.
- Bundled Android TV pairing certificate: `Resources/atv_identity.p12` (password `remotely`) is shared by every build of this app. Regenerate it with openssl if you share the app with others.
