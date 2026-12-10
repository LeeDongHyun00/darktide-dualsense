# Notices

## Game code

Darktide DualSense ships no game files and no game assets. It runs the trigger effect code that
is already inside Warhammer 40,000: Darktide; that code stays in the game.

One file, `scripts/mods/darktide_dualsense/core/derived.lua`, restates the conditions of the
game's PS5-only trigger calls so that they can run on PC. Those conditions are the game's logic.
They belong to Fatshark, and this project's MIT license does not cover them.

This project is not affiliated with Fatshark, Games Workshop or Sony Interactive Entertainment.

## Third-party work

### TriggerEffectGenerator by John "Nielk1" Klein

`shared/effects.lua` encodes DualSense trigger effects. Its byte layouts and valid ranges follow
`ExtendInput.DataTools.DualSense.TriggerEffectGenerator.cs`
(<https://gist.github.com/Nielk1/6d54cc2c00d2201ccb8c2720ad7538db>), which is under the MIT
License:

```
MIT License

Copyright (c) 2021-2022 John "Nielk1" Klein

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
