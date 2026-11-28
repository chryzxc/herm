# Browser scroll performance QA

Use disposable, already-built base and candidate Herm binaries in a throwaway macOS account or VM, with fresh local Herm and Hermes profiles. Do not use a signed-in site, an existing browser profile, or real user data. Do not relaunch the user's agents. Use the same machine, display, pane dimensions, Auto viewport mode and input devices for both versions. Ensure the primary Browser tab is the active shared Chromium page, not the regular WebKit fallback.

## Local fixture

In a disposable directory, save the following as `index.html`. The numbered, contrasting 60 CSS pixel rows give a visible reference for motion and position; the input and link exercise interaction. Save `second.html` alongside it with the text `Second page`.

```html
<!doctype html>
<meta charset="utf-8">
<title>Scroll fixture</title>
<label>Text <input></label> <a href="second.html">Second page</a>
<div id="rows"></div>
<script>
  const rows = document.querySelector('#rows');
  for (let i = 1; i <= 100; i++) {
    const row = document.createElement('div');
    row.textContent = `Row ${i}`;
    row.style.cssText = `height:60px;background:${i % 2 ? '#eee' : '#777'};color:#000`;
    rows.append(row);
  }
</script>
```

Serve only this disposable directory, then open the loopback address in Herm:

```sh
python3 -m http.server 8765 --bind 127.0.0.1 --directory <fixture-dir>
```

Open `http://127.0.0.1:8765/`; stop the server after the check.

## Paired recording

Record base and candidate binary revisions and versions, macOS and Chromium versions, browser mode, fixture URL, hardware/display, viewport dimensions and scale, input devices, and video capture frame rate. At the same fixed capture rate on each version, record three matched two-second downward trackpad swipes with momentum, resetting to the top before each. Repeat with a discrete wheel. Avoid idle time and page boundaries when measuring motion.

For each trial record moving-row freeze intervals (typical and worst), release-to-settle tail, and final visible row. Compare the matched trials: where the stall reproduces, check that freezes decrease without lost motion or an added late scroll tail. If it does not reproduce, record the conditions tried and that observation rather than claiming improvement. These video gaps are observations, not compositor FPS.

Type `scroll check` in the input and verify the exact text. Click Second page and verify `Second page`; use Back and verify the fixture, restored scroll position and `scroll check`, then Forward and verify `Second page`, then Reload and verify `Second page` again. Return to the fixture, hide and reopen the pane, and verify its current page, position and cached frame remain usable; resize and verify the page remains usable and the frame updates to the new viewport without a stale layout. Record actual page, position and text at each step.

Open a new extra regular WebKit tab and repeat the scroll and link checks as a control. This is distinct from fallback: if the primary Chromium browser is unavailable and Herm falls back to WebKit, record Chromium as unavailable, not as a successful Chromium trial. Record unexpected results and attach the paired recordings to the QA record.
