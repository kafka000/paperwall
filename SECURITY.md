# Security and privacy

## What stays on your Mac

Paperwall reads the folders you add and keeps an index in `~/Library/Application Support/Paperwall`. The index includes file paths, page text and words recognized in images, and it isn't encrypted. Treat it as private, and don't attach it to a bug report.

There is no account, analytics or update check.

## Connections

- **AI tools** start the bundled MCP server on this Mac. You choose read only or full access for each one. What a tool does with the text it reads is up to that tool.
- **The local address** is off by default. It listens on `127.0.0.1` only, is read only, and needs a key.
- **Sending between Macs** is encrypted end to end. The first transfer needs matching digits confirmed on both Macs. Receiving is off by default. A received page can only read files in its own folder.
- While receiving is on, other Macs nearby can see your Mac's name.
- Pages open with their own scripts, as they would in a browser. Only add pages you trust.

## Report a problem

Please don't open a public issue for a security problem. Use **Security › Report a vulnerability** on this repository if it's available. Otherwise, open an issue that asks for a private contact and leaves out the details.
