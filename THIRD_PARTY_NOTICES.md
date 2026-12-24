# Third-party notices

Tabou contains the work of other people. In the app, all license texts are in Settings → About → Open Source Licenses.

## In the app

| Component | License | Where |
|---|---|---|
| Dart and Flutter packages | MIT, BSD, Apache-2.0 | `pubspec.lock`; the texts are collected by Flutter |
| SQLite3 Multiple Ciphers | MIT, © Ulrich Telle | `assets/licenses/SQLite3MultipleCiphers.txt` |
| Kotlin, kotlinx.coroutines, AndroidX, Tink | Apache-2.0 | `assets/licenses/Apache-2.0.txt` |
| Allo font, based on Inter | OFL-1.1 | `assets/fonts/OFL.txt` |

## In the Ubuntu container app

PRoot (GPL-2.0-or-later) and talloc (LGPL-3.0-or-later) are built into one separate program that Tabou starts. Together they are under GPL-3.0-or-later. Their complete source, the changes to it and the build script are in `sandbox/`.

Ubuntu and Node.js are not part of Tabou: the phone downloads them from their official servers.

## Test data

Files in `test/confidential/fixtures/`, listed with their sources in the `README.md` there:

- dcap-qvl, MIT, Copyright (c) 2026 Phala Network
- nearai-cloud-verifier, MIT, Copyright (c) 2025 nearai-cloud
- encrypted-http-body-protocol, MIT, Copyright (c) 2025 Tinfoil, Inc.
- dstack and NVIDIA nvtrust, Apache-2.0 (`assets/licenses/Apache-2.0.txt`)

The MIT license:

```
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

## Pictures

The Niagara Falls photos in the README screenshots are CC0, from the [WordPress Photo Directory](https://wordpress.org/photos/): [1](https://wordpress.org/photos/photo/3666b1a35a/), [2](https://wordpress.org/photos/photo/527651b6b0/), [3](https://wordpress.org/photos/photo/32469028c1/), [4](https://wordpress.org/photos/photo/8306655677/).

## Names

Product names belong to their owners and only say what Tabou works with. Tabou is an independent project, not affiliated with or endorsed by any of them.
