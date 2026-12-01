# Focus

**One step at a time.** Focus is a tiny Windows app that shows only the step you're on right now, as a glossy pill floating at the top-center of your screen. Click it when you're done and the next step appears.

It was made to replace a big pinned sticky note that listed a whole workflow. That note covered too much of the screen and made it hard to see what to do *now*. Focus hides everything except the current step, with the details one hover away.

The look is a nod to the glassy, sky-and-bubbles "Frutiger Aero" style of mid-2000s Windows.

## Features

- **Current-step pill:** always on top at the top-center of the screen. It shows the step number (for example `3/8`), the step title and a thin progress bar.
  - **Click** the pill to go to the next step.
  - **Drag** it to move it. "Snap back to top-center" in the right-click menu puts it back.
- **Hover for details:** a small glass card under the pill shows that step's notes and what comes next.
- **Launcher with history:** every workflow you've made is listed with its progress, newest first. From the list you can:
  - Start, Resume or Start again
  - Edit, Copy or Delete
- **Workflow editor:**
  - A table of steps with an optional details column.
  - Move steps up and down.
  - **Paste list** turns a pasted list into steps. Bullets and numbers are stripped, and `Step | details` splits into the two columns.
- **Resizable:**
  - mouse wheel over the pill
  - the corner grip
  - the right-click Size menu
- **Colours:** Aqua, Leaf, Sunshine, Bubblegum, Grape, Graphite, or any custom colour. The text switches between light and dark to stay readable.
- **Animations:** a little pop when the step changes, and a slow soft shine that sweeps across the pill.
- **Right-click menu:**
  - back one step, skip, restart
  - colour, size, snap back to top-center
  - edit, all workflows, close
- **Own taskbar entry:** `Focus.exe` runs the app in its own process, so the taskbar shows "Focus" with its own icon, not PowerShell.
- **Saves as you go:** your progress is kept in plain JSON next to the app. Only one copy of Focus runs at a time.

## Requirements

- Windows 10 or 11
- Windows PowerShell 5.1 and .NET Framework 4.x, both built into Windows

There is nothing else to install.

## Run it

**Option A: build the exe once (recommended)**

```powershell
powershell -ExecutionPolicy Bypass -File .\build.ps1
.\Focus.exe
```

`build.ps1` compiles `src\Focus.cs` with the C# compiler that ships with Windows and embeds `focus.ico`. If the icon is missing, it regenerates it first with `tools\make_icon.ps1`.

**Option B: run the script directly**

```powershell
powershell -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File .\focus.ps1
```

This works the same, but the taskbar shows PowerShell instead of Focus.

## Test it

Focus has a snapshot mode that renders the launcher, the editor and the pill (plain and hovered) to PNG files without opening any windows:

```powershell
powershell -NoProfile -STA -ExecutionPolicy Bypass -File .\focus.ps1 -Snapshot .\snapshots
```

Check `snapshots\*.png` and make sure there's no `error.log` next to the script. Any crash while the app runs is also written to `error.log`.

## Files

| File | What it is |
|---|---|
| `focus.ps1` | The whole app: WPF windows (XAML), themes, launcher, editor, pill, saving |
| `src/Focus.cs` | Source for `Focus.exe`, a small host that runs `focus.ps1` in its own process |
| `build.ps1` | Builds `Focus.exe` from `src/Focus.cs` |
| `focus.ico` | App icon (glossy aqua orb with a check mark) |
| `tools/make_icon.ps1` | Draws the icon with WPF and writes `focus.ico` |
| `workflows.json` | *Created at runtime, not in the repo.* Your workflows and progress |
| `settings.json` | *Created at runtime, not in the repo.* Colour, size and active workflow |
| `error.log` | *Created only on errors, not in the repo* |

## Known limits

- **Windows only:** it uses WPF through Windows PowerShell 5.1. PowerShell 7 isn't supported.
- **Primary monitor only:** the pill centres itself on the primary monitor.
- **No sync:** data is stored next to the app, so it isn't synced between PCs.
- **Unsigned exe:** `Focus.exe` isn't signed. SmartScreen may warn the first time you run a build you downloaded.
- **Click-through glow:** fully transparent parts of the window, like the space around the pill, let clicks pass through. The soft glow and shadow areas don't.

## Credits

- Built with **[Claude Code](https://claude.com/claude-code)** (Anthropic's Claude) from the owner's idea and a hand-drawn "TASK DO" sketch.
- Designed and tested by **[delosangeles055](https://github.com/delosangeles055)**, who also reported the hover glitch, the stray glow and the taskbar-name issues that got fixed.
- UI built on Microsoft's **[WPF](https://learn.microsoft.com/dotnet/desktop/wpf/)** and **[PowerShell](https://learn.microsoft.com/powershell/)**. The exe host uses the **[PowerShell hosting API](https://learn.microsoft.com/powershell/scripting/developer/hosting/windows-powershell-host-quickstart)**.
- Visual style inspired by the **Frutiger Aero** design era. No third-party art or code was used, and the icon is drawn in code.

## License

[MIT](LICENSE)
