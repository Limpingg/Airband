<img src="Resources/icon-readme.png" alt="Airband" width="96" height="96" />

# Airband

A small Mac menu bar app for AirPods. It keeps your music, videos and games in full quality stereo while your AirPods microphone is in use, and it gets the mic ready in under a tenth of a second.

**Needs:** a Mac with Apple silicon (M1 or newer) on macOS 15 Sequoia or newer, and AirPods Pro 2 or newer, AirPods 4, or AirPods Max 2.

## The problem it fixes

On a Mac, the moment any app turns on your AirPods mic (a Discord call, Zoom, FaceTime, dictation, a game's voice chat), macOS switches your AirPods into "call mode." Everything you hear drops to muffled, narrow, often mono audio until the mic turns off. The mic also takes over a second to wake up each time, which clips the start of what you say.

<img src="Resources/diagram-audio-range.svg" alt="Call mode audio (narrow mono) compared with Airband's High Stereo (full range stereo)" width="680" />

Newer AirPods support a better mode Apple calls **Stereo HFP**. It carries 48 kHz stereo sound and the microphone at the same time. macOS doesn't use it the way you'd want by default. Airband switches your AirPods into it and keeps them there, so:

* audio stays in clear 48 kHz stereo while the mic is on
* the mic starts in under 100 ms when an app asks for it

<img src="Resources/diagram-instant-mic.svg" alt="Mic startup: about 1,200 ms on standard macOS, under 100 ms with Instant Mic" width="680" />

## What it does, step by step

1. **Finds your AirPods.** It watches your Mac's audio devices and picks out connected headsets with Stereo HFP support.
2. **Switches them to 48 kHz High Stereo.** It sends one setting to Apple's own Bluetooth audio driver. It doesn't install drivers or system extensions, and it doesn't modify macOS.
3. **Handles audio already playing.** On some Macs, macOS only picks 48 kHz when nothing is playing. Airband tries once while audio plays, and if that lands in a weaker 24 kHz mode, it switches back and waits for a short pause.
4. **Keeps the mic warm ("Instant Mic").** It opens the AirPods mic with every audio stream turned off. The mic hardware stays awake, so calls and dictation start instantly. **No audio reaches Airband.** It never records, stores or sends sound, and the orange mic dot doesn't appear.
5. **Protects your volume.** Switching Bluetooth modes tends to blast your ears with an old saved volume or knock left/right balance off center. Airband saves your volume before each switch and puts it back, both ears equal.
6. **Spots accessories that get in the way.** Bluetooth keyboards, mice, trackpads and game controllers make macOS block High Stereo or drop to 16 kHz mono. Airband names the accessory in the menu and switches back on its own once it disconnects.
7. **Lets go when you don't need it.** Depending on the mode you pick, it returns your AirPods to normal audio when you step away, when your Mac sleeps, or a while after your last mic use. It comes back within a few seconds once you return.

## Privacy and network use

* **One network connection, to this repo only.** Airband runs `git fetch` in the folder you built it from, to see if this GitHub repo has new changes. Nothing else goes online: no analytics, no tracking, no downloads from anywhere else. Turn off **Options > Check for Updates Automatically**, and Airband makes no connections unless you click **Check for Updates…**
* **No recording.** The microphone permission exists only for Instant Mic. Turn Instant Mic off and Airband stops using the mic.
* **No Bluetooth permission.** It identifies blocking accessories from macOS's device registry, not by scanning Bluetooth.
* **A signing certificate that never leaves your Mac.** The installer creates one self-signed certificate in its own keychain (`~/Library/Keychains/airband-signing.keychain-db`) and signs each build with it. That keeps macOS from asking for microphone access again after every update. Remove it with `security delete-keychain ~/Library/Keychains/airband-signing.keychain-db`.
* **Nothing saved except your settings.** Settings live in macOS preferences. The event log lives in memory and disappears when you quit.

## Install

There are two ways in. Pick one.

* **Download (quickest):** grab **Airband.dmg** from the [latest release](https://github.com/Limpingg/Airband/releases/latest), drag Airband into Applications and open it. macOS blocks the first launch because the app isn't signed by Apple: go to **System Settings > Privacy & Security**, scroll down and click **Open Anyway**. Downloaded builds don't update themselves.
* **Build from source (recommended):** a few Terminal commands, below. You get silent automatic updates.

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

This checks your Mac, builds the app on your machine (about a minute), copies it to your Applications folder and opens it. You don't need the full Xcode app.

> **"Your Command Line Tools are too old":** open System Settings > General > Software Update, install the Command Line Tools update it lists, then run the command again.

### Step 3: set it up

The first time it opens, a **Setup Guide** walks you through connecting your AirPods, allowing the microphone and picking a mode. You can reopen it any time from **Options > Setup Guide…**

If macOS says the app "can't be opened," open your Applications folder, right click Airband, choose **Open**, and confirm. This happens because the app is signed on your own Mac and not by Apple.

## Modes and battery

Holding High Stereo uses more AirPods battery than normal audio. Instant Mic adds almost nothing on top. In an idle test on AirPods Pro 3 with noise cancelling on:

<img src="Resources/diagram-battery.svg" alt="Idle battery drain on AirPods Pro 3 with ANC: Normal Audio 9.7%/hr, High Stereo 14.0%/hr, High Stereo plus Instant Mic 13.6%/hr" width="680" />

Pick a preset under **Mode** in the menu:

* **Balanced (default):** mic ready in under 100 ms at your desk. Returns to normal audio after 10 minutes away or when your Mac sleeps.
* **Always Ready:** holds High Stereo the whole time your Mac is awake. No cold starts.
* **Battery Saver:** returns to normal audio 15 minutes after you last used the mic. The first mic use after a break takes about a second, then under 100 ms while you keep using it.

**Idle Pause** under Mode sets a custom timer, and **Keep Active While Playing** holds High Stereo while audio plays (up to 30 minutes, so a stuck silent browser tab can't hold it forever).

## The menu, item by item

* **Top switch:** turns Airband on or off. The line under it shows what's going on, for example "48 kHz High Stereo," "Pause audio for 48 kHz" or "No AirPods Connected."
* **Device row:** your AirPods, the current sample rate, and "Mic Ready" when Instant Mic is holding. With more than one headset connected, it becomes a picker.
* **Instant Mic (<100ms):** keeps the mic awake as described above.
* **Mode:** the presets and Idle Pause settings above.
* **Options**
  * **Auto-enable on Connect:** turns Airband on by itself when supported AirPods connect. Off by default.
  * **Pause on Sleep** and **Pause on Screen Lock:** return to normal audio at those moments.
  * **Show Rate in Menu Bar:** shows "48k," "24k" or "16k" next to the icon.
  * **Launch at Login:** starts Airband when you log in. Keep the app in your Applications folder for this to work.
  * **Setup Guide…:** reopens the first run walkthrough.
  * **Check for Updates…, Check for Updates Automatically, Install Updates Automatically:** see Updates below.
  * **Diagnostics:** device details, the app version, and **Copy Event Log** / **Clear Event Log** for troubleshooting.
* **Quit Airband:** returns your AirPods to normal audio and quits.

Airband also ships in Turkish and Simplified Chinese, following your Mac's language settings.

## Known limitations

These come from AirPods firmware or macOS, not from Airband:

* **Stem squeeze changes meaning.** While High Stereo is on, one squeeze mutes/unmutes the mic (with a chime) instead of play/pause.
* **Sound is tuned a little differently.** Bass sounds lighter, and macOS turns off Spatial Audio in this mode.
* **Bluetooth keyboards, mice and controllers** block High Stereo while connected. Airband tells you which one.

## Updates

Airband updates itself quietly, with no windows or popups:

1. A minute after launch and every 6 hours, it checks this repo for new changes.
2. When it finds some, it pulls them and rebuilds the app on your Mac in the background while Airband keeps running. If anything fails, nothing gets replaced.
3. It waits for a moment when a restart won't interrupt you: Airband is off, or nothing is playing and you've been away from your keyboard and mouse for 5 minutes.
4. It quits, swaps in the new version and reopens. Your AirPods drop back to normal audio for about 2 seconds.

Every step is written to `~/Library/Logs/Airband/update.log`. To approve updates yourself, turn off **Options > Install Updates Automatically**. A dot then appears on the menu bar icon when an update is waiting, and an **Update Available** row shows at the top of the menu.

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
4. Optional, to remove the signing certificate: `security delete-keychain ~/Library/Keychains/airband-signing.keychain-db`

## How this version differs from the original

This is a fork of [Airband by kaeden.codes](https://tangled.org/kaeden.codes/airband), released under the MIT license (see [LICENSE](LICENSE)). It tracks the original's features and fixes. Changes:

* Replaced the original's Sparkle updater (signed downloads from the original author) with one that pulls source code from this repo and builds it on your Mac.
* Builds and signs on your own Mac with the Command Line Tools alone, through a one-command installer.
* Runs outside the App Sandbox so the updater can run git. Build with `SANDBOX=1` to get the sandbox back without updates.
* Idle detection counts every kind of input (drags, middle clicks, trackpad gestures), and High Stereo comes back within about 3 seconds after an idle pause.
* Auto-enable on Connect no longer turns Airband back on at every launch when you'd switched it off.
* A different app ID (`com.nicolasaustin.airband-local`), so it never gets confused with the original.

Inspired by [Superwhisper Pods](https://github.com/superultrainc/pods), which solves the same problem on Linux.

## For developers

```sh
./scripts/build-app.sh               # builds dist/Airband.app without installing
SANDBOX=1 ./scripts/build-app.sh     # App Sandbox build, macOS blocks all network access (updates stop working)
swift test                           # needs the full Xcode app for XCTest
```

Technical details are in [docs/how-it-works.md](docs/how-it-works.md).
