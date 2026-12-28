# Paperwall guide

[Back to the README](../README.md) · [简体中文](../README.zh-CN.md)

## Folders and cards

Add a folder with `⌘O`. Paperwall looks through it for HTML pages, images, GIFs and videos (MP4, MOV, M4V).

- Eight or more images side by side become one set card. GIFs and videos always get their own.
- Identical files share one card. Pages with the same title become versions of one card, and you can switch between them when it's open.
- Images and videos that belong to a web page stay with the page.
- Folders that hold a code project (`.git`, `package.json` and similar) are skipped.
- A card's date comes from the date in its file or folder name. Without one, it's the date the file last changed.

To leave the images out of a folder, right-click it in the sidebar and turn off **Include Images and Videos**.

## Import

Drag files onto the wall, press `⌘V`, or choose them with `⌘I`. Files are copied to `~/Documents/Paperwall`, which you can change in Settings, and a page brings its images along. Dropping a folder adds it where it is.

## Tags, favorites and categories

- A category says what an item is, and each item has one. Tags are your own marks, and an item can have many.
- Type `Clients/Acme` as a tag name to make both at once, or right-click a tag and choose **New Tag Inside…**.
- Deleting a tag deletes the tags inside it. Items stay on the wall.
- Renaming a tag or category to a name that exists merges the two.
- In **Settings**, list the keywords for a category. New pages are matched by title and folder name. [rules.example.json](rules.example.json) shows how they're stored.

Titles and categories you set by hand are never replaced by a scan or an AI.

## Connect AI tools

**Settings › AI** lists the tools on this Mac. Paperwall adds or removes only its own `paperwall` entry in their settings, and keeps a `.paperwall-backup` copy beside the file.

Other tools that run a local MCP server can use this:

```json
{
  "mcpServers": {
    "paperwall": { "command": "/Applications/Paperwall.app/Contents/Helpers/paperwall-mcp" }
  }
}
```

Tools that only take an address can use `http://127.0.0.1:8377/mcp` with the key shown in Settings. It's off by default, read only, and works while Paperwall is open. AI services that run in the cloud can't reach it.

To install the skill for Claude Code:

```sh
mkdir -p ~/.claude/skills && cp -R skill/paperwall ~/.claude/skills/
```

## Send to another Mac

Both Macs need Paperwall 1.2 or later. When they're close, turning on Wi-Fi is enough; they don't have to be on the same network.

1. On the receiving Mac, choose **File › Receive from Nearby Mac…** and turn on receiving.
2. On the other Mac, pick some cards and send them. To send a whole tag, category or folder, right-click it.
3. The first time, both Macs show the same six digits. Compare them and confirm on each side.

Titles, notes, categories and tags go along, and favorites don't. Items the other Mac already has are skipped, so sending again only adds what's new. This isn't a two-way sync.

**When the Macs are far apart,** both need to be on the same VPN, such as Tailscale. On the receiving Mac, open **Settings › Nearby**, allow other networks and copy the address. On the other Mac, choose to connect by address. The port is 8378.

If the other Mac doesn't appear, check **System Settings › Privacy & Security › Local Network** on both.

## Where things are kept

`~/Library/Application Support/Paperwall/` holds the index (`library.sqlite`), covers, category rules (`rules.json`) and connection keys. Quit Paperwall and delete that folder to start over. Your own files aren't affected.
