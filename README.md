# Omarchy Thermals

Live GPU and CPU temperatures for the Omarchy shell bar, with a popup card showing
utilization and VRAM/RAM usage.

The bar widget (`BarWidget.qml`) is a thin surface: all live state comes from the
shared `davidjm.thermals` service (`Service.qml`), which owns the one long-lived
`thermon.py` process and the private state file it writes. One widget lives on each
monitor's bar. Left-click opens the card; middle-click re-reads now.

## What it shows

- **GPU** (via DRM sysfs, `/sys/class/drm`): utilisation (`gpu_busy_percent`), VRAM
  used/total (`mem_info_vram_used` / `mem_info_vram_total`), junction/edge/memory
  temperatures from the AMDGPU-hwmon symlink (temp labels like `edge`, `junction`, `mem`)
- **CPU** (via `/sys/class/hwmon`, `k10temp`/`coretemp`/`zenpower`): temperature and
  per-core sensor labels, plus whole-system utilisation from `/proc/stat`
- **RAM** (via `/proc/meminfo`): total/used GiB and utilisation

GPU values need a DRM device with a `gpu_busy_percent` sysfs file (e.g. AMD GPU);
CPU temperatures need a hwmon driver for the CPU it runs on. Anything missing
renders as `—` / `not detected` rather than failing.

## Safety and privacy

- Read-only, unprivileged — no elevation, no network access.
- The state file lives in `$XDG_RUNTIME_DIR/davidjm.thermals/state.json`, private
  (`0600`), atomically replaced; `thermon.py` validates every value against
  plausibility bounds before writing it.
- All state is validated twice: in `thermon.py` (writer) and again in the service
  (reader) before anything reaches the bar. Nothing downloaded is ever executed.

## Requirements

- [Omarchy](https://github.com/omarchy/omarchy) shell
- `python3`

## Install

```bash
mkdir -p ~/.config/omarchy/plugins
cp -r . ~/.config/omarchy/plugins/davidjm.thermals
```

Then put the widget on the bar (for example, on the right section):

```bash
omarchy bar put davidjm.thermals --section right
```

Saving any file under the plugin folder reloads it. Setting `hotTemp` in the bar
settings turns the indicators red at/above the chosen temperature (default 90 °C).

## Verify

```bash
omarchy plugin validate ~/.config/omarchy/plugins/davidjm.thermals
omarchy agent look plugin ~/.config/omarchy/plugins/davidjm.thermals
```

## Files

| file          | role |
|---------------|------|
| `manifest.json` | plugin manifest (id `davidjm.thermals`, MIT, schema v1) |
| `Service.qml`   | long-lived service: runs `thermon.py`, validates and exposes state |
| `BarWidget.qml` | the bar widget and its popup card |
| `thermon.py`    | the writer: sysfs/proc readers and atomic private state file |

## License

MIT. See [LICENSE](LICENSE).
