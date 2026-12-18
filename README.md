# Remotely 2.0

A local Wi-Fi remote for iPhone and iPad running iOS 17 or later. No subscriptions, advertising or usage limits. Each TV supports a different set of commands.

## Connect a TV

1. Turn the TV on. Put the phone and TV on the same home network and allow Local Network access.
2. Tap **Connect**. Remotely looks for advertised Bonjour services. If the TV does not advertise a recognised service, tap **Add by IP address**. Use the private IPv4 address shown in the TV network settings.
3. Choose the operating system on the TV. A Hisense, Sony or Philips running Google TV can use **Android / Google TV**.
4. Approve the prompt or enter the code from the TV. To change devices, tap the name or display icon at the top. To pair again or forget a TV, open its ellipsis menu.

| System | Connection and limitations |
| --- | --- |
| Roku TV and players | Roku ECP. Enable Control by mobile apps. Players may lack TV power, audio or tuner controls. |
| LG webOS | Approve on the TV. Uses SSAP and the pointer socket. Enable LG Connect Apps where available. |
| Samsung Tizen | Approve the remote. Secure WebSocket by default. Choose the unencrypted legacy option only for compatible older models on trusted Wi-Fi. |
| Android TV and Google TV | Remote Service v2. Use the six-character code. Version 2 creates a new identity in Keychain, so pair again after updating from 1.0. |
| Fire TV | Four-digit PIN, native Fire TV service, app launching and keyboard on supported firmware. HDMI-CEC affects power. Volume on the physical remote can depend on infrared hardware. |
| Vizio SmartCast | Four-digit PIN. Select the older firmware option if the TV uses port 9000. ASCII keyboard and selected app shortcuts. |
| Sony BRAVIA | Enable IP control and set a pre-shared key on the TV. The app reads available IRCC keys from the display. |
| Philips jointSPACE | HTTP versions 1, 5 and 6 on compatible sets. Use Android TV for models with a paired Android remote service. |
| Hisense VIDAA | Found through its AirPlay advert (integrator=Hisense) or port 36669. Newer firmware (transport protocol 3290+, e.g. U6K) pairs with the 4-digit code on the TV over MQTT/TLS and requires the VIDAA app's client certificate: tap **Import certificate** when pairing and pick `vidaa_client.pem` and `vidaa_client.key` (from the vidaa-control package), or set the `VIDAA_CLIENT_PEM` Actions secret. The certificate is never committed. Older TVs use plain MQTT without a code. |
| DLNA | Playback and optional RenderingControl volume. No menu navigation. |
| Home Assistant | Requires an existing remote entity accepting VIDAA key names. Use a dedicated access token and trusted HTTPS when available. HTTP transmits the token in clear text. |

## Using the remote

- Hold the arrows or volume buttons to repeat. The asterisk opens the TV menu. The icons below the volume row open the touchpad, numbers, casting and extra controls.
- Select a text field on the TV before using the keyboard. Edit on the phone, then tap **Send** or **Enter**. Some TV apps ignore text input.
- Open **Apps** to search apps and channels. Tap the star to pin favourites per TV. Suggested shortcuts may require an installed app. Some TVs do not expose an app or channel list.
- **Cast** sends a selected photo or video to a DLNA receiver. Keep the app open. The TV must support the media format. This is file playback, not screen mirroring.
- **Settings** offers system-specific setup. The sliders button controls haptics, touchpad speed and screen wake.
- To wake a compatible TV, enable network standby and enter its MAC address. Wake-on-LAN delivery depends on the TV, router and iOS networking permissions.
- If a TV is replaced or its pinned certificate changes, forget it and pair again. Legacy HTTP, WebSocket and plain MQTT connections should only be used on trusted home networks.

## Build and test

GitHub Actions builds an unsigned IPA on push or with **Run workflow**. Download the Remotely-ipa artifact, unzip it and sign the IPA with your own signing tool. The interactive widget requires a provisioning profile that preserves the shared app group. The main remote works with local app storage if that entitlement is unavailable.

For Xcode, install XcodeGen, run `xcodegen generate` and open the generated project. Set your signing team for the app and widget. If changing the bundle IDs or app group, update both targets and DeviceStore.

Run `bash Tests/verify.sh` on macOS with Xcode. It checks TV requests and replies using offline fixtures, Android identity creation, input validation, MQTT framing, media ranges and command ordering. Real hardware is still required to verify pairing, discovery, standby and app-specific behaviour. Do not assume universal firmware support.
