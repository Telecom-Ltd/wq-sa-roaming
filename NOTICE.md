# Open Source Notice / 开源声明

This project is free software licensed under the **GNU General Public
License v3.0 or later (GPL-3.0-or-later)**. See the `LICENSE` file for the
full license text. You may use, study, share and modify it under the terms
of the GPL; derivative works must be distributed under the same license
with corresponding source code available.

本项目以 **GPL-3.0-or-later** 发布，完整许可文本见 `LICENSE` 文件。

## Upstream / 上游项目

- **WQ Files** by kolbicz — https://github.com/kolbicz/WQFiles
  GPL-3.0-or-later. The SA roaming module in this repository is built into
  WQ Files at compile time; the corresponding source of WQ Files is
  available from the upstream repository above, and the SA module source
  (`WQSA.h`, `WQSA.m`) is in this repository.
- **worse_query** sandbox technique by forcequit (Taj C) —
  https://github.com/forcequitOS/worse_query — GPL-3.0-or-later.
- **hotd0g** sandbox technique by lost (@lost_fnm) — GPL-3.0-or-later,
  as credited in WQ Files.

## Changes / 本项目改动

- Added `WQSA.h` / `WQSA.m`: an SA roaming screen inside WQ Files
  (carrier-bundle symlink swap, data editing, direct Settings links),
  GPL-3.0-or-later.
- Added a GitHub Actions workflow that fetches the upstream WQ Files
  source, injects the module, builds the IPA and publishes a release.

No warranty. Use only on your own device.
不提供任何担保，只在自己的设备上使用。
