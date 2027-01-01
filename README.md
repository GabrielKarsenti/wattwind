# Wattwind

Battery use by app, what the Mac is doing, and fan control, all in the menu bar. For macOS 14 and later.

Wattwind is a changed and extended version of [OpenMacBattery](https://github.com/MuratDugan/openmacbattery) by Murat Dugan. Gabriel Karsenti changed it in December 2026. The [list of changes](#changed-from-openmacbattery) is below. Both are free software under the [AGPL-3.0](LICENSE).

## What it does

**Battery.** Which app used how much of the battery, over the last hour up to the last 30 days. Also the time left, live watts, battery health, sleep, and what the display's brightness costs.

**Activity.** Load, CPU (fast and efficiency cores), GPU, memory, swap, heat, fans, power, network and disk, once a minute for 90 days. It lists the apps using the most of each, and every time the Mac was overloaded.

**Fans.** Automatic, full speed, a set speed or a speed that follows a temperature, for each fan or both together. Speeds can be saved as presets. The Fans page shows how long they ran, how fast, how hot the Mac was and which apps were using the most.

**Display.** Brightness for each display, darker than the lowest step, and extra brightness up to 200% on a display that can do HDR. On a MacBook Pro whose Apple logo has a light, also how bright that is. Swoop shows the same level, because macOS keeps it.

Everything can be done from the menu bar. The window is for looking at the history.

## Install

There is no download yet. To build it, install the Xcode Command Line Tools (`xcode-select --install`) and run this in the project's folder:

```bash
./scripts/make-app.sh --install
```

It builds the app, puts it in Applications and opens it. Turn on background tracking when it asks. The first readings come within two minutes.

The app isn't notarized by Apple. A copy built on another Mac has to be allowed once under System Settings, Privacy & Security.

## How it works

| Part | What it does |
| --- | --- |
| Collector | A small program that runs in the background as you. Once a minute it reads everything in one pass and writes it to a database on this Mac. It keeps running when the window is closed. |
| App | The menu bar and the window. It only reads the database, apart from the live numbers it shows while it is open. |
| Fan helper | Fan speeds can only be changed by an administrator, so a small helper does that. macOS asks for your password to install it. It is optional, and it only runs while a speed is being held. |

The fan helper takes orders only from the person logged in. It keeps every speed within the fan's own limits, runs the fans at full speed when the processor averages 95 °C, and gives them back to macOS when Wattwind quits or stops answering.

## Privacy

- Nothing leaves the Mac. The one connection in the code is a local socket between the app and the fan helper.
- The database is `~/Library/Application Support/Wattwind/data.db`. Only you can read it. It records which apps ran and when, so don't share it.
- Wattwind records each program's name, where it is on the disk, and its numbers. It doesn't record window titles, documents or what you type.

## How long readings are kept

| Readings | Kept |
| --- | --- |
| Battery use by app, every minute | 7 days |
| Battery use by app, every hour | 180 days |
| Activity, every minute | 90 days |

## In Terminal

The command is inside the app, at `/Applications/Wattwind.app/Contents/Resources/wattwind`.

```bash
wattwind top --since 24h            # apps that used the most
wattwind app Safari --since 7d      # one app over time
wattwind export --format csv --since 30d > battery.csv
wattwind stats                      # how much is recorded
wattwind daemon status              # is the collector running
wattwind activity log ~/Notes/Mac   # also write the activity as Markdown pages, every 5 minutes
wattwind activity log --off
```

## Limits

- Battery use by app is an estimate. Apple doesn't document the energy counter it comes from, so trust the order and the shares more than the exact numbers.
- An app that runs for less than a minute can be missed.
- Some of what belongs to macOS can't be read without administrator rights.
- Fan control was written for Apple silicon and has been tried on one Mac, a 16-inch MacBook Pro with an M1 Max.
- Extra brightness uses the display's HDR range, so it costs battery and heat, and macOS can lower it. It waits while the Mac is hot, the lid is closed or another app such as Vivid does the same. How bright the screen really gets was not measured.
- The logo uses a private part of macOS 27, so an update may end it. macOS limits it by the light in the room and looks again only when that light changes or the screen wakes, so a first change can take a while to show.
- Temperatures, GPU, power and heat depend on what the Mac reports. A dash means there was no reading.

## Remove it

Turn off fan control in the menu bar first, under Options. Then:

```bash
/Applications/Wattwind.app/Contents/Resources/wattwind daemon uninstall
```

Move Wattwind to the Trash. To delete the history too, delete `~/Library/Application Support/Wattwind`.

## Changed from OpenMacBattery

- A new name, app identifier and data folder, so both can be installed side by side
- Fan control and temperatures
- Activity for the whole Mac, measured by the same collector in the same pass
- A new menu bar panel that holds every control
- Dimming the display on battery, and what brightness costs
- A slider for macOS's own charge limit, from 80 to 100%
- Extra brightness up to 200%, and the brightness of the Apple logo on the lid
- One background collector that runs once a minute on the minute

## License

[AGPL-3.0](LICENSE). You can use, change and share it. If you share a changed version, share its source under the same license and keep the credits. It comes with no warranty.
