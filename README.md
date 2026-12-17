<h1 align="center">OpenDive</h1>

<p align="center">
<b>A desktop widget that runs a phrase on this computer.</b>
</p>

<p align="center">
  <a href="https://ziglang.org/download/"><img alt="Zig 0.16.0" src="https://img.shields.io/badge/zig-0.16.0-f7a41d.svg" /></a>
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#features">Features</a> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="#usage">Usage</a> ·
  <a href="#build-from-source">Build from source</a> ·
  <a href="#security">Security</a>
</p>

```text
label Hello
open downloads
open Safari
scroll down
zoom in
press the left arrow key
type Hello
show numbers
click 2
point to the Search button
screenshot
```

## Install

OpenDive needs Zig 0.16.0. It runs on macOS 13 or later, Windows, and Linux with an X11 session.

```bash
zig build run
```

## Features

- A built-in phrase runs on this Mac.
- Any other request becomes a plan of up to eight screen actions from the Claude CLI, with its tools turned off.
- Typing or a shortcut in that plan waits for Allow. Opening, scrolling, and labels in that plan run directly.
- `OPENDIVE_AGENT` selects another executable that accepts the same print-mode flags as the Claude CLI.

## Quick start

Control–Space shows the bar. On macOS, when the system asks, turn that permission on and try the phrase again.

**Show or hide.** Control–Space

**Move.** Drag the bar.

**Hide.** Escape.

**Quit.** Quit OpenDive, in the OpenDive menu.

**macOS Accessibility, for scrolling, clicking, typing, numbering, and pointing.** System Settings → Privacy & Security → Accessibility

**macOS Screen Recording, for `screenshot`.** System Settings → Privacy & Security → Screen Recording

**macOS microphone and Speech Recognition.** System Settings → Privacy & Security → Microphone, and Speech Recognition

**Windows and Linux.** The same bar runs there. Linux uses an X11 session. Wayland by itself is not supported in this build. Speech recognition in this build is on macOS, so type the phrase on the other two.

## Usage

Focus the window before you show the bar. Scroll follows the pointer. Typing and shortcuts go to the app that was in front.

| Name | What it does |
| --- | --- |
| `label Hello` | Shows that text on screen for 7 seconds. |
| `a little more` | Repeats the last successful scroll, a shorter distance, within 15 seconds. |
| `click 2` | Asks first. Allow activates that control. Cancel sends nothing, including Return while Cancel is focused. A moved control is not clicked. |
| `hide numbers` | Clears the marks. `show numbers` marks up to 48 named controls for 20 seconds. |
| `point to the Search button` | Marks one control when exactly one name matches. |
| `screenshot` | Copies the primary display to the clipboard. |
| `record 3` | Recognized. Recording is not in this build. |

Opening an app or a folder needs no extra permission.

Open Desktop, Downloads, Documents, Pictures, or Videos, and Calendar, Mail, Calculator, Notes, Finder, Safari, System Settings, Music, Photo Booth, Spotify, Chrome, Slack, or TextEdit.

Hey OpenDive, Hey Opensky, and please can surround a phrase.

`打开 Chrome` and `按向左键` run as typed phrases.

The microphone button listens on macOS. Speech is recognized on this Mac when it can be. On Windows and Linux, type the phrase.

A phrase OpenDive does not know needs the Claude CLI, installed and signed in.

## Build from source

From a checkout of this repo, these tasks write the app and run the tests.

| Task | Description |
| --- | --- |
| `zig build` | Write `zig-out/OpenDive.app` and `zig-out/bin/opendive`. |
| `zig build test` | Run the command tests. |

## Security

A request OpenDive does not know is sent to the Claude CLI, so use a phrase from the sample when those words must stay on this computer.
