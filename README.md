# Focus

**One step at a time.** Focus is a tiny Windows app that shows only the step you're on right now, as a glossy pill floating at the top-center of your screen. Click it when you're done and the next step appears.

It was made to replace a big pinned sticky note that listed a whole workflow. That note covered too much of the screen and made it hard to see what to do *now*. Focus hides everything except the current step, with the details one hover away.

The look is a nod to the glassy, sky-and-bubbles "Frutiger Aero" style of mid-2000s Windows.

## Features

- **Current-step pill:** always on top at the top-center of the screen. It shows the step number (for example `3/8`), the step title and a thin progress bar.
  - **Click** the pill to go to the next step.
  - **Middle-click** goes back one step. The mouse's side buttons work too (back and forward).
  - **Drag** it to move it. "Snap back to top-center" in the right-click menu puts it back.
  - **Stays on top:** if another window or a full-screen app pushes it behind, it comes back to the front, including after alt-tab. It also returns to the screen if a monitor is unplugged.
  - **Never takes focus:** clicking, dragging or scrolling the pill (or a small pill) leaves the keyboard with the app you're in, so a game or full-screen app keeps running. Only the launcher and the colour picker take focus.
- **Steps at the same time:**
  - **Together groups:** in the editor, select steps and click **Together**, or tick **With above** on a step. When you reach the group, the big pill shows one step and the others appear as small pills under it. Click each one to tick it off. The workflow moves on once all of them are done.
  - **Pin any step:** right-click the pill, then **Pin a step alongside**. The step stays on screen as a small pill until you tick it, and the normal order skips it.
  - **Detach:** drag a small pill away to park it anywhere, or right-click it and choose **Detach**. It remembers that spot next time. **Dock back under the pill** returns it.
  - **Hide or show:** the `+2` badge on the big pill hides or shows all the small pills at once.
- **Total time:** when a workflow is finished, the pill shows how long it took, and the launcher shows it too. While you work, hovering shows the time so far.
- **Hover for details:** a small glass card under the pill shows that step's notes and what comes next.
- **Launcher with history:** every workflow you've made is listed with its progress, newest first. From the list you can:
  - Start, Resume or Start again
  - Edit, Copy or Delete
- **Workflow editor:**
  - A table of steps with an optional details column.
  - Move steps up and down.
  - **Paste list** turns a pasted list into steps. Bullets and numbers are stripped, and `Step | details` splits into the two columns.
- **Timers and stopwatches:** add a countdown timer or a stopwatch to the whole workflow, one step, or a group of steps. For example, a 50-minute timer on steps 1–4, 15 minutes on step 5, and a stopwatch on steps 6–8.
  - **Adding one:** in the editor, select steps (Shift or Ctrl-click for a group), then click **+ Timer** or **+ Stopwatch**. You can also type ranges like `1-4`, `#1-#4`, `3` or `all`.
  - **Running:** the clock starts when you reach its first step and keeps going across its group. It stops when you move past the group, and going back resumes it.
  - **Pausing:** click the clock on the pill to pause or resume it. The right-click menu also has Reset and +5 minutes.
  - **Running out:** a timer chimes, pulses red, then shows the overtime as `+m:ss`. It never skips your step for you.
  - **Saving:** time is saved while running and when you close the app. Restarting a workflow resets its clocks.
- **Resizable:**
  - mouse wheel over the pill
  - the corner grip
  - the right-click Size menu
- **Colours:** Aqua, Leaf, Sunshine, Bubblegum, Grape, Graphite, or any custom colour. The text switches between light and dark to stay readable, or you can pick your own text colour in the right-click menu or with **Text color...** in the launcher.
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
| `src/Focus.cs` | Source for `Focus.exe`, a small host that runs `focus.ps1` in its own process. It also holds the stay-on-top helper, so it isn't compiled on every launch |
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
- **One clock per step:** each step can belong to only one timer or stopwatch, so ranges can't overlap.
- **Total time counts while Focus is running:** time while the app is closed or the PC is asleep isn't counted.
- **Timers in a together group:** a timer follows the step on the big pill, so put it on the whole group (for example `3-5`).
- **Ranges use step positions:** a range like `1-4` means positions in the list. If you reorder or delete steps, check the timers in the editor.
- **CPU while animating:** Windows draws transparent windows on the CPU.
  - **Pill:** about 0.5% of one core most of the time, and about 7% during the 6.7-second shine sweep every 20 seconds or the 8-second overtime pulse.
  - **Launcher:** its floating bubbles cost about 30% of one core while it's open. They pause when it's minimized or hidden, and while you drag it, so it keeps up with the mouse.
- **Pill menus are mostly mouse-only:** since the pill never takes focus, its right-click menu can't be used with the arrow keys. Click outside it or press Esc to close it (the Esc also reaches the app you're in).
- **Click-through glow:** fully transparent parts of the window, like the space around the pill, let clicks pass through. The soft glow and shadow areas don't.

## Credits

- Built with **[Claude Code](https://claude.com/claude-code)** (Anthropic's Claude) from the owner's idea and a hand-drawn "TASK DO" sketch.
- Designed and tested by **[delosangeles055](https://github.com/delosangeles055)**, who also reported the hover glitch, the stray glow and the taskbar-name issues that got fixed.
- UI built on Microsoft's **[WPF](https://learn.microsoft.com/dotnet/desktop/wpf/)** and **[PowerShell](https://learn.microsoft.com/powershell/)**. The exe host uses the **[PowerShell hosting API](https://learn.microsoft.com/powershell/scripting/developer/hosting/windows-powershell-host-quickstart)**.
- Visual style inspired by the **Frutiger Aero** design era. No third-party art or code was used, and the icon is drawn in code.

## License

[MIT](LICENSE)
