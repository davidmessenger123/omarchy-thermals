#!/usr/bin/python3
"""thermon — publish live GPU/CPU temperatures and utilization for the Thermals bar widget.

Reads sysfs (drm/hwmon/k10temp/coretemp) and /proc (stat/meminfo), and writes a
private, atomically-replaced state file that the widget consumes. No elevation.
"""

import argparse
import json
import math
import os
import secrets
import shutil
import stat
import sys
import time

DEFAULT_INTERVAL = 1.0
MAX_INTERVAL = 3600.0
SCHEMA_VERSION = 1
MAX_STATE_BYTES = 64 * 1024
MAX_SENSORS = 16
GPU_BUSY_MAX = 100
TEMP_LIMIT = 200

DEFAULT_STATE_DIR_NAME = "davidjm.thermals"
STATE_BASENAME = "state.json"

GPU_ROOT = "/sys/class/drm"
HWMON_ROOT = "/sys/class/hwmon"
PROC_STAT = "/proc/stat"
PROC_MEMINFO = "/proc/meminfo"

# Plausibility bounds (°C / % / GiB) for values read from the outside world.
LIMITS = {
    "gpu_util": (0.0, 100.0),
    "cpu_util": (0.0, 100.0),
    "temp": (-40.0, 200.0),
    "vram_used": (0.0, 1024.0),
    "vram_total": (0.0, 1024.0),
    "ram_total": (0.0, 65536.0),
    "ram_used": (0.0, 65536.0),
}


class StateSecurityError(RuntimeError):
    pass


class StateValidationError(ValueError):
    pass


def _read_file(path, max_bytes=16 * 1024):
    try:
        flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0)
        fd = os.open(path, flags)
    except OSError:
        return None
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode):
            return None
        data = b""
        while True:
            chunk = os.read(fd, 4096)
            if not chunk:
                break
            data += chunk
            if len(data) > max_bytes:
                return None
        return data.decode("utf-8", "strict").strip()
    except (OSError, UnicodeError):
        return None
    finally:
        os.close(fd)


def _read_int(path):
    text = _read_file(path)
    if text is None:
        return None
    pieces = text.split()
    if not pieces:
        return None
    try:
        return int(pieces[0])
    except (ValueError, OverflowError):
        return None


def _read_float(path):
    text = _read_file(path)
    if text is None:
        return None
    pieces = text.split()
    if not pieces:
        return None
    try:
        value = float(pieces[0])
    except (ValueError, OverflowError):
        return None
    return value if math.isfinite(value) else None


def _bounded(value, low, high):
    if value is None:
        return None
    try:
        number = float(value)
    except (TypeError, ValueError):
        return None
    if not math.isfinite(number):
        return None
    if number < low or number > high:
        return None
    return number


def _find_gpu_device():
    card = None
    dev = None
    try:
        entries = sorted(os.listdir(GPU_ROOT))
    except OSError:
        return None, None
    for entry in entries:
        if not (entry.startswith("card") and entry[4:].isdigit()):
            continue
        device = os.path.join(GPU_ROOT, entry, "device")
        try:
            info = os.lstat(os.path.join(device, "gpu_busy_percent"))
        except OSError:
            continue
        if stat.S_ISREG(info.st_mode):
            card = os.path.join(GPU_ROOT, entry)
            dev = device
            break
    return card, dev


def _find_hwmon_under(device_dir, name):
    try:
        entries = sorted(os.listdir(os.path.join(device_dir, "hwmon")))
    except OSError:
        return None
    for entry in entries:
        base = os.path.join(device_dir, "hwmon", entry)
        try:
            info = os.lstat(base)
        except OSError:
            continue
        if os.path.isdir(base) and _read_file(os.path.join(base, "name")) == name:
            return base
    return None


def _read_sensors(base, max_sensors=MAX_SENSORS):
    sensors = []
    try:
        entries = sorted(os.listdir(base))
    except OSError:
        return sensors
    for entry in entries:
        if not entry.startswith("temp") or not entry.endswith("_input"):
            continue
        try:
            index = entry[4:-len("_input")]
            int(index)
        except ValueError:
            continue
        raw = _read_int(os.path.join(base, entry))
        if raw is None or raw < -40000 or raw > 200000:
            continue
        value = round(raw / 1000.0, 1)
        if not math.isfinite(value):
            continue
        label = _read_file(os.path.join(base, "temp{0}_label".format(index)), 64)
        if not label:
            label = "temp{0}".format(index)
        label = label.strip()[:64]
        if not label:
            label = "temp{0}".format(index)
        sensors.append({"label": label, "value": value})
        if len(sensors) >= max_sensors:
            break
    return sensors


def _gpu_state():
    card, dev = _find_gpu_device()
    if dev is None:
        return {
            "present": False,
            "util": None,
            "vramUsedG": None,
            "vramTotalG": None,
            "temp": None,
            "tempLabel": "",
            "sensors": [],
        }
    state = {
        "present": True,
        "util": None,
        "vramUsedG": None,
        "vramTotalG": None,
        "temp": None,
        "tempLabel": "",
        "sensors": [],
    }
    util = _read_int(os.path.join(dev, "gpu_busy_percent"))
    if util is not None and 0 <= util <= GPU_BUSY_MAX:
        state["util"] = float(util)
    total = _read_int(os.path.join(dev, "mem_info_vram_total"))
    used = _read_int(os.path.join(dev, "mem_info_vram_used"))
    if total is not None and used is not None and total > 0 and used >= 0 and used <= total:
        state["vramTotalG"] = round(total / (1024 ** 3), 1)
        state["vramUsedG"] = round(used / (1024 ** 3), 1)
    hwmon = _find_hwmon_under(dev, "amdgpu")
    if hwmon:
        sensors = _read_sensors(hwmon)
        state["sensors"] = sensors
        junction = None
        edge = None
        memory = None
        for sensor in sensors:
            label_text = sensor["label"].lower()
            if "junction" in label_text or "hot" in label_text:
                junction = sensor
            elif "edge" in label_text:
                edge = edge or sensor
            elif "mem" in label_text:
                memory = memory or sensor
        primary = junction or edge or memory or (sensors[0] if sensors else None)
        if primary:
            state["temp"] = primary["value"]
            state["tempLabel"] = primary["label"]
    return state


def _find_cpu_hwmon():
    try:
        entries = sorted(os.listdir(HWMON_ROOT))
    except OSError:
        return None
    for entry in entries:
        base = os.path.join(HWMON_ROOT, entry)
        name = _read_file(os.path.join(base, "name"))
        if name and os.path.isdir(base) and name in ("k10temp", "coretemp", "zenpower"):
            return base
    return None


def _cpu_temp():
    hwmon = _find_cpu_hwmon()
    if hwmon is None:
        return {"present": False, "temp": None, "tempLabel": "", "sensors": []}
    sensors = _read_sensors(hwmon)
    if not sensors:
        return {"present": False, "temp": None, "tempLabel": "", "sensors": []}
    primary = sensors[0]
    return {
        "present": True,
        "temp": primary["value"],
        "tempLabel": primary["label"],
        "sensors": sensors,
    }


class ProcCpuUtil:
    """Whole-system CPU utilization from /proc/stat, computed over each loop interval."""

    def __init__(self):
        self._last = None

    def _totals(self):
        text = _read_file(PROC_STAT)
        if text is None:
            return None
        for line in text.splitlines():
            if not line.startswith("cpu "):
                continue
            pieces = line.split()
            if len(pieces) < 6:
                return None
            try:
                values = [float(value) for value in pieces[1:]]
            except ValueError:
                return None
            return values
        return None

    def sample(self):
        current = self._totals()
        if current is None:
            self._last = None
            return None
        if self._last is None:
            self._last = current
            return None
        previous = self._last
        self._last = current
        delta_total = sum(b - a for a, b in zip(previous, current))
        delta_idle = (current[3] - previous[3]) + (current[4] - previous[4] if len(current) > 4 else 0.0)
        if delta_total <= 0.0:
            return None
        busy = 1.0 - delta_idle / delta_total
        busy = min(100.0, max(0.0, busy * 100.0))
        return busy



def _ram_state():
    text = _read_file(PROC_MEMINFO)
    if text is None:
        return {"present": False, "totalG": None, "usedG": None, "util": None}
    fields = {}
    for line in text.splitlines():
        if ":" not in line:
            continue
        key, _, rest = line.partition(":")
        name = key.strip()
        if name not in ("MemTotal", "MemAvailable", "SwapTotal", "SwapFree"):
            continue
        pieces = rest.split()
        try:
            fields[name] = float(pieces[0])
        except (ValueError, IndexError):
            continue
    total_kb = fields.get("MemTotal")
    avail_kb = fields.get("MemAvailable")
    if total_kb is None or total_kb <= 0:
        return {"present": False, "totalG": None, "usedG": None, "util": None}
    used_kb = total_kb - (avail_kb if avail_kb is not None else 0.0)
    used_kb = max(0.0, used_kb)
    total_g = round(total_kb / (1024.0 * 1024.0), 1)
    used_g = round(used_kb / (1024.0 * 1024.0), 1)
    util = min(100.0, max(0.0, used_kb / total_kb * 100.0))
    return {
        "present": True,
        "totalG": total_g,
        "usedG": used_g,
        "util": round(util, 1),
    }


def _state(cpu_util):
    gpu_state = _gpu_state()
    cpu = _cpu_temp()
    cpu_util_value = cpu_util.sample() if cpu_util is not None else None
    cpu_util_state = {
        "present": cpu["present"] or cpu_util_value is not None,
        "util": cpu_util_value,
        "temp": cpu["temp"],
        "tempLabel": cpu["tempLabel"],
        "sensors": cpu["sensors"],
    }
    ram = _ram_state()
    present = gpu_state["present"] or cpu_util_state["present"] or ram["present"]
    return {
        "schema": SCHEMA_VERSION,
        "present": present,
        "gpu": gpu_state,
        "cpu": cpu_util_state,
        "ram": ram,
    }


def validate_state(value):
    if not isinstance(value, dict):
        raise StateValidationError("state is not an object")
    if value.get("schema") != SCHEMA_VERSION:
        raise StateValidationError("state schema is invalid")
    if not isinstance(value.get("present"), bool):
        raise StateValidationError("state presence is invalid")

    gpu = value.get("gpu")
    cpu = value.get("cpu")
    ram = value.get("ram")
    if not isinstance(gpu, dict) or not isinstance(cpu, dict) or not isinstance(ram, dict):
        raise StateValidationError("state sections are missing")

    clean = {
        "schema": SCHEMA_VERSION,
        "present": value["present"],
        "gpu": {
            "present": bool(gpu.get("present")),
            "util": _bounded(gpu.get("util"), *LIMITS["gpu_util"]),
            "vramUsedG": _bounded(gpu.get("vramUsedG"), *LIMITS["vram_used"]),
            "vramTotalG": _bounded(gpu.get("vramTotalG"), *LIMITS["vram_total"]),
            "temp": _bounded(gpu.get("temp"), *LIMITS["temp"]),
            "tempLabel": (str(gpu.get("tempLabel") or "")[:64] or ""),
            "sensors": [],
        },
        "cpu": {
            "present": bool(cpu.get("present")),
            "util": _bounded(cpu.get("util"), *LIMITS["cpu_util"]),
            "temp": _bounded(cpu.get("temp"), *LIMITS["temp"]),
            "tempLabel": (str(cpu.get("tempLabel") or "")[:64] or ""),
            "sensors": [],
        },
        "ram": {
            "present": bool(ram.get("present")),
            "totalG": _bounded(ram.get("totalG"), *LIMITS["ram_total"]),
            "usedG": _bounded(ram.get("usedG"), *LIMITS["ram_used"]),
            "util": _bounded(ram.get("util"), 0.0, 100.0),
        },
    }
    sensors_clean = []
    for section in ("gpu", "cpu"):
        raw = value[section].get("sensors")
        if raw is None:
            continue
        if not isinstance(raw, list) or len(raw) > MAX_SENSORS:
            raise StateValidationError("sensor list is invalid")
        for sensor in raw:
            if not isinstance(sensor, dict):
                raise StateValidationError("sensor is invalid")
            label = sensor.get("label")
            if not isinstance(label, str):
                raise StateValidationError("sensor label is invalid")
            label = label.strip()[:64]
            if not label or any(ord(ch) < 32 for ch in label):
                raise StateValidationError("sensor label is invalid")
            sensor_value = _bounded(sensor.get("value"), *LIMITS["temp"])
            if sensor_value is None:
                raise StateValidationError("sensor value is invalid")
            sensors_clean.append((section, {"label": label, "value": sensor_value}))
    for (section, sensor) in sensors_clean:
        if len(clean[section]["sensors"]) >= MAX_SENSORS:
            break
        clean[section]["sensors"].append(sensor)
    if clean["gpu"]["vramUsedG"] is not None and clean["gpu"]["vramTotalG"] is not None:
        if clean["gpu"]["vramUsedG"] > clean["gpu"]["vramTotalG"]:
            raise StateValidationError("VRAM usage exceeds total")
    if clean["ram"]["usedG"] is not None and clean["ram"]["totalG"] is not None:
        if clean["ram"]["usedG"] > clean["ram"]["totalG"]:
            raise StateValidationError("RAM usage exceeds total")
    if clean["ram"]["util"] is not None and (clean["ram"]["totalG"] is None or clean["ram"]["totalG"] <= 0):
        raise StateValidationError("RAM util lacks a total")
    if not clean["present"]:
        if clean["gpu"]["present"] or clean["cpu"]["present"] or clean["ram"]["present"]:
            raise StateValidationError("absent state has present sections")
        return clean
    if not (clean["gpu"]["present"] or clean["cpu"]["present"] or clean["ram"]["present"]):
        raise StateValidationError("present state has no section")
    return clean


def _state_dir():
    runtime = os.environ.get("XDG_RUNTIME_DIR", "")
    if runtime and os.path.isabs(runtime):
        normalized = os.path.normpath(runtime)
        if normalized != os.path.sep:
            return os.path.join(normalized, DEFAULT_STATE_DIR_NAME)
    state_home = os.environ.get("XDG_STATE_HOME", "")
    if state_home and os.path.isabs(state_home):
        return os.path.join(state_home, DEFAULT_STATE_DIR_NAME)
    home = os.environ.get("HOME", "")
    if home and os.path.isabs(home):
        return os.path.join(home, ".local", "state", DEFAULT_STATE_DIR_NAME)
    return None


def _ensure_private_dir(path):
    if not os.path.isabs(path):
        raise StateSecurityError("state directory must be absolute")
    try:
        os.mkdir(path, 0o700)
    except FileExistsError:
        pass
    except OSError as error:
        raise StateSecurityError("cannot create state directory") from error
    try:
        info = os.lstat(path)
    except OSError as error:
        raise StateSecurityError("state directory is unavailable") from error
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid():
        raise StateSecurityError("state directory has unsafe type or owner")
    if stat.S_IMODE(info.st_mode) & 0o077:
        try:
            os.chmod(path, 0o700)
        except OSError as error:
            raise StateSecurityError("state directory has unsafe permissions") from error
    return path


def _write_state(state_file, clean):
    raw = json.dumps(clean, ensure_ascii=True, separators=(",", ":"), allow_nan=False).encode("utf-8")
    if len(raw) > MAX_STATE_BYTES:
        raise StateValidationError("state payload is too large")
    temp_path = os.path.join(
        os.path.dirname(state_file),
        "." + os.path.basename(state_file) + "." + secrets.token_hex(12) + ".tmp",
    )
    try:
        fd = os.open(temp_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL
                     | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0), 0o600)
        try:
            os.write(fd, raw)
            os.fchmod(fd, 0o600)
            os.fsync(fd)
        finally:
            os.close(fd)
        os.replace(temp_path, state_file)
        try:
            dir_fd = os.open(os.path.dirname(state_file), os.O_RDONLY
                             | os.O_DIRECTORY | getattr(os, "O_NOFOLLOW", 0)
                             | getattr(os, "O_CLOEXEC", 0))
            try:
                os.fsync(dir_fd)
            finally:
                os.close(dir_fd)
        except OSError:
            pass
    except Exception:
        try:
            os.unlink(temp_path)
        except (OSError, FileNotFoundError):
            pass
        raise


def monitor(state_file, interval):
    cpu_util = ProcCpuUtil()
    last_error = None
    while True:
        try:
            state = _state(cpu_util)
            clean = validate_state(state)
            _write_state(state_file, clean)
            last_error = None
        except (StateSecurityError, StateValidationError, OSError, ValueError) as error:
            message = str(error)
            if message != last_error:
                print("thermon: {0}".format(message), file=sys.stderr, flush=True)
                last_error = message
        time.sleep(interval)


def main(argv=None):
    values = argv if argv is not None else sys.argv[1:]
    parser = argparse.ArgumentParser(prog="thermon.py", description=__doc__)
    parser.add_argument("--state-file", default=None)
    parser.add_argument("--interval", default=DEFAULT_INTERVAL)
    parsed = parser.parse_args(values)
    try:
        interval = float(parsed.interval)
    except (TypeError, ValueError) as error:
        print("thermon: invalid interval", file=sys.stderr, flush=True)
        return 2
    if not math.isfinite(interval) or interval <= 0 or interval > MAX_INTERVAL:
        print("thermon: interval must be finite, positive, and at most {0} seconds".format(MAX_INTERVAL),
              file=sys.stderr, flush=True)
        return 2
    try:
        if parsed.state_file:
            state_file = os.path.abspath(parsed.state_file)
            if not os.path.isabs(state_file) or any(ord(ch) < 32 for ch in state_file):
                raise StateSecurityError("state path must be absolute")
            directory = os.path.dirname(state_file)
            _ensure_private_dir(directory)
        else:
            state_dir = _state_dir()
            if not state_dir:
                raise StateSecurityError("no writable runtime directory")
            _ensure_private_dir(state_dir)
            state_file = os.path.join(state_dir, STATE_BASENAME)
    except StateSecurityError as error:
        print("thermon: {0}".format(error), file=sys.stderr, flush=True)
        return 2
    monitor(state_file, interval)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
