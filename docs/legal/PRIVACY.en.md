# Supernova Privacy Policy

**Version of 13 December 2026** · [Русская версия](PRIVACY.ru.md)

> ⚠️ This is a template prepared without a lawyer. Have it reviewed by a lawyer familiar with the law of the Republic of Kazakhstan (and the GDPR, if you distribute in the EU) before commercial distribution or use in an organisation. If the Russian and English versions differ, the Russian version prevails.

## 1. In short

- **The developer of Supernova receives none of your data.** The program has no analytics, ads, trackers, telemetry or accounts. There is no website setting cookies.
- Everything Supernova learns about the computer (disks, apps, errors, logs) **stays on that computer**.
- Data leaves the computer **only when you turn on a feature that needs it**: sending a report, the Telegram bot, network maintenance. Section 4 lists exactly where it goes.

## 2. Who is responsible

Supernova is developed by Albert Krasnov (the "Developer"), Republic of Kazakhstan.
Contact for data questions: [rossofrost98@gmail.com](mailto:rossofrost98@gmail.com) or Issues on the [program page](https://github.com/rossofrost98-lgtm/syswell/issues).

The Developer is **not the controller or processor** of personal data processed by Supernova on your computer, because the Developer never receives or stores it.

If an organisation (a school, an office) uses Supernova and its IT person turns on network maintenance, screenshots, reports or the Telegram bot, **that organisation is the owner/operator (controller) of that data** under Kazakhstan Law No. 94-V "On Personal Data and Their Protection" of 21 May 2013 and, where applicable, the GDPR — not the Developer. The organisation informs its staff and students and obtains consent where required (see section 8).

## 3. What is stored on your computer

| What | Where | Why |
|---|---|---|
| Settings (theme, language, schedule, enabled features) | `%LOCALAPPDATA%\Supernova`, or the `Supernova_Data` folder next to the Portable version | to remember your choices |
| Action logs, check reports, registry backups | same place | so you can review and undo changes |
| Telegram bot token and network maintenance password | in settings, encrypted (Windows DPAPI: only the same Windows account can decrypt) | so you don't retype them |
| Problem reports, reports and inventory from other PCs (only on the "main" PC during network maintenance) | `%ProgramData%\Supernova` and the settings folder | so the IT person can see PC status |
| Screenshots of other PCs (only when the IT person requests them) | `Supernova\shots`, **deleted automatically after 24 hours** | "let me see your screen" support |

You can delete all of it at any time: Settings → Reset settings, and delete the folders above. Uninstalling via Settings → Apps removes the program, shortcuts, tray icon and scheduled tasks; settings folders remain and can be deleted manually.

## 4. When data leaves the computer, and where it goes

| Feature | On by default? | What is sent | To whom |
|---|---|---|---|
| Update check | yes, can be turned off in Settings → Updates | an ordinary file request: IP address, Windows version in the request header | GitHub (github.com, raw.githubusercontent.com), Microsoft |
| Internet speed test | no, only on click | an ordinary file request (IP address) | Cloudflare, OVH, Tele2 (test servers) |
| Internet and time checks | during checks | an ordinary request (IP address) | Microsoft, Google, Yandex, Cloudflare (1.1.1.1) |
| Installing and updating apps | no, only on click | a request to the app catalog | Microsoft (winget) and app vendors' sites |
| Driver downloads | no, only on click | device model (VEN/DEV code) | Microsoft Update Catalog, PC makers' sites |
| "Report a problem" (tray icon) | the tray icon is off by default; reports are sent only on click | PC name, Windows user name, your text, a short diagnosis, **a screenshot only if you tick the box yourself** | your organisation's "main" PC on the local network and/or its Telegram chat |
| Telegram bot | no | PC status reports, command replies, screenshots on request | Telegram (api.telegram.org), to the chat configured by the program's user |
| Network maintenance | no | admin login and password (to connect), report, app list, hardware details, BitLocker recovery keys | the "main" PC on your local network. Nothing to the Developer |

Third-party services (GitHub, Microsoft, Telegram, Cloudflare and others) handle requests under their own policies; Supernova sends them nothing beyond an ordinary network request and what the table lists.

## 5. Cookies

Supernova is a Windows program, not a website. It **does not use cookies** or similar tracking. A separate cookie policy is not needed. If Supernova ever gets a website with analytics, this policy will be updated before that is switched on.

## 6. Your rights

Under Kazakhstan Law No. 94-V (Article 24) and, if you are in the EU, the GDPR (Articles 15–22), you may learn what data about you is processed, correct or delete it, withdraw consent, object to processing, and complain to the supervisory authority (in Kazakhstan, the Ministry of Artificial Intelligence and Digital Development or its successor; in the EU, the authority of your country).

Because the Developer does not receive your data, you exercise most of these rights yourself (by deleting the files in section 3) or through the organisation that maintains your computer. Otherwise, write to the Developer (section 2); we answer within 30 days.

## 7. Children

Supernova is often used in schools. It does not collect children's data for the Developer. If a school enables the features in section 4 on student PCs, the school is responsible for informing students and their parents or guardians.

## 8. For organisations (schools, offices)

If you enable network maintenance, screenshots, "Report a problem" or the Telegram bot on other people's workstations:

1. Inform staff and students in writing (an order, a notice, a clause in the computer-use rules) that IT staff may maintain PCs remotely, see the list of installed apps and **take screenshots**. Supernova shows an on-screen notice when a screenshot is taken, but that alone is not enough.
2. Do not take screenshots without a work reason. They are kept for 24 hours and deleted automatically; do not copy them elsewhere.
3. Treat BitLocker keys and admin passwords as confidential.
4. If you use the Telegram bot, remember that the data passes through Telegram's servers outside Kazakhstan (a cross-border transfer).

## 9. Security

Passwords and tokens are stored encrypted with Windows tools. Updates are installed only if signed with the Developer's key. The program asks for administrator rights only for actions that need them, and creates a restore point before major changes (this can be turned off in settings).

## 10. Changes

A new version is published in this file with a new date. Significant changes are announced in the "What's new" window after an update.
