# Darktide DualSense

[![한국어](https://img.shields.io/badge/언어-한국어-lightgrey?style=for-the-badge)](README.md)
[![English](https://img.shields.io/badge/Language-English-blue?style=for-the-badge)](README.en.md)

A mod that gives the PC (Steam) version of Darktide the DualSense adaptive triggers from the PS5 version. Grip haptics aren't done yet. That's the next stage.

This is a beta. I've only tried it on my own PC, and not for long, so please read "What I tested and what I didn't" first.

## How it works

The Darktide game files already contain the trigger code the PS5 version runs. This mod runs that code on PC and sends the result to a DualSense over USB. Resistance, firing vibration and the rest use the values the PS5 code picks. I didn't make up any effects of my own.

All the mod does is send trigger commands to the controller. It doesn't touch your progress or anything other players see. The download is just Lua files: no executables, no DLLs, no admin rights. If a game update changes the code the mod relies on, only the affected part switches off and the game keeps running.

## What you need

- Darktide on Steam
- [Darktide Mod Loader](https://github.com/Darktide-Mod-Framework/Darktide-Mod-Loader) and [Darktide Mod Framework (DMF)](https://github.com/Darktide-Mod-Framework/Darktide-Mod-Framework)
- A DualSense and a USB cable that carries data

Bluetooth isn't supported. If the controller is on Bluetooth, the mod says so in chat and leaves the triggers off.

## Installing

1. Install the Mod Loader and DMF first. Their repositories explain how.
2. With the game closed, unpack the zip into `Warhammer 40,000 DARKTIDE\mods`. If you now have `mods\darktide_dualsense\darktide_dualsense.mod`, it's in the right place.
3. Add a line `darktide_dualsense` at the bottom of `mods\mod_load_order.txt`.
4. After every game update, run `toggle_darktide_mods.bat` again. That's a Mod Loader thing and applies to all mods.

Start the game with the controller plugged in and chat shows "DualSense connected by USB. Adaptive triggers are on."

## Settings

The mod's options are the PS5 version's options. Melee resistance, ranged resistance, melee vibration and ranged vibration each go Off, Subtle, Strong or Full. The default is Strong, same as on PS5.

On Strong the game halves the resistance and sends vibration at 3/4. The PS5 version does exactly the same. Full isn't a big step up. When I put the values on the controller directly, Full felt only a bit stronger.

I'd turn Steam Input off for Darktide. Then the game shows PlayStation button prompts. The triggers work with it on too, you just get Xbox prompts.

Windows sound settings don't matter for the triggers, so you don't need to change anything. One thing to know, though. I run the DualSense audio in 4-channel mode and send part of the game sound to the controller, and that's how I tested. In that setup the grips buzz along with the game sound, and the buzz drowned out the lighter trigger effects for me (the shake while firing, the catch and click of the trigger). If you can't feel the triggers, try switching the controller audio to 2-channel stereo and compare.

## What I tested and what I didn't

One PC, mine: game version 1.14.0-b839638, Windows 11, USB.

I'm new to Darktide. My character is still low level, so the only weapons I had were a rifle and a shovel, and those are the only two I've used in game.

- Shovel: the melee resistance comes through.
- Rifle: in game I could barely feel the firing shake or the click. The controller did have the effects on, and with the game closed, the same values put on the controller directly were easy to feel. So I think the 4-channel grip buzz above was covering them, but I can't say that for sure yet.
- Chain weapons, plasma guns, flamers, crossbows, dual pistols and throwables: not tried in game. The tests that run the game's trigger code on PC cover these weapons and pass, but I haven't felt them in my hands.
- I haven't run it alongside any other mods. Only DMF and this mod were on.
- I don't own a PS5, so I couldn't compare side by side.

If you have those weapons, trying them and telling me how it went would help a lot. Same if you run other mods with it.

## If something's wrong

Type `/dualsense` in chat to see the mod's status. If it's working you'll see `state=running` and `pad=connected`.

For a bug report, please attach a log:

1. Turn on "Log effect changes" in the mod options.
2. Make the problem happen once, then quit the game.
3. Before starting the game again, run `collect_log.ps1` from the release:

```powershell
powershell -ExecutionPolicy Bypass -File collect_log.ps1 -Out dualsense-log.txt
```

It takes the newest Darktide console log and copies only this mod's lines plus a few kinds of engine lines that hold no account details into `dualsense-log.txt`. Nothing else is copied. Have a look at the file before you post it anyway.

Don't run `dtds_probe` (the stage 0 diagnostic mod) together with this one. Both send commands to the same controller.

## Building and testing

```powershell
powershell -ExecutionPolicy Bypass -File tools\build.ps1 -Zip
```

Assembles the mods under `dist\mods\` the way they are installed and zips them. With `-Install <Darktide folder>` it also copies them into the game's `mods` folder and adds their names to `mod_load_order.txt` (close the game first).

```powershell
luajit tools\run_tests.lua
```

Runs every test with LuaJIT 2.1. The tests that run the game's real trigger code need the path of a Darktide source mirror as an argument (the mirror is not part of this repository). `--real-pad` adds the tests that write to a DualSense on this PC's USB, and `--coverage` measures line coverage and fails the run when `mod/` and `shared/` fall under 80 % (no pad needed).

## Game code and license

No game files or assets are in this repository. The conditions of a few PS5-only calls are copied into one file, `core/derived.lua`, and that part isn't covered by this repository's license. Details and third-party notices are in [NOTICE.md](NOTICE.md). Everything else is under the [MIT License](LICENSE).

This project is not affiliated with Fatshark or Sony Interactive Entertainment. Warhammer 40,000: Darktide is a trademark of Fatshark and Games Workshop. DualSense is a trademark of Sony Interactive Entertainment.
