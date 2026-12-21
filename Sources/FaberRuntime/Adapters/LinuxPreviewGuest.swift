import FaberProtocol

/// Sent as a fixed argv element to the guest Python interpreter. Inspection
/// deliberately excludes all build and process-management operations.
enum LinuxPreviewGuest {
    static func buildTarget(development: Bool) -> String {
        AdapterWorkflow.label(.buildTarget, development ? 1 : 0)!
    }

    static func compositor(native: Bool, gnome: Bool) -> String {
        let shell = AdapterWorkflow.linuxShell(native: native, gnome: gnome)
        return AdapterWorkflow.label(.compositor, shell.rawValue)!
    }

    /// A headless Sway seat acknowledges cursor commands even with no pointer.
    /// Bind a wlroots virtual pointer until this guest's compositor exits.
    static let virtualPointer = #"""
    #!/usr/bin/python3
    import os
    import socket
    import struct

    def send(obj, opcode, payload):
        display.sendall(struct.pack("II", obj, ((8 + len(payload)) << 16) | opcode) + payload)

    def read(n):
        data = display.recv(n, socket.MSG_WAITALL)
        if len(data) != n:
            raise SystemExit("Virtual display closed")
        return data

    display = socket.socket(socket.AF_UNIX)
    display.connect(os.path.join(os.environ["XDG_RUNTIME_DIR"], "wayland-1"))
    send(1, 1, struct.pack("I", 2))  # wl_display.get_registry
    send(1, 0, struct.pack("I", 3))  # wl_display.sync
    bound = False
    while True:
        obj, word = struct.unpack("II", read(8))
        payload = read((word >> 16) - 8)
        if obj == 1 and word & 0xffff == 0:
            raise SystemExit("Virtual pointer protocol error")
        if obj == 2 and word & 0xffff == 0 and not bound:
            _, n = struct.unpack_from("II", payload)
            if payload[8:8+n] == b"zwlr_virtual_pointer_manager_v1\x00":
                send(2, 0, payload[:8+(n+3)//4*4] + struct.pack("II", 1, 4))  # bind
                send(4, 0, struct.pack("II", 0, 5))  # create_virtual_pointer
                bound = True
        if obj == 3 and not bound:
            raise SystemExit("Sway does not provide a virtual pointer")
    """#

    static let keyboard = #"""
    import os, socket, struct, sys, time

    # Nested shells consume physical evdev codes. A text-specific wtype
    # keymap on the outer seat maps the first three characters to Esc, 1, 2.
    def strokes(mode, value):
        named = {"escape":1, "esc":1, "backspace":14, "tab":15, "return":28, "enter":28,
                 "space":57, "home":102, "up":103, "pageup":104, "left":105,
                 "right":106, "end":107, "down":108, "pagedown":109, "delete":111}
        if mode == "key" and len(value) > 1:
            name = value.lower()
            if name in ("arrowup", "arrowdown", "arrowleft", "arrowright"):
                name = name[5:]
            if name in named:
                return [(named[name], False)]
        layout = {"\n":(28, False), "\t":(15, False)}
        for first, plain, shifted in [
            (2, "1234567890-=", "!@#$%^&*()_+"),
            (16, "qwertyuiop[]", "QWERTYUIOP{}"),
            (30, "asdfghjkl;'"+chr(96), 'ASDFGHJKL:"~'),
            (43, "\\zxcvbnm,./", "|ZXCVBNM<>?"),
            (57, " ", "")]:
            for shift, chars in enumerate([plain, shifted]):
                layout.update({c:(i, bool(shift)) for i,c in enumerate(chars, first)})
        if (mode != "text" and len(value) != 1) or not value or any(c not in layout for c in value):
            raise SystemExit("Unsupported Linux desktop key or text outside the US keyboard layout")
        return [layout[c] for c in value]

    keys = None if sys.argv[1:] == ["hold"] else strokes(*sys.argv[1:])
    display = socket.socket(socket.AF_UNIX)
    display.settimeout(3)
    display.connect(os.path.join(os.environ["XDG_RUNTIME_DIR"], "wayland-1"))
    def send(obj, opcode, payload, fd=None):
        data = struct.pack("II", obj, ((8+len(payload)) << 16) | opcode) + payload
        if fd is None:
            display.sendall(data)
        else:
            sent = display.sendmsg([data], [(socket.SOL_SOCKET,socket.SCM_RIGHTS,struct.pack("i",fd))])
            if sent <= 0:
                raise SystemExit("Failed to send desktop keymap")
            if sent < len(data):
                display.sendall(data[sent:])  # The first byte already carried the descriptor.

    def read(n):
        data = b""
        while len(data) < n:
            chunk = display.recv(n-len(data))
            if not chunk:
                raise SystemExit("Virtual display closed")
            data += chunk
        return data

    interfaces = {b"wl_seat\x00":4, b"zwp_virtual_keyboard_manager_v1\x00":5}
    bindings = {}
    def sync(callback):
        send(1, 0, struct.pack("I", callback))
        while True:
            obj, word = struct.unpack("II", read(8))
            payload = read((word >> 16)-8)
            if obj == callback:
                return
            if obj == 1 and word & 0xffff == 0:
                raise SystemExit("Virtual keyboard protocol error")
            if obj == 2 and word & 0xffff == 0:
                _, n = struct.unpack_from("II", payload)
                name = payload[8:8+n]
                if name == b"wl_seat\x00" and 4 in bindings:
                    raise SystemExit("Ambiguous virtual seats")
                index = interfaces.pop(name, None)
                if index:
                    bindings[index] = payload[:8+(n+3)//4*4] + struct.pack("II", 1, index)

    send(1, 1, struct.pack("I", 2))
    sync(3)
    if interfaces:
        raise SystemExit("Missing virtual keyboard or seat")
    # Client object IDs must be allocated consecutively despite global announcement order.
    for index in [4, 5]:
        send(2, 0, bindings[index])
    send(5, 0, struct.pack("II", 4, 6))
    keymap = b'''xkb_keymap {
      xkb_keycodes { include "evdev+aliases(qwerty)" };
      xkb_types { include "complete" };
      xkb_compatibility { include "complete" };
      xkb_symbols { include "pc+us+inet(evdev)" };
    };\x00'''
    fd = os.memfd_create("faber-keymap")
    try:
        if os.write(fd, keymap) != len(keymap):
            raise SystemExit("Incomplete desktop keymap")
        os.lseek(fd,0,0)
        send(6, 0, struct.pack("II", 1, len(keymap)), fd)
    finally:
        os.close(fd)
    sync(7)
    if keys is None:
        # The holder has no command channel and never injects input.
        display.settimeout(None)
        while display.recv(4096):
            pass
        raise SystemExit(0)
    def key(code, down):
        send(6, 1, struct.pack("III", int(time.monotonic()*1000)&0xffffffff, code, down))
    for code, shift in keys:
        if shift:
            key(42, 1)
            send(6, 2, struct.pack("IIII", 1,0,0,0))
        key(code, 1)
        key(code, 0)
        if shift:
            key(42, 0)
            send(6, 2, struct.pack("IIII", 0,0,0,0))
    sync(8)
    """#

    // Removing the last keyboard from Sway between bursts makes Mutter lose
    // key events while it handles the next seat capability change.
    static let keyboardSetup = """
    set -eu
    pid=$(systemctl --user show faber-sway.service -p MainPID --value)
    export SWAYSOCK="$XDG_RUNTIME_DIR/sway-ipc.$(id -u).$pid.sock"
    test -S "$SWAYSOCK"
    active_keyboard() { systemctl --user is-active --quiet faber-keyboard.service; }
    has_keyboard() {
        swaymsg -r -t get_seats | python3 -c 'import json,sys; seats=json.load(sys.stdin); sys.exit(not (len(seats)==1 and seats[0]["name"]=="seat0" and seats[0]["capabilities"] & 2))'
    }
    tries=0
    until active_keyboard && has_keyboard; do
        tries=$((tries+1))
        if [ "$tries" -ge 20 ]; then echo "No virtual keyboard on the preview seat" >&2; exit 1; fi
        if ! active_keyboard; then
            # Concurrent callers may race to start the same unit. Only the
            # active unit and seat checks above may authorize dispatch.
            systemd-run --user --quiet --collect --unit=faber-keyboard --property=BindsTo=faber-sway.service --property=After=faber-sway.service /usr/bin/python3 -c \(SSHCommandBuilder.shellQuote(keyboard)) hold || :
        fi
        sleep 0.05
    done
    # Allow nested shells to bind the new keyboard on a cold seat.
    if [ "$tries" -gt 0 ]; then sleep 0.10; fi
    test "$(systemctl --user show faber-sway.service -p MainPID --value)" = "$pid"
    active_keyboard
    has_keyboard
    """

    static let pointerSetup = """
    set -eu
    pid=$(systemctl --user show faber-sway.service -p MainPID --value)
    export SWAYSOCK="$XDG_RUNTIME_DIR/sway-ipc.$(id -u).$pid.sock"
    test -S "$SWAYSOCK"
    active_pointer() { systemctl --user is-active --quiet faber-pointer.service; }
    has_pointer() {
        swaymsg -r -t get_seats | python3 -c 'import json,sys; sys.exit(not any(s["name"]=="seat0" and s["capabilities"] & 1 for s in json.load(sys.stdin)))'
    }
    tries=0
    until active_pointer && has_pointer; do
        tries=$((tries+1))
        if [ "$tries" -ge 20 ]; then echo "No virtual pointer on the preview seat" >&2; exit 1; fi
        if ! active_pointer; then
            systemd-run --user --quiet --collect --unit=faber-pointer --property=BindsTo=faber-sway.service --property=After=faber-sway.service /usr/bin/python3 -c \(SSHCommandBuilder.shellQuote(LinuxPreviewGuest.virtualPointer)) || :
        fi
        sleep 0.05
    done
    test "$(systemctl --user show faber-sway.service -p MainPID --value)" = "$pid"
    active_pointer
    has_pointer
    cursor() { swaymsg -q seat seat0 cursor "$@"; }
    """

    static let identity = #"""
    from pathlib import Path
    marker = Path("/etc/faber-desktop")
    mounts = Path("/proc/self/mountinfo").read_text()
    shared = (" - virtiofs ", " - 9p ", " - fuse.sshfs ")
    if marker.is_symlink() or marker.stat().st_uid != 0 or any(fs in mounts for fs in shared):
        raise SystemExit(1)
    print(marker.read_text().strip())
    """#

    /// Both probes require the native shell before reading any client evidence.
    private static let verifiedDesktop = common + "\n" + #"""
    if not native:
        raise SystemExit("Faber: A native Wayland shell is required.")
    require_shell()
    """#

    static let readiness = verifiedDesktop + "\nprint(shell)"

    /// The full monitor can show the shell or another window of this guest.
    /// A console frame never authorizes an accessibility action.
    static let console = verifiedDesktop + "\n" + #"""
    result = evidence(console=True)
    if not result:
        raise SystemExit("Faber: The registered client no longer owns this desktop session.")
    print(json.dumps(result))
    """#

    private static let verifiedGuest = common + "\nif native: require_shell()"

    static let probe = verifiedGuest + "\n" + #"""
    result = evidence()
    if not result:
        raise SystemExit("Faber: No visible preview window matching the running client.")
    print(json.dumps(result))
    """#

    static let launch = verifiedGuest + "\n" + #"""
    import fcntl, shutil
    key, scene, theme, width, height, build_target, staging = sys.argv[2:]
    if build_target not in ("\#(buildTarget(development: false))", "\#(buildTarget(development: true))"):
        raise SystemExit("Faber: Invalid build target.")
    if not re.fullmatch("[a-f0-9]{64}", key):
        raise SystemExit("Faber: Invalid project key.")
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    lock = (root / ".launch.lock").open("a")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        raise SystemExit("Faber: Another preview build is in progress.")

    project = root / key
    binary = project / executable
    # Kirigami's desktop style reads KDE settings independently of the Qt
    # application palette. Scope each scheme to this project's preview only.
    state = root / "state" / key
    config = state / "config"
    if desktop == "kde":
        config = state / ("config-" + theme)
        config.mkdir(parents=True, exist_ok=True)
        if theme != "system":
            scheme = Path("/usr/share/color-schemes") / ("Breeze" + theme.title() + ".colors")
            if not scheme.is_file():
                raise SystemExit("Faber: Reprovision this KDE guest with kde-style-breeze-data.")
            shutil.copyfile(scheme, config / "kdeglobals")
    previous = main_pid(unit)
    if previous and Path(f"/proc/{previous}/exe").readlink() != binary:
        raise SystemExit("Faber: Stop the other project using this preview guest first.")

    if staging != "-":
        if not re.fullmatch("faber-preview-[a-f0-9-]{36}", staging):
            raise SystemExit("Faber: Invalid preview staging directory.")
        work = Path("/tmp") / staging
        if work.is_symlink() or work.stat().st_uid != os.getuid():
            raise SystemExit("Faber: Invalid preview source owner.")
        try:
            if desktop == "kde":
                # The bridge explicitly asks CMake for unlimited jobs, which
                # overrides the environment. Cap only this disposable copy.
                recipe = work / "linux/kde/Makefile"
                recipe.write_text(re.sub(r"(?m)^(\tcmake --build bridge/build --parallel)$",
                                         r"\g<1> 1", recipe.read_text()))
            # Keep the last good window up until the replacement build succeeds.
            with (root / "build.log").open("wb") as log:
                build = subprocess.run(["make", "-C", "linux/" + desktop, build_target],
                                       cwd=work, stdout=log, stderr=log, timeout=600,
                                       env={**os.environ, "GOTOOLCHAIN": "local", "GOWORK": "off",
                                            "TMPDIR": str(root), "GOMAXPROCS": "2", "GOFLAGS": "-p=1", "CMAKE_BUILD_PARALLEL_LEVEL": "1"})
            if build.returncode or not (work / executable).is_file():
                raise SystemExit("Faber: Build failed. Check ~/.cache/faber-preview/build.log in the guest.")
            if previous:
                run("systemctl", "--user", "stop", unit)
            if project.exists():
                shutil.rmtree(project)
            # Only the binary and its adjacent shared library survive a build.
            binary.parent.parent.mkdir(parents=True)
            shutil.move(work / executable.parent, binary.parent)
        finally:
            if work.exists():
                shutil.rmtree(work)
    elif not binary.is_file():
        raise SystemExit("Faber: This project has no staged build. Start it with rebuild enabled.")
    elif previous:
        run("systemctl", "--user", "stop", unit)

    if not native:
        mode = sway("output HEADLESS-1 mode --custom " + width + "x" + height)
        if not mode or not all(command.get("success") for command in mode):
            raise SystemExit("Faber: Could not set the headless output dimensions.")
    env = dict(WAYLAND_DISPLAY=display, XDG_RUNTIME_DIR=str(runtime), XDG_SESSION_TYPE="wayland",
               XDG_CONFIG_HOME=str(config), XDG_DATA_HOME=str(state / "data"),
               XDG_STATE_HOME=str(state / "state"), XDG_CACHE_HOME=str(state / "cache"),
               DBUS_SESSION_BUS_ADDRESS="unix:path=" + str(runtime / "bus"))
    if native:
        env["XDG_CURRENT_DESKTOP"] = "GNOME" if desktop == "gnome" else "KDE"
    if desktop == "gnome":
        env.update(GDK_BACKEND="wayland", GSK_RENDERER="cairo", GTK_A11Y="atspi")
    else:
        env.update(QT_QPA_PLATFORM="wayland", QT_QUICK_BACKEND="software",
                   QT_STYLE_OVERRIDE="Breeze", QT_LINUX_ACCESSIBILITY_ALWAYS_ON="1")
        if theme != "system":
            env["KDE_COLOR_SCHEME_PATH"] = str(scheme)
    if native:
        run("/bin/sh", "-ec", \#(String(reflecting: keyboardSetup)))
    # A new virtual pointer may enter GNOME's hot corner at (0, 0).
    # Attach it before the first window so the user's first tap is never lost.
    if native and desktop == "gnome" and not main_pid("faber-pointer.service"):
        run("/bin/sh", "-ec", \#(String(reflecting: pointerSetup + "\ncursor set 720 450")))
    run("systemd-run", "--user", "--quiet", "--unit=" + unit, "--collect",
        "--property=Type=exec", "--working-directory=" + str(binary.parent),
        *["--setenv=" + k + "=" + v for k, v in env.items()], "--", str(binary),
        "--demo-state", scene, "--color-scheme", theme, "--width", width, "--height", height)
    # The startup overview can reopen after Shell announces its D-Bus name.
    # Recover only during this launch. All observation probes remain read-only.
    def dismiss_startup_overview():
        if not native or desktop != "gnome" or overview_active() is not True:
            return False
        pid = main_pid(unit)
        try:
            if pid <= 1 or (Path("/proc") / str(pid) / "exe").readlink() != binary:
                return False
            verify_shell()
        except (OSError, subprocess.SubprocessError):
            return False
        run("busctl", "--user", "set-property", "org.gnome.Shell", "/org/gnome/Shell",
            "org.gnome.Shell", "OverviewActive", "b", "false")
        return True

    dismissals = 0
    for _ in range(100):
        time.sleep(0.1)
        if dismissals < 2 and dismiss_startup_overview():
            dismissals += 1
            time.sleep(0.3)
            continue
        if evidence():
            # Event-driven 50ms readiness polling bounded by the prior fixed settle budget.
            # Requires two consecutive matching evidence snapshots (scene, pid, width, height)
            # and enforces a 0.25s minimum floor on native GNOME so async Preferences can open.
            settle_start = time.monotonic()
            settle_budget = 1.5 if native and desktop == "gnome" else (0.6 if scene == "prefs" else 0.15)
            min_settle = 0.25 if native and desktop == "gnome" else 0.05
            settle_deadline = settle_start + settle_budget
            def same_evidence(a, b):
                if not a or not b:
                    return False
                return all(a.get(k) == b.get(k) for k in ("scene", "pid", "width", "height"))
            result = evidence()
            while True:
                elapsed = time.monotonic() - settle_start
                if result and elapsed >= min_settle and (scene != "prefs" or result.get("scene") == "prefs"):
                    time.sleep(0.05)
                    confirm = evidence()
                    if same_evidence(result, confirm):
                        result = confirm
                        break
                    result = confirm
                if time.monotonic() >= settle_deadline:
                    break
                time.sleep(0.05)
                result = evidence()
            if result:
                print(json.dumps(result))
                break
        elif not main_pid(unit):
            raise SystemExit("Faber: The client exited. Inspect journalctl --user -u " + unit + " in the guest.")
    else:
        run("systemctl", "--user", "stop", unit)
        raise SystemExit("Faber: No visible client window appeared on the preview compositor.")
    """#

    private static let common = #"""
    import json, os, re, subprocess, sys, time
    from pathlib import Path
    desktop = sys.argv[1]
    if desktop not in ("gnome", "kde") or Path("/etc/faber-desktop").read_text().strip() != desktop:
        raise SystemExit("Faber: Wrong guest profile.")
    runtime = Path("/run/user") / str(os.getuid())
    os.environ["XDG_RUNTIME_DIR"] = str(runtime)
    os.environ["DBUS_SESSION_BUS_ADDRESS"] = "unix:path=" + str(runtime / "bus")
    root = Path.home() / ".cache/faber-preview"
    unit = "faber-mochie-" + desktop + ".service"
    executable = Path("linux") / desktop / "build" / ("mochie-" + desktop)

    def run(*args):
        return subprocess.check_output(args, text=True, timeout=10).strip()

    def main_pid(name):
        result = subprocess.run(["systemctl", "--user", "show", name, "-p", "MainPID", "--value"],
                                text=True, capture_output=True, timeout=5)
        return int(result.stdout.strip() or "0")

    compositor = main_pid("faber-sway.service")
    socket = runtime / f"sway-ipc.{os.getuid()}.{compositor}.sock"
    displays = [s.name for s in runtime.glob("wayland-*") if s.is_socket() and s.name != "wayland-faber"]
    native = Path("/etc/faber-native-shell").is_file()
    if not compositor or not socket.is_socket() or len(displays) != 1:
        raise SystemExit("Faber: The guest requires a single running virtual display.")
    display = "wayland-faber" if native else displays[0]
    shell = ("\#(compositor(native: true, gnome: true))" if desktop == "gnome" else "\#(compositor(native: true, gnome: false))") if native else "\#(compositor(native: false, gnome: false))"

    def sway(*args):
        return json.loads(run("swaymsg", "-s", str(socket), "-r", *args))

    def visible(node, pid):
        if node.get("pid") == pid and node.get("visible") and node.get("app_id") == "im.mochie.app." + desktop:
            return True
        return any(visible(child, pid) for child in node.get("nodes", []) + node.get("floating_nodes", []))

    def bus_owner(name, executable):
        answer = run("busctl", "--user", "call", "org.freedesktop.DBus", "/org/freedesktop/DBus",
                     "org.freedesktop.DBus", "GetConnectionUnixProcessID", "s", name)
        pid = int(answer.split()[1])
        proc = Path("/proc") / str(pid)
        try:
            actual = (proc / "exe").readlink()
        except PermissionError:
            # KWin restricts access to /proc/PID/exe. Still require the service
            # PID, D-Bus owner, socket peer and configured executable to agree.
            if executable != "kwin_wayland" or (proc / "comm").read_text().strip() != executable:
                raise
            actual = Path((proc / "cmdline").read_bytes().split(b"\0")[0].decode())
        if actual != Path("/usr/bin") / executable:
            raise SystemExit("Faber: Wrong process owns the desktop session.")
        return pid

    def verify_shell():
        if displays != ["wayland-1"] or not (runtime / "wayland-faber").is_socket():
            raise SystemExit("Faber: Missing native desktop or capture socket.")
        run("systemctl", "--user", "is-active", "--quiet", "faber-sway.service")
        run("systemctl", "--user", "is-active", "--quiet", "faber-shell.service")
        import socket as ipc, struct
        if desktop == "gnome":
            owner = bus_owner("org.gnome.Shell", "gnome-shell")
        else:
            owner = bus_owner("org.kde.KWin", "kwin_wayland")
            bus_owner("org.kde.plasmashell", "plasmashell")
        with ipc.socket(ipc.AF_UNIX, ipc.SOCK_STREAM) as connection:
            connection.settimeout(2)
            connection.connect(str(runtime / display))
            peer, uid, _ = struct.unpack("3i", connection.getsockopt(ipc.SOL_SOCKET, ipc.SO_PEERCRED, 12))
        if peer != owner or uid != os.getuid() or owner != main_pid("faber-shell.service"):
            raise SystemExit("Faber: Desktop shell and Wayland display ownership disagree.")

    def require_shell():
        try:
            verify_shell()
        except (OSError, subprocess.SubprocessError, ValueError):
            raise SystemExit("Faber: Native desktop unavailable. Inspect faber-shell.service in the guest.")

    def overview_active():
        try:
            state = run("busctl", "--user", "get-property", "org.gnome.Shell",
                        "/org/gnome/Shell", "org.gnome.Shell", "OverviewActive")
        except (OSError, subprocess.SubprocessError):
            return None
        return {"b true": True, "b false": False}.get(state)

    def native_window(pid, console=False):
        # Bind the client to this shell, then require a live accessible top-level window.
        if not console and desktop == "gnome" and overview_active() is not False:
            return False
        env = Path(f"/proc/{pid}/environ").read_bytes().split(b"\0")
        session = b"GNOME" if desktop == "gnome" else b"KDE"
        if not {b"WAYLAND_DISPLAY=wayland-faber", b"XDG_SESSION_TYPE=wayland",
                b"XDG_CURRENT_DESKTOP=" + session}.issubset(env):
            return False
        if console:
            return True
        import gi
        gi.require_version("Atspi", "2.0")
        from gi.repository import Atspi
        tree = Atspi.get_desktop(0)
        for index in range(tree.get_child_count()):
            app = tree.get_child_at_index(index)
            if not app or app.get_process_id() != pid:
                continue
            for i in range(app.get_child_count()):
                window = app.get_child_at_index(i)
                if not window:
                    continue
                states = window.get_state_set()
                if states.contains(Atspi.StateType.VISIBLE) and states.contains(Atspi.StateType.SHOWING):
                    return True
        return False

    def evidence(console=False):
        try:
            return client_evidence(console=console)
        except OSError:
            # A process may exit between MainPID and any /proc read.
            return None

    def client_evidence(console=False):
        pid = main_pid(unit)
        if pid <= 1 or not (native_window(pid, console) if native else visible(sway("-t", "get_tree"), pid)):
            return None
        proc = Path("/proc") / str(pid)
        binary = (proc / "exe").readlink()
        key = binary.parents[3].name
        if not re.fullmatch("[a-f0-9]{64}", key) or binary != root / key / executable:
            return None
        libs = (proc / "maps").read_text()
        required = (["libgtk-4.so", "libadwaita-1.so"] if desktop == "gnome" else
                    ["libmochie_kde_bridge.so", "libQt6Quick.so", "libQt6Core.so"])
        if not all(name in libs for name in required):
            return None
        argv = (proc / "cmdline").read_bytes().decode().rstrip("\0").split("\0")
        if argv[1::2] != ["--demo-state", "--color-scheme", "--width", "--height"]:
            return None
        scene, theme, width, height = argv[2::2]
        # grim -s 1 captures the complete logical monitor. A nested client's
        # requested window dimensions are independent of this coordinate space.
        outputs = [o["rect"] for o in sway("-t", "get_outputs") if o.get("active")]
        if len(outputs) != 1:
            raise SystemExit("Faber: Expected one active preview monitor.")
        pixels = [outputs[0]["width"], outputs[0]["height"]]
        return dict(monitorPixels=pixels, desktop=desktop, projectKey=key, pid=pid, appID="im.mochie.app." + desktop,
                    toolkit="gtk4" if desktop == "gnome" else "kirigami", observedDesktop=shell,
                    nativeDesktop=native, scene=scene, theme=theme, width=int(width), height=int(height))
    """#
}
