<img src="Resources/icon-readme.png" alt="Airband" width="96" height="96" />

# Airband

A small Mac menu bar app for AirPods. It keeps your music, videos and games in full quality stereo while your AirPods microphone is in use.

**Needs:** a Mac with Apple silicon (M1 or newer), macOS 26 or newer, and AirPods Pro 2 or newer, or AirPods 4.

## The problem it fixes

On a Mac, the moment any app turns on your AirPods mic (a Discord call, Zoom, FaceTime, dictation, a game's voice chat), macOS switches your AirPods into "call mode." Everything you hear drops to muffled, low quality audio, sometimes mono, until the mic turns off. The mic also takes a second or two to wake up each time.

Newer AirPods support a better mode Apple calls **Stereo HFP**. It carries 48 kHz stereo sound and the microphone at the same time. macOS doesn't use it the way you'd want by default. Airband switches your AirPods into this mode and keeps them there, so:

* audio stays in clear 48 kHz stereo while the mic is on
* the mic starts in under a tenth of a second when an app asks for it

<img src="Resources/screenshot.png" alt="Airband menu" width="320" />

## What it does, step by step

1. **Finds your AirPods.** It watches your Mac's audio devices and picks out connected Bluetooth headsets with Stereo HFP support.
2. **Switches them to 48 kHz High Stereo.** It sends one setting to Apple's own Bluetooth audio driver (the `btfo` format setting in CoreAudio). It doesn't install drivers or system extensions, and it doesn't modify macOS.
3. **Waits for a pause when needed.** Apple's driver only picks the 48 kHz version if nothing is playing at the moment of the switch. If audio is playing, Airband waits for a short pause before it switches. Otherwise you'd land in a weaker 24 kHz mode.
4. **Keeps the mic warm (optional, "Instant Mic").** It opens the AirPods mic with every audio stream turned off. The mic hardware stays awake, so calls and dictation start instantly. **No audio reaches Airband.** It never records, stores or sends sound.
5. **Protects your volume.** Switching Bluetooth modes tends to blast your ears with an old saved volume or knock left/right balance off center. Airband saves your volume before each switch and puts it back, with both ears set to the same level.
6. **Lets go when you're away.** It switches your AirPods back to normal mode when your Mac sleeps, after a stretch of no keyboard or mouse use, and when you quit the app. It comes back within a few seconds once you return.

## Privacy and network use

* **One network connection, to this repo only.** Every 6 hours Airband runs `git fetch` in the folder you built it from, to see if this GitHub repo has new changes. Nothing else goes online: no analytics, no tracking, no downloads from anywhere else. Turn it off under **Options > Check for Updates Automatically**, and Airband makes no connections unless you click **Check for Updates**.
* **No recording.** The microphone permission exists only for the Instant Mic feature above. Turn Instant Mic off and Airband stops using the mic.
* **Nothing saved except your settings.** Settings live in macOS preferences. The event log lives in memory and disappears when you quit.

## Install

### Step 1: get the code

Open **Terminal** (press Command + Space, type Terminal, press Return) and paste:

```sh
git clone https://github.com/Limpingg/Airband.git
cd Airband
```

If your Mac has never used developer tools, a window pops up offering to install Apple's **Command Line Tools**. Click Install, wait for it to finish, and paste the two lines again.

> **If the repo is private:** GitHub asks for a username and password and then refuses the password. Ask the owner to add you as a collaborator, then sign in with GitHub's tool first:
> `brew install gh && gh auth login`, then `gh repo clone Limpingg/Airband && cd Airband`.

### Step 2: build and install

```sh
./scripts/install.sh
```

This checks your Mac, builds the app on your machine (about 30 seconds), copies it to your Applications folder and opens it. You don't need the full Xcode app.

### Step 3: turn it on

1. Look for the **waveform icon** in your menu bar, near the clock.
2. Connect your AirPods and click the icon.
3. Flip the switch at the top on.
4. Click **Allow** when macOS asks for microphone access (needed only for Instant Mic).

If macOS says the app "can't be opened" the first time, open your Applications folder, right click Airband, choose **Open**, and confirm. This happens because the app is signed on your own Mac and not by Apple.

## The menu, item by item

* **Top switch:** turns Airband on or off. The line under it shows what's going on, for example "48 kHz High Stereo," "Pause audio for 48 kHz" or "No AirPods."
* **Device row:** your AirPods and their current sample rate. With more than one headset connected, it becomes a picker.
* **Instant Mic (<100ms):** keeps the mic awake as described above. On by default.
* **Idle Pause:** switches back to normal mode after Never, 5, 10 (default) or 30 minutes without keyboard or mouse use.
  * **Keep Active While Playing:** skips the idle pause while audio is playing. On by default.
* **Options**
  * **Auto-enable on Connect:** turns Airband on by itself when supported AirPods connect. Off by default.
  * **Pause on Sleep:** switches back when your Mac sleeps. On by default.
  * **Pause on Screen Lock:** switches back when you lock your screen. Off by default, so locking doesn't drop you out of a call.
  * **Show Rate in Menu Bar:** shows "48k," "24k" or "16k" next to the icon.
  * **Launch at Login:** starts Airband when you log in. Keep the app in your Applications folder for this to work.
  * **Check for Updates…:** checks this GitHub repo now. The gray line under it shows the last result.
  * **Check for Updates Automatically:** checks every 6 hours and a minute after launch. On by default.
  * **Install Updates Automatically:** installs in the background and restarts only when nothing is playing and you're away. On by default.
  * **Diagnostics:** device details, the app version, and **Copy Event Log** / **Clear Event Log** for troubleshooting.
* **Quit Airband:** switches your AirPods back to normal mode and quits.

Menu bar icon meanings: a filled circle means 48 kHz High Stereo is active, a waveform with an exclamation mark means something forced low quality 16 kHz audio (see below), and a plain waveform covers everything else (off, switching, waiting, or 24 kHz).

## Known limitations

These come from AirPods firmware or macOS, not from Airband:

* **Stem squeeze changes meaning.** While High Stereo is on, one squeeze on the AirPods stem mutes/unmutes the mic (with a chime) instead of play/pause.
* **Bass sounds a little lighter.** AirPods use different sound tuning in this mode, and macOS turns off Spatial Audio.
* **Switching waits for a pause.** If music is playing when you turn Airband on, pause it for a moment so it lands in 48 kHz.
* **Some Bluetooth mice and game controllers** force macOS down to 16 kHz mono. Airband detects this and shows a warning.

## Updates

Airband updates itself quietly, with no windows or popups:

1. A minute after launch and every 6 hours, it checks this repo for new changes.
2. When it finds some, it pulls them and rebuilds the app on your Mac in the background while Airband keeps running. If anything fails, nothing gets replaced.
3. It waits for a moment when a restart won't interrupt you: Airband is off, or nothing is playing and you've been away from your keyboard and mouse for 5 minutes.
4. It quits, swaps in the new version and reopens. Your AirPods drop back to normal mode for about 2 seconds.

Every step is written to `~/Library/Logs/Airband/update.log`. To approve updates yourself, turn off **Options > Install Updates Automatically**. A dot then appears on the menu bar icon when an update is waiting, and **Update Available: Install** shows at the top of the menu.

**Keep the Airband folder where it is.** The updater rebuilds from the folder you installed from. If you move or delete it, the menu shows "Source folder moved or deleted." Clone the repo again and rerun `./scripts/install.sh` to fix it.

To update by hand, from the Airband folder in Terminal:

```sh
git pull
./scripts/install.sh
```

## Uninstall

1. Click the menu bar icon and choose **Quit Airband**.
2. Drag **Airband** from Applications to the Trash.
3. Optional, to clear its settings: `defaults delete com.nicolasaustin.airband-local`

## How this version differs from the original

This is a fork of [Airband by kaeden.codes](https://tangled.org/kaeden.codes/airband), released under the MIT license (see [LICENSE](LICENSE)). Changes:

* Replaced the original's Sparkle auto updater (binary downloads from the original author) with one that pulls source code from this repo and builds it on your Mac, only when you click install.
* Builds and signs on your own Mac, with the Command Line Tools alone.
* Better idle detection (counts drags, middle clicks and trackpad gestures) and a faster return after an idle pause.
* A different app ID (`com.nicolasaustin.airband-local`), so it never gets confused with the original.

## For developers

```sh
./scripts/build-app.sh               # builds dist/Airband.app without installing
SANDBOX=1 ./scripts/build-app.sh     # App Sandbox build, macOS blocks all network access (the updater stops working)
swift test                           # needs the full Xcode app for XCTest
```
