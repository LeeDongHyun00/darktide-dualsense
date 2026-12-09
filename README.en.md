# Darktide DualSense

[![한국어](https://img.shields.io/badge/언어-한국어-lightgrey?style=for-the-badge)](README.md)
[![English](https://img.shields.io/badge/Language-English-blue?style=for-the-badge)](README.en.md)

An open-source mod that brings the PS5 version's DualSense features (adaptive triggers, haptic feedback) to the PC (Steam) version of Warhammer 40,000: Darktide.

> **Status: design phase.** There is no installable release yet.

## Goals

| Stage | Scope | Connection |
|---|---|---|
| Stage 1 | Adaptive triggers: per-weapon resistance, firing vibration, chain weapon revving, low-ammo feedback | USB |
| Stage 2 | Grip haptics | USB |
| Stage 3 | Wireless support | Bluetooth |

## Principles

- No game code or assets are stored in this repository.
- Output only. The mod never changes game state, progression, or anything other players see.
- The Stage 1 release is Lua files only. No executables, DLLs, or administrator rights.
- When a game update breaks a feature, that feature turns itself off instead of crashing the game.

## Requirements (planned)

- Darktide, Steam version
- [Darktide Mod Loader](https://github.com/Darktide-Mod-Framework/Darktide-Mod-Loader) and [Darktide Mod Framework](https://github.com/Darktide-Mod-Framework/Darktide-Mod-Framework)
- A DualSense controller (USB for Stage 1)

## License

To be released under the MIT License.

This project is not affiliated with Fatshark or Sony Interactive Entertainment. Warhammer 40,000: Darktide is a trademark of Fatshark and Games Workshop. DualSense is a trademark of Sony Interactive Entertainment.
