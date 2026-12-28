# Contributing

Bug reports, translations and small fixes are welcome. For a larger change, please open an issue first.

## Before you open a pull request

```sh
swift test
scripts/check-strings.sh
```

`check-strings.sh` fails when text in the app has no Chinese translation. Translations are in `Localization/Localizable.xcstrings`, which opens in Xcode.

`scripts/build.sh --debug build/Test.app` makes a copy with its own identifier. Start it with `PAPERWALL_HOME` set to an empty folder so it doesn't touch your real library.

Use made-up material in tests, screenshots and issues. `scripts/demo.py` makes a sample folder.

## How the code is laid out

| Folder | |
| --- | --- |
| `Sources/PaperwallCore` | Index, scanning, covers, text recognition, export and transfers |
| `Sources/Paperwall` | The app, in SwiftUI |
| `Sources/paperwall-mcp` | The MCP server |
| `skill/paperwall` | The skill for Claude Code |
| `scripts` | Building, icon, sample material and text checks |

## A few rules

- Never move, change or delete a person's files.
- Titles and categories set by hand win over scans and AI.
- New ways to reach the library from outside the Mac stay off by default.
- The wall draws only the cards near the screen. Card sizes are worked out in `WallLayout.swift`, so a change to a card's text needs a matching change there.
