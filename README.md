# Omarchy Thermals

Live GPU and CPU temperatures for the Omarchy shell bar, with a popup card showing
utilization and VRAM/RAM usage.

The bar widget (`BarWidget.qml`) is a thin surface: all live state comes from the
shared `davidjm.thermals` service (`Service.qml`), which owns the one long-lived
`thermon.py` process and the private state file it writes. One widget lives on each
monitor's bar. Left-click opens the card; middle-click re-reads now.

## What it shows

- **GPU**: one card per detected DRM device under `/sys/class/drm`. On AMD-style
  DRM devices (`DRIVER=amdgpu`), utilisation (`gpu_busy_percent`), VRAM used/total
  (`mem_info_vram_used` / `mem_info_vram_total`), and junction/edge/memory
  temperatures from the AMDGPU hwmon symlink. On NVIDIA devices (`DRIVER=nvidia`),
  the same values come from `nvidia-smi`: `utilization.gpu`, `memory.used` /
  `memory.total`, and `temperature.gpu` (plus `temperature.memory` when the GPU
  reports it). On Intel (i915) devices, the GPU card is present but shows `—` for
  utilisation, VRAM and temperature (i915 exposes none), plus any hwmon sensors
  it does advertise. When both a dedicated GPU and an i915 integrated GPU are
  detected, the bar shows both temps (dedicated first) and the popup card renders
  both cards; otherwise each card is rendered only when its GPU is detected.
- **CPU** (via `/sys/class/hwmon`, `k10temp`/`coretemp`/`zenpower`): temperature and
  per-core sensor labels, plus whole-system utilisation from `/proc/stat`
- **RAM** (via `/proc/meminfo`): total/used GiB and utilisation

Anything missing renders as `—` / `not detected` rather than failing. Values are
validated against plausibility bounds before they reach the bar.

## Requirements

- [Omarchy](https://github.com/omarchy/omarchy) shell (current stable)
- `python3` on `PATH`
- No elevation: everything is read-only sysfs/`/proc` access. No network access.
- Anything GPU-specific is optional — on machines with no GPU device at all (or
  none responding), the GPU cards render as "not detected".
  On NVIDIA machines the plugin uses `nvidia-smi`; on AMD and i915 machines it
  reads `/sys/class/drm` directly.
- English UI only at this time; strings are hardcoded in the widget.

## Install

### From GitHub (recommended)

Omarchy can install a plugin straight from git:

```bash
omarchy plugin add https://github.com/davidmessenger123/omarchy-thermals.git --enable
```

`--enable` also puts the widget on the bar. To place it yourself instead, omit
`--enable` and run `omarchy bar put davidjm.thermals --section right`.
The plugin is discovered from `~/.config/omarchy/plugins/davidjm.thermals/` and
stays live after reload.

Verify it landed:

```bash
omarchy plugin list | grep davidjm.thermals
```

### Manual install (offline / from a local copy)

```bash
# from the repo root (or after cloning it):
cp -r . ~/.config/omarchy/plugins/davidjm.thermals
```

Keep the folder name exactly `davidjm.thermals` — Omarchy keys everything off the
`id` in `manifest.json`. Then either re-run:

```bash
omarchy plugin enable davidjm.thermals --section right
```

or put the widget on the bar directly:

```bash
omarchy bar put davidjm.thermals --section right
```

and/or reload the shell if the widget doesn't appear:

```bash
omarchy-shell shell reloadPlugins
```

### Verify it works

```bash
omarchy plugin validate ~/.config/omarchy/plugins/davidjm.thermals
```

and open the widget in the bar: if it shows temperatures (not `—`), the pipeline
is live. The widget's middle-click forces a re-read. For a static look and any QML
errors, render it offline:

```bash
omarchy agent look plugin ~/.config/omarchy/plugins/davidjm.thermals
```

The writer writes to `$XDG_RUNTIME_DIR/davidjm.thermals/state.json` (private,
rewritten every second). If the bar shows nothing, that file is where to look —
`thermon.py` restarts automatically.

## Configure

- **Hot threshold**: the indicators turn red at/above `hotTemp` °C. The widget
  exposes this per bar entry and via the bar settings UI; from the CLI:

  ```bash
  omarchy bar set davidjm.thermals hotTemp 85
  ```

  (options: 75, 80, 85, 90, 95, 100, 105 — default 90)

- **Position**: move it with `omarchy bar move davidjm.thermals --section left`
  (or via the bar editor).

## Update

Git-managed installs (via `omarchy plugin add`) update with:

```bash
omarchy plugin update davidjm.thermals --yes
```

Manual installs: re-copy the files (or `git pull` in the clone and copy) and reload:

```bash
omarchy-shell shell reloadPlugins
```

## Remove

```bash
omarchy plugin remove davidjm.thermals --yes
```

the state file at `$XDG_RUNTIME_DIR/davidjm.thermals/` is rewritten every second
while installed; deleting the plugin folder is enough — it is not cleaned up
automatically.

## How it works

- `Service.qml` owns `thermon.py` as a `Process` (restart after ~3s if it exits),
  polls/watches the state file, parses and validates it (schema v2, finite numbers,
  plausibility bounds), and exposes `state` to the bar widgets.
- `thermon.py` reads sysfs/`/proc`, validates everything against bounds, writes a
  private `0600` state file atomically (temp + `rename`), and never executes or
  downloads anything.
- `BarWidget.qml` is one widget per monitor; it only renders `state`.

## Files

| file          | role |
|---------------|------|
| `manifest.json` | plugin manifest (id `davidjm.thermals`, MIT, schema v1) |
| `Service.qml`   | long-lived service: runs `thermon.py`, validates and exposes state |
| `BarWidget.qml` | the bar widget and its popup card |
| `thermon.py`    | the writer: sysfs/proc readers and atomic private state file |

## License

MIT. See [LICENSE](LICENSE).
