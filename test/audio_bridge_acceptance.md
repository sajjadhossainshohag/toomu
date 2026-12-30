# Audio Bridge acceptance cases

Open **Music → Audio Bridge** on Windows and Android. The Windows debug build also has **Test Audio Capture** for the capture-only cases below.

## Windows capture

| Case | Action | Expected result |
| --- | --- | --- |
| Default output | Start capture with the default selected and play audio in a browser. | The level and frame count respond to system audio. |
| Selected output | Select a second sound output and play audio through it. | The level responds to audio routed to that output. |
| Default output changes | Switch the Windows default output during a default capture. | Capture follows the new output. |
| Output unavailable | Disconnect the manually selected output or start with all outputs disabled. | Toomu shows an actionable error and can start again after an output is available. |
| Silence and stop | Pause playback, stop capture, then start and stop ten times. | The meter returns to zero during silence and each session stops cleanly. |

## Pairing and reconnecting

| Case | Action | Expected result |
| --- | --- | --- |
| First connection | Start sharing on Windows, copy the pairing code from the QR or clipboard, and paste it on Android. Approve the request on Windows. | Android shows **Waiting for approval** and audio starts after approval. |
| Rejected request | Decline a pairing request on Windows. | Android shows that the request was declined and audio stays off. A new code is shown on Windows. |
| Reconnect | Disconnect on Android and use the new code shown by the PC. | A fresh approval starts a new audio session. The previous code fails. |
| Wrong PC | Replace the TLS fingerprint in the invite and connect. | The phone refuses the connection before sending the pairing token. |
| Earbuds disconnect | Disconnect the earbuds during playback. | Playback stops and Android asks the user to reconnect. |

## Follow-up connection cases

These cases apply when saved PCs, discovery and the playback service are implemented.

| Case | Action | Expected result |
| --- | --- | --- |
| One-tap reconnect | Disconnect, restart Toomu on Android and tap the PC in **Recent PCs** while Windows is sharing. | The last successfully used PC appears first. Android connects without re-entering the address or repeating pairing. |
| Address changed | Move both devices to another network, including a hotspot or USB tethering, and select the same saved PC. | Discovery resolves the PC's new address. A manually entered address still requires the saved device identity to match. |
| Same name, different PC | Advertise a second PC with the same display name as a trusted PC. | The second PC requires its own approval. |
| Brief network loss | Disable then restore the active network during playback. | Android shows **Reconnecting**, restores the trusted session on recovery and offers **Disconnect** throughout. |
| Intentional disconnect | Tap **Disconnect** during playback or reconnection. | Playback stops and the session stays disconnected until the user chooses a PC again. |
| Saved PC offline | Select a saved PC whose Toomu sender is closed. | Android explains how to make the PC reachable and offers retry and manual IP entry. |
| Discovery unavailable | Block discovery while allowing direct LAN traffic. Enter the PC's displayed address manually. | The connection uses the usual pairing or trusted-device flow. |
| Forget a PC | Remove a PC from **Recent PCs**, then connect to it again. | Its saved credentials are removed and a new pairing request is required. |
| Earbuds and screen lock | Select Bluetooth earbuds as Android's media output, connect and lock the phone. | Audio continues through the earbuds and the playback notification can disconnect the session. |
