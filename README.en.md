# InstagramDM

[한국어](README.md)

InstagramDM is a native macOS client for Instagram direct messages. It brings Instagram’s web inbox into a SwiftUI app and bundles Chromium with a dedicated browser profile. It runs on macOS 14 or later on Apple Silicon and Intel Macs.

## Install and sign in

1. Open the DMG for your Mac and drag `InstagramDM.app` into **Applications**. [Apple Silicon](https://github.com/yeonfish6040/DM/releases/download/v0.2.2/InstagramDM-0.2.2-macOS-arm64.dmg) · [Intel](https://github.com/yeonfish6040/DM/releases/download/v0.2.2/InstagramDM-0.2.2-macOS-x86_64.dmg)
2. On first launch, keep **System Language** or choose **English** or **한국어**. To change it later, open the InstagramDM menu and choose **Language…**.
3. Choose **Log In to Instagram**. For a passkey on your phone, choose **Use a Passkey…**, then scan the QR code shown in Chromium. InstagramDM opens its inbox after sign-in.

To use a separately installed browser, select it through **Choose Chromium…** in the InstagramDM menu. Direct access to Mac Passwords and the 1Password extension depends on the selected browser and how it is configured.

## Using the inbox

- Search conversations and scroll to load more. Scroll up in a conversation to load earlier messages and keep your reading position.
- Send text, photos, videos, and stickers. Use the controls next to a message to reply or add a reaction.
- Click a photo or video to preview it in the app. Reels open in your default browser.
- An empty circle marks the latest sent message until a read receipt arrives. A check mark identifies the last message confirmed as read.
- Allow macOS notifications to see a preview of a new unread message when Instagram provides one. While the app is in the background, it checks the inbox from a separate Chromium tab without opening the conversation for the notification.

## Build from source

Open `InstagramDM.xcodeproj` in Xcode and build the `InstagramDM` scheme. To bundle Chromium for a distribution build, run `bash scripts/embed-chromium.sh /path/to/InstagramDM.app arm64` before signing the outer app. Use `x86_64` for Intel builds. The bundle contains the browser’s source and license references under `Contents/Resources`. The app communicates with Chromium over a local pipe and stores its browser profiles in `~/Library/Application Support/InstagramDM`.

## Login and session handling

WebKit and Chromium sign-in use separate temporary browser storage. Once Instagram opens the inbox, the app transfers valid Instagram cookies for `instagram.com` and `www.instagram.com` to its messaging profile. Your credentials and verification codes go through Instagram’s own login form. The additional verification options depend on your account.

To troubleshoot sign-in, inspect the macOS unified log for login events and the cookie handoff. The log records route paths and handoff results.

```sh
log show --last 1h --predicate 'subsystem == "dev.yeonfish.InstagramDM" AND category == "LoginFlow"'
```
