# RemoteSync

**English** | [简体中文](README.zh-CN.md)

Send text and files between your own Mac and Android devices over Tailscale, the way you would in a chat app. Both ends are equal. Each one can send and receive, and each keeps its own history.

## What it does

- Send text and files in both directions. Any file type works, and images come with a thumbnail.
- Pair once, and both sides trust each other. The other device shows a confirmation dialog during pairing.
- The Mac app is a native SwiftUI window. Drop a file on the window to send it. After the window is closed the app keeps receiving in the background, and a menu bar icon shows the receiving status. The menu lists recently received items. Click a text to copy it. Click a file to open it. When something arrives, a banner appears in the top-right corner with buttons to copy or open it. Text messages have a one-click copy button. On the Mac the button appears on hover. On Android it sits next to the timestamp.
- The Android app is a chat-style conversation. In landscape on a tablet, the device list is on the left and the conversation on the right. A foreground service keeps it receiving, even with the screen off, and a new message posts a notification. Tap Share in any other app and pick RemoteSync. Images, files, and text go into the current conversation as pending items, and nothing is sent until you tap Send.
- It only accepts connections from the Tailscale range and rejects everything else. Every request must carry a token.
- AI assistants can use it. The Mac app has a built-in MCP server. Through it an AI assistant can list paired devices, send text, and send files. Messages it sends land in the conversation like hand-sent ones. See "Let an AI send for you" below.

## Requirements

Sign in to the same Tailscale network on both devices. On Android, turn the Tailscale switch on.

## Build and install

### Mac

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

1. On the Mac, click **添加设备** (Add Device) in the window toolbar, then click **显示二维码** (Show QR Code).
2. On Android, tap **添加设备** (Add Device) at the top right, then tap **扫码配对** (Scan to Pair) and point the camera at the QR code on the Mac.
3. A confirmation dialog appears on the Mac. Click **同意** (Agree).

**Start from the Mac**

On the Mac, click **添加设备** (Add Device). The list shows the devices on the Tailscale network. Select the Android device and click **发起配对** (Start Pairing), then tap **同意** (Agree) on Android. If the device is not in the list, type its MagicDNS name or Tailscale IP in the field below.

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

The receiving side does not have to be checked by hand. `zsh mac/scripts/verify-app.sh` starts the real app and exercises it with curl. All 38 checks passing means the Mac receiver and the entry point for AI assistants work. While the screen is locked the script cannot see the arrival banner, so it skips 3 checks. Then all 35 passing is fine. Quit the running app before you run the script, because that app holds the same port. Unit tests cover the same cases for the Android receiver. Run them on a computer with `cd android && ./gradlew :app:testDebugUnitTest`. After the app is installed on a real device, `zsh android/scripts/verify-device.sh` exercises it. The script only works on debug builds and has 17 checks. When the computer is already paired with the tablet, the check "an unpaired source is rejected" is skipped. Then all 16 passing means the receiver works.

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

Folder packing, a command-line tool (AI sending goes through MCP, so none is needed), a share extension on the Mac, read receipts, automatic retries, history search, and pasting images directly.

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
