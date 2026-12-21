<p align="center"><a href="https://rossofrost98-lgtm.github.io/syswell/en/"><img src="https://img.shields.io/badge/Website-rossofrost98--lgtm.github.io%2Fsyswell-22E07A?style=for-the-badge&logo=googlechrome&logoColor=white" alt="Supernova website"></a></p>

<p align="center"><a href="README.md">Русский</a> · <b>English</b></p>

<p align="center"><img src="docs/en/01_cover.jpg" alt="Cover: Supernova Engine logo and the main window with a computer score of 97 out of 100" width="100%"></p>

<h1 align="center">Supernova Engine</h1>
<p align="center"><b>Advanced System Optimization &amp; Repair</b><br>An assistant that finds and fixes Windows 10 / 11 problems by itself.<br>Plain language, no command line.</p>

<p align="center">
  <a href="https://raw.githubusercontent.com/rossofrost98-lgtm/syswell/main/release/setup_supernova.exe"><img src="https://img.shields.io/badge/Download-setup__supernova.exe-3DDC84?style=for-the-badge" alt="Download installer"></a>
  <a href="https://raw.githubusercontent.com/rossofrost98-lgtm/syswell/main/release/Supernova.exe"><img src="https://img.shields.io/badge/Portable-Supernova.exe-1E3328?style=for-the-badge" alt="Download Supernova.exe"></a>
</p>
<p align="center">
  <img src="https://img.shields.io/badge/version-3.0.0-3DDC84" alt="version 3.0.0">
  <img src="https://img.shields.io/badge/Windows-10%20%7C%2011-0078D4" alt="Windows 10 | 11">
  <img src="https://img.shields.io/badge/languages-RU%20%7C%20KZ%20%7C%20EN-555" alt="RU KZ EN">
</p>

## Download

| File | What it is |
|---|---|
| [**setup_supernova.exe**](https://raw.githubusercontent.com/rossofrost98-lgtm/syswell/main/release/setup_supernova.exe) | Installs on the PC with shortcuts; uninstall from “Apps”. |
| [**Supernova.exe**](https://raw.githubusercontent.com/rossofrost98-lgtm/syswell/main/release/Supernova.exe) | Runs without installing, for example from a USB stick. |
| [**Supernova_Portable.exe**](https://raw.githubusercontent.com/rossofrost98-lgtm/syswell/main/release/Supernova_Portable.exe) | Portable for USB drives: settings and data stay in the Supernova_Data folder next to the program, nothing is left on the PC. |
| [**Supernova_Recovery.zip**](https://raw.githubusercontent.com/rossofrost98-lgtm/syswell/main/release/Supernova_Recovery.zip) | **Boot from USB when Windows won’t start.** Supernova Recovery bootable stick: a window with a “Repair automatically” button, boot, disk and system-file repair, file rescue. How to build it is below. |
| [Previous version 3.1.9](release/3.1.9/) | [Supernova.exe](https://raw.githubusercontent.com/rossofrost98-lgtm/syswell/main/release/3.1.9/Supernova.exe), [Supernova_Portable.exe](https://raw.githubusercontent.com/rossofrost98-lgtm/syswell/main/release/3.1.9/Supernova_Portable.exe) and [setup_supernova.exe](https://raw.githubusercontent.com/rossofrost98-lgtm/syswell/main/release/3.1.9/setup_supernova.exe). |

> If Windows shows the blue “Windows protected your PC” window (SmartScreen), click **“More info”**, then **“Run anyway”**. Windows does this for any new program without a paid code-signing certificate; you only need to do it once.

The whole presentation as one file: [Supernova_3.0_presentation.pdf](docs/Supernova_3.0_presentation.pdf)

## Supernova Recovery: boot from USB

When Windows won’t start, the broken PC boots from the Supernova Recovery stick and a window with a “Repair automatically” button opens right away. It repairs the boot loader, checks the disk, restores system files (SFC and DISM) without starting Windows, undoes stuck updates and rescues personal files to the stick.

1. Download [Supernova_Recovery.zip](https://raw.githubusercontent.com/rossofrost98-lgtm/syswell/main/release/Supernova_Recovery.zip) and unpack it (or in the app: “Startup recovery” → “Create Supernova Recovery”).
2. On a working PC run `make_usb.cmd` as administrator. In 10–20 minutes `Supernova_Recovery.iso` appears on the desktop (Microsoft Windows ADK installs itself).
3. Copy the ISO to a [Ventoy](https://www.ventoy.net) stick or write it with [Rufus](https://rufus.ie).
4. Boot the broken PC from the stick (F12, F11, F8 or Esc at power-on).

More: “КАК ПОЛЬЗОВАТЬСЯ.txt” in the archive (Russian) and [on the website](https://rossofrost98-lgtm.github.io/syswell/en/#recovery).

## What's new in 3.2.0

- «Flashed firmware?» button (Pro > Printers): checks whether the printer runs modified firmware that works without cartridge chips. A network printer is queried automatically (FIX mark in the firmware version, whether the cartridge chip is seen); for a USB printer it shows how to check with the configuration report.

## What's new in 3.1.9

- «No sound, microphone or camera» wizard: restarts sound services, unmutes and turns on disabled devices, raises a too-low volume, allows camera and microphone access. Tells you if sound goes to a monitor over HDMI or speakers are not plugged in.
- «USB stick does not open» wizard: finds a stick that is not visible, fixes errors, moves the shortcut virus to quarantine and brings back files it hid. Formats nothing.
- «Recover a deleted file» (Wizards, Backups): Recycle Bin search with restore to the original place, previous folder versions, File History, OneDrive recycle bin and a deep search on the drive.

## What's new in 3.1.8

- The tray icon is no longer switched on during installation: you tick it yourself. "Stop watching" now turns it off for good.
- "Report a problem" attaches a screenshot only if you tick the box yourself.
- Terms of use and privacy policy: Settings → About, and the Legal section below.
- Tool search with arrow keys and Enter, button names for Narrator, Supernova Recovery tiles work from the keyboard.

## What's new in 3.1.7

- Time sync in Quick and Full maintenance no longer fails with "the time service is shutting down" (0x80070426): the service is kept running, sync is retried, and without internet you get a calm warning instead of an error.

## What's new in 3.1.6

- "Network drivers to a USB drive" button: on a PC with internet it downloads drivers for popular network cards and Wi-Fi from the Microsoft catalog; on a PC without network they install from the drive with one button.

## What's new in 3.1.5

- No network card driver: the check says so directly and installs the driver without internet (from Windows, a USB drive or a driver backup). If there is none, it saves the hardware ID to a file and suggests USB tethering from a phone.
- A disabled network adapter is turned back on with one button.

## What's new in 3.1.4

- Removes shortcuts of uninstalled programs from the Desktop and Start menu (in "Clean registry" and as a separate button). Everything can be restored.
- Network page: programs to install are picked with checkboxes by category, with search.

## What's new in 3.1.3

- New "PC fleet" screen (Network > "PC fleet" or Reports): all computers by room, who is online, score, disk, complaints. The ones that need attention come first.
- New "What breaks most often" window (Reports): which problems the quick check finds most often on this PC, with a fix button.
- The Telegram remote-control code now loads only when the bot is enabled. This should stop the false Windows antivirus detection.

## What's new in 3.1.2

- Checkboxes in the program-selection tables now match the app style: a rounded dark square that turns green with a checkmark when ticked. They used to be plain white Windows boxes.

## What's new in 3.1.1

- Removed the Mica background: it was almost indistinguishable from "Strict". Two backgrounds remain — "Nebula" and "Strict".
- One or two unexpected reboots in a week now show as a grey "for your information" note, not an orange warning. Orange only from three and up.
- Fixed parsing of the winget available-updates list: on newer winget the list is no longer empty.
- Faster startup: the database parse runs in the background earlier, and the category and group lists fill in faster.

## What's new in 3.1.0

- New design with two backgrounds to choose from — a living "Nebula" and a "Strict" one. Tile icons are plain, one colour, by default.
- The home page shows a "What to fix" list and an animated score ring.
- "Simple | Pro" switch in the header, Pro tools in groups, the Network page in cards.
- High contrast mode, keyboard focus frame, labels for Narrator.

## What's new in 3.0.9

- The check shows laptop battery wear.
- Startup manager shows how many seconds each program adds to Windows startup.

## What's new in 3.0.8

- Check buttons say what they do (Fix DNS, Reset network, Show errors); Fix appears only where the program really repairs something.
- If a fix did not help, a Deep repair button runs cause analysis, drivers, services and Windows file repair, each step explained.
- Event log errors are summarised by source, harmless ones are marked. Power-button shutdowns are not counted as crashes.

## What's new in 3.0.7

- When DISM or a disk check sits at one percent for a long time, the status bar shows how many minutes passed without change and explains that this is normal.

## What's new in 3.0.6

- Portable version for USB drives: Supernova_Portable.exe keeps settings, logs and cache in a Supernova_Data folder next to itself.

## What's new in 3.0.5

- Password field and drop-down lists are dark glass instead of white.

## What's new in 3.0.4

- Check results can be collapsed with the “Collapse” button.
- Thin scrollbars in the theme colour.

## What's new in 3.0.3

- The theme changes at once, no manual restart. New theme “Same as Windows”.
- After “Fix all” a clear summary: what was fixed, what is left and what to do next. The report can be saved.
- Before and after: computer score, freed disk space and, after a restart, Windows startup time.

## What's new in 3.0.2

- The old name Syswell in the Start menu and in “Apps” changes to Supernova.
- The installer is now called setup_supernova.exe and removes the old Syswell install.
- The tour is shown once to people who used Syswell too.
- Supernova opens in the mode (Simple or Pro) you closed it in.

## What's new in 3.0.1

- A 9-step tour of where everything is, in three languages. Take it again in “Help and FAQ”.
- Coloured or plain icons in one calm colour: “Settings → General → Icons”.
- The plain background now changes every open window at once.

## What's new in 3.0

- New name **Supernova** and a spark icon. Previous settings, shortcuts and scheduled tasks move over by themselves.
- Glass design: see-through cards, a score ring, live PC readings.
- Choose the background: live “Nebula” or plain, in the dark and light theme.
- Tiles coloured by meaning, every window and menu in one style, clear window buttons.
- Diagnostic results collapse; sharp text on any monitor.

## Highlights

![Slide "One big green button": the main window with the "Check computer" button and a score of 97](docs/en/02_idea.jpg)
![Slide "Check with a score out of 100": check results with "Fix" buttons next to each issue](docs/en/03_check.jpg)
![Slide "Step-by-step wizards": a list of wizards such as slow PC, no internet, printer not working, Windows not updating](docs/en/04_problem.jpg)
![Slide "Safe: everything can be undone": the "Undo changes" window with a restore point and undo of today's changes](docs/en/05_safe.jpg)
![Slide "Glass design": the main window in dark and light themes side by side](docs/en/06_design.jpg)
![Slide "Live log": the log window showing what the program is doing right now](docs/en/07_live.jpg)
![Slide "Tools by meaning and colour": tool tiles grouped by colour](docs/en/08_tools.jpg)
![Slide "Two modes": simple mode with big buttons and Pro mode with all tools](docs/en/09_modes.jpg)
![Slide "Network maintenance": a page with a list of computers and network maintenance settings](docs/en/10_net.jpg)

## Everything else

![Slide "Pro sections": the Windows repair section in Pro mode](docs/en/11_sections.jpg)
![Slide "Disks and error reference": a disk health table and a reference of Windows error codes](docs/en/12_more.jpg)
![Slide "Apps and backups": the menu for installing and removing apps and the backups menu](docs/en/13_menus.jpg)
![Slide "Settings": settings windows for theme, background, notifications and security](docs/en/14_settings.jpg)
![Slide "Supernova Recovery": the boot-time recovery and network boot window](docs/en/15_recovery.jpg)
![Slide "Three languages": the main window in Russian and in English](docs/en/16_langs.jpg)
![Slide "Get started": three ways to use it — installer, portable run and automatic updates](docs/en/17_install.jpg)

## Updates

Supernova checks for updates at start (the `release/` folder) and installs only versions signed with the developer's key. Earlier versions (Syswell) update to 3.0 by themselves. After an update, “What's new” lists every change since your previous version.

## Legal

[Terms of use](docs/legal/EULA.en.md) · [Privacy policy](docs/legal/PRIVACY.en.md) · [Font and component licences](docs/legal/THIRD_PARTY_NOTICES.md)

Supernova collects no data for the developer: no analytics, ads or cookies. Windows and BitLocker are trademarks of Microsoft; Supernova is not affiliated with Microsoft.

## Author

Author: [rossofrost98@gmail.com](mailto:rossofrost98@gmail.com)

Questions and ideas are welcome by email.
