<p align="center">
  <img src="docs/images/banner.png" width="100%" alt="Paperwall. Everything you've saved, on one wall.">
</p>

<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <a href="#get-paperwall"><strong>Download for Mac</strong></a> ·
  <a href="#connect-your-ai">Connect your AI</a> ·
  <a href="docs/GUIDE.md">Guide</a> ·
  <a href="#build-from-source">Build from source</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/wall-dark.png">
  <img src="docs/images/wall-light.png" alt="A wall of web pages, posters, GIFs and videos in Paperwall">
</picture>

Paperwall is a free, open-source Mac app for the HTML pages, images, GIFs and videos scattered across your folders. It shows them all as one photo wall, finds them by the words inside, and lets your AI tools look things up through a built-in MCP server. Your files stay where they are. No account and no telemetry.

## What it does

- **Shows real covers.** Web pages appear as they look, not as file icons. Eight or more images in a folder become one set, and copies of the same file become one card.
- **Searches what's inside.** Titles, page text, and the words in images and video frames. Text recognition runs on your Mac.
- **Opens in tabs.** Keep several pages, images and videos open and switch between them. Pages keep their place.
- **Tags inside tags.** Nest them like folders. Opening a tag shows everything in the tags inside it, and you can drag cards onto a tag to add it.
- **Files new pages for you.** Set a category and its keywords once, and matching pages go there.
- **Keeps up.** New and changed files in your folders appear while the app is open.
- **Exports a selection.** Original files, with the images and styles a page needs, or one PDF each.
- **Sends to another Mac.** End-to-end encrypted, directly between two Macs, with no server in between.

The app is in English and Simplified Chinese.

<table>
  <tr>
    <td width="50%"><img src="docs/images/tags.png" alt="A tag open on the wall, with the tags inside it along the top"></td>
    <td width="50%"><img src="docs/images/tabs.png" alt="A recipe page open in a tab, next to other tabs"></td>
  </tr>
  <tr>
    <td>Step into a tag as you would a folder.</td>
    <td>Keep pages, images and videos open side by side.</td>
  </tr>
</table>

## Get Paperwall

**Requires macOS 26 and Apple silicon.** Download `Paperwall-1.3.dmg` from [Releases](https://github.com/kafka000/paperwall/releases/latest), open it and drag Paperwall to Applications.

> [!IMPORTANT]
> **The download isn't notarized by Apple,** so macOS blocks it the first time. After trying to open it once, go to **System Settings › Privacy & Security** and choose **Open Anyway**. You can compare the file with `SHA256SUMS.txt` in the release first, or [build it yourself](#build-from-source).

## Try it in a minute

1. Choose a folder in the welcome window. Paperwall reads it and makes the covers.
2. Search for a word you remember from a page or a picture.
3. Double-click a card to open it in a tab. Press `Esc` to go back to the wall.
4. Point at a card and click the star or the tag.

No material at hand? `python3 scripts/demo.py ~/Desktop/Studio` makes the sample folder from these screenshots. It needs Pillow and ffmpeg.

| Shortcut | |
| --- | --- |
| `⌘F` | Search |
| `Space` | Open the selected card |
| `⌃Tab` | Next tab |
| `⌘1` | Back to the wall |
| `⌘D` | Add to or remove from Favorites |
| `⌘ Click`, `⇧ Click` | Pick several cards |

## Connect your AI

Open **Settings › AI** and choose what each tool may do. Paperwall sets up Claude, Claude Code, Cursor, Codex and Gemini CLI for you, and saves a backup of their settings file first.

| Access | What the AI can do |
| --- | --- |
| Read only | Search and read |
| Full access | Also categorize, tag, scan, export, and open items in the app |

Then ask for things the way you remember them: *"Find the travel plan with the night trains"* or *"File everything new since Monday."* The [skill](skill/paperwall/SKILL.md) teaches Claude Code how to work with your wall.

For tools that take an address instead, turn on the local address in the same place. It listens on this Mac only and needs a key. See the [guide](docs/GUIDE.md#connect-ai-tools).

## Your files and your privacy

- Paperwall never moves, changes or deletes your files. It keeps its own index in `~/Library/Application Support/Paperwall`.
- Nothing leaves your Mac until you send it to another Mac, or connect an AI tool. **An AI tool that reads your wall may send what it reads to its own service.**
- Hidden items never show up in an AI's search results.
- Receiving from other Macs is off until you turn it on.

Read [SECURITY.md](SECURITY.md) for how connections are protected and how to report a problem.

## Build from source

You need macOS 26, Apple silicon, and Xcode with Swift 6.2.3 or later.

```sh
git clone https://github.com/kafka000/paperwall.git
cd paperwall
scripts/build.sh --install
```

`--dmg` makes the installer instead. `swift test` runs the tests. [CONTRIBUTING.md](CONTRIBUTING.md) explains how the code is laid out.

## What hasn't been tested

- Sending between two physical Macs. It has been tested between two copies on one Mac.
- The downloaded app on a Mac other than the one it was built on.
- Intel Macs and versions before macOS 26 aren't supported.

[Changelog](CHANGELOG.md) · [Guide](docs/GUIDE.md) · [Report a bug](https://github.com/kafka000/paperwall/issues)

Paperwall is released under the [MIT license](LICENSE). It uses the [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk) and [SwiftNIO](https://github.com/apple/swift-nio). See [third-party notices](THIRD_PARTY.md).
