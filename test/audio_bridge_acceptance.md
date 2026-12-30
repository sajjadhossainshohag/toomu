# Audio Bridge acceptance cases

Run the Windows capture cases in a Windows debug build from **Home → Audio Bridge**. Run the connection cases when the Windows sender and Android receiver are available.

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
| First connection | Open Audio Bridge on both devices and choose the PC. Wait on Android, then approve the request on Windows. | Android shows **Waiting for approval**. Audio starts after approval and the PC appears in **Recent PCs**. |
| Rejected request | Reject a first-time request on Windows. | Android shows that the request was declined. The PC is never marked as trusted and audio stays off. |
| One-tap reconnect | Disconnect, restart Toomu on Android and tap the PC in **Recent PCs** while Windows is sharing. | The last successfully used PC appears first. Android connects without re-entering the address or repeating pairing. |
| Address changed | Move both devices to another network, including a hotspot or USB tethering, and select the same saved PC. | Discovery resolves the PC's new address. A manually entered address still requires the saved device identity to match. |
| Same name, different PC | Advertise a second PC with the same display name as a trusted PC. | The second PC requires its own approval. |
| Brief network loss | Disable then restore the active network during playback. | Android shows **Reconnecting**, restores the trusted session on recovery and offers **Disconnect** throughout. |
| Intentional disconnect | Tap **Disconnect** during playback or reconnection. | Playback stops and the session stays disconnected until the user chooses a PC again. |
| Saved PC offline | Select a saved PC whose Toomu sender is closed. | Android explains how to make the PC reachable and offers retry and manual IP entry. |
| Discovery unavailable | Block discovery while allowing direct LAN traffic. Enter the PC's displayed address manually. | The connection uses the usual pairing or trusted-device flow. |
| Forget a PC | Remove a PC from **Recent PCs**, then connect to it again. | Its saved credentials are removed and a new pairing request is required. |
| Earbuds and screen lock | Select Bluetooth earbuds as Android's media output, connect and lock the phone. | Audio continues through the earbuds and the playback notification can disconnect the session. |
| Earbuds disconnect | Disconnect the earbuds during playback. | Playback pauses and the receiver shows the new audio output before the user resumes. |
