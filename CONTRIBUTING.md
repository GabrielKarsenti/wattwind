# Working on Wattwind

## Build

```bash
./scripts/make-app.sh             # makes build/Wattwind.app
./scripts/make-app.sh --install   # also puts it in Applications
```

## Check

```bash
for check in scripts/check-*.sh; do "$check"; done
```

Each one builds a small part by itself and tests it. The fan checks use pretend fans, so they never touch the real ones. `swift test` needs the full Xcode.

## Where things are

| Folder | What is in it |
| --- | --- |
| `Sources/WattwindApp` | The menu bar and the window |
| `Sources/WattwindCore` | The collector, the database and what reads it |
| `Sources/CActivity` | One reading of the whole Mac, in C |
| `Sources/FanKit`, `Sources/CFanHardware` | Fan rules, and reading and setting the fans |
| `Sources/WattwindFanHelper` | The helper that runs as an administrator |
| `Sources/Wattwind` | The `wattwind` command |

## Translations

The battery part is in 8 languages, in `Sources/WattwindApp/Resources`. Fans and activity are in English only so far. Change the right side of each line, never the left, and keep marks such as `%lld` and `%@`.

A new language also has to be added to `CFBundleLocalizations` in `scripts/make-app.sh` and to `AppLanguages.supported` in `Sources/WattwindApp/LanguageMenu.swift`.

## License

Changes are shared under the [AGPL-3.0](LICENSE), like the rest.
