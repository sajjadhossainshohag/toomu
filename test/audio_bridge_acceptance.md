# Audio Bridge: to try on a real PC and phone

The tests cover the connection, the sound buffer and the screens. These need real devices.

| Try | What should happen |
| --- | --- |
| Open **Music → Audio Bridge** on both, scan, press **Allow**. | The PC's sound plays on the phone within a second or two. |
| Look at **Delay on this phone** in the sheet, on the speaker, with wired and with Bluetooth earphones. | A number after a second of sound; with Bluetooth a line says it adds its own delay. |
| Listen for ten minutes on the speaker. | No crackling (Android holds only 20 ms at first). |
| Minimize Toomu on the PC. | The sound goes on the same. |
| Play a video on the PC. | Sound and picture stay together (Bluetooth earphones add their own delay). |
| Close the sheet on both, lock the phone, wait 15 minutes. | The sound goes on; the phone's notification has **Disconnect**. |
| Turn the phone's Wi-Fi off and on. | "Reconnecting", then the sound is back without a new code. |
| Plug earphones into the PC, or pick another output in Windows. | The sound goes on from the new output. |
| Mute the PC. | The phone still plays. |
| Pull the earphones out of the phone. | The sound stops; **Reconnect** brings it back. |
| Use the PC's own hotspot, without internet. | The phone still connects (mobile data on). |
| Turn **Talk to the PC** on (earphones in the phone) and speak. | Android asks for the microphone once; the voice comes out of the PC's speakers and both sheets say the PC's sound waits. Off: the PC's sound is back at once. |
| The same with [VB-CABLE](https://vb-audio.com/Cable/) installed, and CABLE Output as the microphone in Discord or Zoom. | The sheet picked CABLE Input by itself; the others hear the voice, and the PC's sound still plays on the phone. |
| Without earphones, the PC's sound on the phone's speaker, talking over it. | The others hear the voice, and little or none of the PC's sound. |
| Lock the phone while talking, wait 5 minutes. | The voice goes on; the notification says the PC hears the microphone and has **Mute microphone**. |
| Unplug the output the voice plays on. | With Windows default it goes on from the next one; a picked one that stays away turns the microphone off and says why. |
| Turn the phone's Wi-Fi off while talking, then press **Disconnect**. | It ends at once. |
| Take a call on the phone. | The PC's sound is silent during it and back after it. |
