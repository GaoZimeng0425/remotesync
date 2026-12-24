# RemoteSync

**English** | [简体中文](README.zh-CN.md)

Send text and files between your own Mac and Android devices, the way you would in a chat app. It works over Tailscale, over Feilian (a corporate VPN from Volcengine), or over a shared LAN, whichever connects the two devices at the moment.

## What it does

- Send text and files in both directions. Any file type works, images come with a thumbnail, open enlarged in the app when tapped and show a small thumbnail in the pending-attachment strip, and a file keeps its original modification date on the other side.
- Pair once, and both sides trust each other. The other device shows a confirmation dialog during pairing.
- The Mac app is a native SwiftUI window. Drop a file on the window to send it. Press ⌘V in the input to send a screenshot, an image, or a file copied in the Finder. Enter or ⌘↵ sends, and Settings can make Enter insert a line break instead. After the window is closed the app keeps receiving in the background, the window can be kept on top from the View menu, and a menu bar icon shows the receiving status. Each device row in the sidebar shows whether the other device is online. The menu lists recently received items. Click a text to copy it. Click a file to open it. When something arrives, a banner appears in the top-right corner with buttons to copy or open it. The sound and the Dock bounce can be turned off in Settings. When something you sent gets a result and you are not reading that conversation, the Dock icon shows it: "✓" for 5 seconds after a success, "!" after a failure until you come back to RemoteSync. Text messages have a one-click copy button. On the Mac the button appears on hover. On Android it sits next to the timestamp. Both ends can delete a single message, clear a conversation, and give a device a nickname. On the Mac, right-click a message or right-click a device in the sidebar. On Android, long-press a message or long-press a device. Only the records and files on this device go. The other device keeps its own. While a large file is being sent, the bubble shows the percentage, the speed and about how long is left. A send can be cancelled halfway: right-click the bubble on the Mac, or long-press it on Android. The Mac can also fetch recent screenshots from an Android device. Click "取截图" (Fetch screenshot) next to the input to list that device's recent screenshots. Click one and it is sent over. On Android, turn on "允许已配对的设备取这台设备的截图" (let paired devices fetch this device's screenshots) in Settings first.
- The Android app is a chat-style conversation. In landscape on a tablet, the device list is on the left and the conversation on the right. A foreground service keeps it receiving, even with the screen off, and a new message posts a notification. The notification has a button to copy a text or open a file. Tap Share in any other app and pick RemoteSync. Images, files, and text go into the current conversation as pending items, and nothing is sent until you tap Send. Long-press a received file to open it, share it, or save it somewhere else. Tap the paperclip to pick from recent screenshots and photos, or to choose any other file. Paste a screenshot, an image, or a file into the input and it goes into the pending attachments. Enter sends (Settings can make it insert a line break instead), and ⌘↵ or Ctrl+↵ sends when a keyboard is attached. Images can also go into the gallery. The screen stays on while a file is being sent and goes back to normal afterwards. A received Android package (APK) installs with one tap, and the system asks you to confirm.
- When a send fails, the reason says who is not connected. Both ends can tell that this device is on no network, that it is off Tailscale when the other device can only be reached there, and that the other device's name does not resolve. The Mac can also tell that its own Tailscale needs a new login, and that the other device is offline on Tailscale with how long ago it was last seen.
- Tailscale, Feilian and LAN all work at the same time, with nothing to choose in Settings. Each device tells its paired devices all of its current addresses, and a send uses one that answers, Tailscale first. Switching networks does not need a new pairing.
- Connections are only accepted from the Tailscale range and from private network ranges, which cover Feilian and LANs. Everything else is rejected. Devices on the same LAN can therefore reach the port, and the token is what keeps them out: every request must carry one. Removing a device makes the other end forget its token. A removed device that was also paired with another device you still use could pretend to be that device. Regenerate the token to shut it out for good.
- RemoteSync does not encrypt by itself. Over Tailscale or Feilian the network provides the encryption. Two devices talking directly on a LAN send everything in the clear, including the token, and other people on that network can read it.
- AI assistants can use it. The Mac app has a built-in MCP server. Through it an AI assistant can list paired devices, send text, and send files. Messages it sends land in the conversation like hand-sent ones. See "Let an AI send for you" below.

## Requirements

The two devices need one network in common. Any of these will do, and you can have several on at once:

- **Tailscale**: sign in to the same Tailscale network on both devices. On Android, turn the Tailscale switch on.
- **Feilian**: connect both devices to Feilian.
- **LAN**: put both devices on the same Wi-Fi or LAN.

When a device changes networks or gets a new address, RemoteSync follows by itself as long as the two devices still share one network that did not change. If every address changed on both, scan the QR code once more. The existing entry is updated and nothing is duplicated.

## Build and install

Both apps depend on a shared library, `remote-link`. To build from source, put its repository next to this one, in the same parent folder. `remote-link` is a private repository for now, so building from source needs access to it. The DMG on Releases does not.

### Mac

You do not have to build it yourself. Every change that lands on `main` publishes a DMG to [Releases](https://github.com/GaoZimeng0425/remotesync/releases), under the release tagged `continuous`. The file is replaced on every merge. It needs macOS 15 or later on Apple silicon. The app is ad-hoc signed, so macOS blocks the first launch. Open System Settings > Privacy & Security, click Open Anyway, then open it again.

To build it yourself:

```sh
zsh mac/build.sh --install
```

This installs the app to `/Applications` and opens it. Data lives in `~/Library/Application Support/RemoteSync/`, and received files land in its `Received` folder.

You can also run it without installing. `zsh mac/build.sh` assembles the app at `mac/build/RemoteSync.app`.

### Android

There is no Android Studio in the workflow. The app is built from the command line and installed on the device with adb. Enable USB debugging on the phone or tablet first.

```sh
export JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home
cd android && ./gradlew :app:assembleDebug
~/Library/Android/sdk/platform-tools/adb install -r app/build/outputs/apk/debug/app-debug.apk
```

The app asks for the notification permission when it first opens. Allowing it is recommended. It asks for the camera when you pair by QR code. Without the camera you can still type the address by hand. The app also has to keep running in the background, which takes an extra step on Xiaomi and similar systems. See "Keep receiving on Xiaomi devices" below.

## Pairing

One pairing sets up both sides. Pick any of the three ways below. Open RemoteSync on both devices first, and keep the Android app in the foreground.

**Scan a QR code**

1. On the Mac, click **添加设备** (Add Device) in the window toolbar, then click **显示二维码** (Show QR Code). When the Mac is not on Tailscale, the QR code is already expanded. The code carries all of the Mac's addresses, and they are listed next to it.
2. On Android, tap **添加设备** (Add Device) at the top right, then tap **扫码配对** (Scan to Pair) and point the camera at the QR code on the Mac.
3. A confirmation dialog appears on the Mac. Click **同意** (Agree).

**Start from the Mac**

On the Mac, click **添加设备** (Add Device). The list shows the devices on the Tailscale network. Select the Android device and click **发起配对** (Start Pairing), then tap **同意** (Agree) on Android. If the device is not in the list, type its MagicDNS name or IP in the field below. RemoteSync on Android shows its addresses in Settings.

**Start from Android**

On Android, tap **添加设备** (Add Device), type the Mac's address, and start pairing. Then click **同意** (Agree) on the Mac. The address is printed under the QR code on the Mac. It is also in the Mac's settings, where one click copies it.

Pairing fails when the other app is not in the foreground. The message is "请在对方设备打开 RemoteSync 后重试" (Open RemoteSync on the other device and try again). The QR code carries only the address and the device name, never a token. The other side still has to click **同意** (Agree) after a scan.

## End-to-end checklist

1. Send a text from the Mac. It shows up on Android within a second.
2. Send another text from the Mac while Android is in the background. Android shows a notification.
3. Drag a file into the Mac window. Android shows a file card. Tap it to get the open-with chooser, and pick an app that can open the file.
4. Send a text and a file from Android. Both show up on the Mac, and the file keeps its original name.
5. Restart both apps. The history is still there.
6. Scan the Mac's QR code from Android to start pairing. After you click Agree on the Mac, each side shows the other.
7. Type the Mac's MagicDNS name (not its IP) on Android to start pairing. After you click Agree on the Mac, each side shows the other. Then send a text from the Mac. It shows up on Android as usual, with no message about a broken pairing.
8. Send a text from Android while the Mac app is in the background. A banner appears in the top-right corner of the Mac screen, and the foreground app does not change. Click **复制** (Copy), paste somewhere, and the text you get is that message.
9. The Mac's menu bar menu lists the message from the previous step. Click it, and the clipboard holds the full text.
10. On Android, tap **复制** (Copy) next to a text message's timestamp, paste somewhere, and the text you get is that message.
11. In the Android gallery, share a picture and pick RemoteSync. The app opens on the conversation with the picture in the pending attachments above the input. Nothing has reached the Mac yet. Tap Send, and the picture shows up on the Mac.
12. After an AI assistant is connected to RemoteSync, tell it to send a file to a device. The other device receives it, and the Mac's conversation shows the file message. Quit the RemoteSync app and say it again. The AI reports "RemoteSync 没有运行" (RemoteSync is not running).
13. Send a text with a web address from either side. Tap or click the address in the conversation on each side, and the default browser opens it. When Chinese text follows the address with no space in between, it is not part of the address.
14. On Android, long-press a received file. The list has Open, Share, and Save to. Tap Share and pick an app in the system share sheet. That app can read the file. Tap Save to, pick a place in the system save dialog, and the file shows up there with a "已保存" (saved) message. Long-press a received image. The list has one more row, "存进相册" (save to gallery). Tap it, and the image is in the RemoteSync folder of the gallery, with a "已存进相册" message. Tap Cancel in the save dialog and nothing is written.
15. On Android, send a large file. The screen does not turn off before the transfer ends, even past the system screen timeout. It goes back to normal after the transfer ends or fails.
16. On Android, receive an APK and tap it. The system asks whether to install. The first time it first sends you to Settings to allow RemoteSync to install apps. Allow it, come back, and tap the APK again.
17. With a device that only has a Tailscale address, turn Tailscale off on Android, keep Wi-Fi on, and send a message. The failure reason says this device is not connected to Tailscale. Turn it back on. Turn Tailscale off on the other device and send from the Mac. The failure reason says the other device is offline on Tailscale, with how long ago it was last seen. Turn off both Wi-Fi and the VPN on Android and send again. The reason says this device is on no network.
18. On Android, tap the paperclip in the input. The list has "照片和截图" (photos and screenshots) and "文件" (files). Tap "照片和截图". The system photo picker opens, with the most recent screenshot first. Pick two. Both go into the pending attachments. Tap Send. Both images show up on the Mac, each with its original file name. Tap "文件". The system file picker opens, as before.
19. On the Mac, take a screenshot to the clipboard (⌃⇧⌘4) and press ⌘V in the input. The image goes into the pending attachments and nothing is typed into the input. Copy a file in the Finder and paste again. It goes into the pending attachments too, and no file path is typed. On Android, take a screenshot, long-press the input, and tap "粘贴" (Paste). It goes into the pending attachments. If the keyboard has a paste-image key, pasting from the keyboard works the same way. Pasting a piece of text still inserts it into the input on both ends.
20. Delete a message on each end. On the Mac, right-click a bubble and click "删除" (Delete). On Android, long-press a bubble and tap "删除". It leaves the conversation and does not come back after a restart. Delete a received file message and its file is gone too. A file that is being sent has no "删除". Clear a conversation. Right-click the device in the sidebar on the Mac, or long-press the device row on Android. Tap "清空会话" (Clear conversation) and confirm. The messages are gone and the ones still being sent stay.
21. Send a large file on each end. While it is being sent, the file bubble shows the percentage, the speed and about how long is left, for example "42% · 2.4 MB/s · 还要约 1 分 20 秒" (about 1 min 20 s left). The speed follows how fast the network is. During the first second after tapping Send there is only the percentage. When the transfer is done, the speed and the time left are gone and only the file size remains.
22. Send a large file on each end and cancel it halfway. On the Mac, right-click the file bubble and click "取消发送" (Cancel sending). On Android, long-press the file bubble and tap "取消发送". The bubble goes away together with the speed line, and there is no confirmation. The file does not show up on the other end and the incoming folder has no partial file. Restart the sender. The message is not back and is not sent again. Sending another file works as before. A text message that is still being sent has no menu when you right-click or long-press it.
23. On Android, open Settings and turn on "允许已配对的设备取这台设备的截图" (let paired devices fetch this device's screenshots). When the system asks about photo access, allow it. On the Mac, open the conversation with that Android device. Under the input, to the right of the paperclip, there is a "取截图" (Fetch screenshot) button. Click it. A popover lists the recent screenshots on that device, newest first, with the time under each one. Click one. The popover closes and the screenshot shows up in the conversation as a file message, like one the tablet sent on its own, and it can be opened. The Android conversation also gains a sent file. Turn the switch off on Android and click "取截图" on the Mac again. The popover says "对方设备没有允许取截图。请在对方设备打开 RemoteSync，在设置里打开「允许已配对的设备取截图」。". Open a conversation with another Mac. There is no such button.
24. "回车发送" (Enter to send) is on by default. On each end, type a line in the input and press Enter. The message is sent and the input is cleared. Shift+Enter inserts a line break. ⌘↵ on the Mac and Ctrl+↵ on Android with a keyboard still send. With a Chinese input method, pressing Enter while the pinyin is still unconfirmed commits the text instead of sending it. Type a few characters in the conversation with one device without sending, switch to another device: the input is empty. Switch back: the characters are still there. Turn the switch off in Settings and Enter inserts a line break. An install where the switch was already off stays off after the update.
25. On the Mac, turn off "提示音和 Dock 弹跳" (sound and Dock bounce) in Settings and switch to another app. Send a text from Android: the banner still appears, the Dock icon does not bounce, and there is no sound. Turn the switch back on and send another one: the Dock icon bounces and the sound plays.
26. Put Android in the background and send a long text from the Mac. Tap "复制" (Copy) on the notification: it goes away and pasting somewhere gives the full text. Send a file from the Mac and tap "打开" (Open) on the notification: RemoteSync opens the conversation and the app chooser comes up.
27. On the Mac, choose "窗口置顶" (Keep Window on Top) from the View menu and switch to another app: the RemoteSync window stays above it. Choose it again to undo.
28. On each end, choose "改名" (Rename) from the device row's menu, type "平板" and confirm: the device list and the conversation title show "平板", while the other side is unchanged. Clear the field and confirm to go back to the reported name.
29. With Tailscale on at both ends, the Android device's row in the Mac sidebar has a green dot at its right end. Turn Tailscale off on Android. If the two are on the same LAN, the dot stays green and the channel icon changes to the Feilian or LAN one. If no other network connects them, the dot turns grey within about a minute.
30. Send a file that was modified a few days ago, in each direction. On the Mac, check the received file's "Date Modified" in Finder; on Android, run `adb shell stat` on the file in the receive directory. The modification date is the original one.
31. Send an image in each direction. Tap its bubble in the conversation: it opens enlarged inside the app. Press Esc on the Mac to close it; tap it or press Back on Android. Also send a photo taken with the camera held upright: the thumbnail in its bubble and the enlarged image are both upright.
32. Add an image and a non-image file to the pending attachments on each end. The image shows a small thumbnail on the left of its chip, the other shows a file icon, and both chips are the same height.
33. On the Mac, send a large file and switch to another app right away. When it finishes, the Dock icon shows "✓" for 5 seconds. Send a message to a device that is offline and switch away again: the Dock icon shows "!" until you click it to come back to RemoteSync. While you are reading that conversation, success or failure, nothing shows on the Dock icon.
34. Put both devices on the same LAN with Tailscale off on both. The Mac's Add Device shows the QR code right away, with its Feilian and LAN addresses next to it. Scan it from Android and click Agree. Each side shows the other. Send a text and a file in both directions.
35. Pair with Tailscale on at both ends and send a message. Turn Tailscale off on Android and switch to Feilian, or stay on the same Wi-Fi as the Mac. Without scanning again, messages arrive in both directions. Turn Tailscale back on. They still arrive.
36. Change every address on both devices, for example by reconnecting Feilian on both with nothing else in common. Nothing gets through. Scan the Mac's QR code from Android once more and click Agree. The device list still has one entry for it, with its nickname and history. Sending works again.
37. A device that can only be reached over Feilian or a LAN shows the Feilian or LAN icon and a green dot at the right end of its row in the Mac sidebar. The tooltip on the dot says it is online. Force stop RemoteSync on that device: within about a minute the dot turns grey and the tooltip says it cannot be reached.
38. In Settings on both ends, the addresses are listed one row per connected network, and there is no connection mode to choose.

The receiving side does not have to be checked by hand. `zsh mac/scripts/verify-app.sh` starts the real app and exercises it with curl. All 40 checks passing means the Mac receiver and the entry point for AI assistants work. While the screen is locked the script cannot see the arrival banner, so it skips 3 checks. Then all 37 passing is fine. Quit the running app before you run the script, because that app holds the same port. Unit tests cover the same cases for the Android receiver. Run them on a computer with `cd android && ./gradlew :app:testDebugUnitTest`. After the app is installed on a real device, `zsh android/scripts/verify-device.sh` exercises it. The script only works on debug builds and has 17 checks. When the computer is already paired with the tablet, the check "an unpaired source is rejected" is skipped. Then all 16 passing means the receiver works. When the tablet has no paired device at all, three checks that read the info endpoint are skipped as well, because they need a paired device's token. Then all 14 passing means the receiver works.

## Let an AI send for you

The Mac app has a built-in MCP server. Once an AI assistant such as ZCode or Cursor is connected, say "send this file to the tablet" and the AI sends it for you. The message shows up in the conversation like any other.

Taking ZCode as an example, add the entry below to `mcp.servers` in `~/.zcode/cli/config.json`, next to the entries already there. Do not add fields of your own. One unknown field makes the whole entry get dropped. Restart the session after the edit.

```json
"remotesync": {
  "type": "stdio",
  "command": "/Applications/RemoteSync.app/Contents/MacOS/RemoteSync",
  "args": ["--mcp"],
  "timeoutMs": 600000
}
```

- Three tools. `list_devices` lists paired devices. `send_text` sends text. `send_file` sends a file.
- `device` takes a device name or part of one. Leave it out when only one paired device exists. `path` takes an absolute path, and a leading `~` is expanded.
- `send_text` and `send_file` return only after the other side has received. `timeoutMs` is how long one call may take. The default is 30 seconds, which is not enough for large files, so it is set to 10 minutes above.
- When the RemoteSync app is not open, a tool call reports "RemoteSync 没有运行" (RemoteSync is not running). Open the app and try again.

## Keep receiving on Xiaomi devices

- In RemoteSync's settings, tap **请求忽略电池优化** (Request to ignore battery optimization). Or set RemoteSync's battery saver policy to "No restrictions" (无限制) in the system settings.
- Allow RemoteSync to start itself. Otherwise you have to open it once by hand after each reboot before it starts receiving.
- Lock RemoteSync in Recents, so a one-tap clean-up does not kill it.

## Not in this version

Folder packing, a command-line tool (AI sending goes through MCP, so none is needed), a share extension on the Mac, read receipts, automatic retries, history search.

## Layout

| Path | What it holds |
| --- | --- |
| `design/SPEC.md` | The single source of truth for requirements, the wire protocol, architecture, and design rules |
| `design/BACKLOG.md` | Features not built yet, each with the current state, the approach, and where it came from |
| `mac/` | The Mac app, SwiftPM |
| `android/` | The Android app, Gradle |
| `AGENTS.md` | Working rules for AI agents. `mac/` and `android/` have one each |
| `.zcode/config.json` | ZCode config for this repository. It registers the RemoteSync MCP server, so sessions opened in this repository connect automatically |
| `.agents/skills/` | The pstack skill set |

## License

RemoteSync is released under the [MIT License](LICENSE). The pstack skills under `.agents/skills/` keep their own MIT terms, see [`.agents/skills/pstack-LICENSE`](.agents/skills/pstack-LICENSE).
