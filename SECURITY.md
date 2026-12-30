# Security

Lidward runs a small service as root and updates itself, so please report anything that weakens either one.

**Report privately** through [GitHub's security form](https://github.com/jukqaz/lidward/security/advisories/new), in English or Korean. Don't open a public issue. Say which version you used, what an attacker needs, and how to repeat it. Leave out passwords and other people's data.

Only the [latest release](https://github.com/jukqaz/lidward/releases/latest) gets fixes, always as a new version. The fix and your name, if you want it there, appear in the release notes and an advisory.

Most useful are ways to:

- make the service run or write something that the user didn't choose
- control the service from another user's account
- install an update that isn't signed with the key built into the app
- see the desktop after opening the lid although **Lock on opening** is on and macOS requires the password immediately

A closed Mac that stays on without being locked is documented in the [README](README.md#turn-it-on), and that the app isn't notarized by Apple [as well](README.md#install).
