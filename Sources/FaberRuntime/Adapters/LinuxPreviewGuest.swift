/// Sent as a fixed argv element to the guest Python interpreter. Inspection
/// deliberately excludes all build and process-management operations.
enum LinuxPreviewGuest {
    static let identity = #"""
    from pathlib import Path
    marker = Path("/etc/faber-desktop")
    mounts = Path("/proc/self/mountinfo").read_text()
    shared = (" - virtiofs ", " - 9p ", " - fuse.sshfs ")
    if marker.is_symlink() or marker.stat().st_uid != 0 or any(fs in mounts for fs in shared):
        raise SystemExit(1)
    print(marker.read_text().strip())
    """#

    static let probe = common + "\n" + #"""
    result = evidence()
    if not result:
        raise SystemExit("Faber: No visible preview window matching the running client.")
    print(json.dumps(result))
    """#

    static let launch = common + "\n" + #"""
    import fcntl, shutil
    key, scene, theme, width, height, staging = sys.argv[2:]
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
                build = subprocess.run(["make", "-C", "linux/" + desktop, "build"],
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

    mode = sway("output HEADLESS-1 mode --custom " + width + "x" + height)
    if not mode or not all(command.get("success") for command in mode):
        raise SystemExit("Faber: Could not set the headless output dimensions.")
    env = dict(WAYLAND_DISPLAY=display, XDG_RUNTIME_DIR=str(runtime), XDG_SESSION_TYPE="wayland",
               XDG_CONFIG_HOME=str(config), XDG_DATA_HOME=str(state / "data"),
               XDG_STATE_HOME=str(state / "state"), XDG_CACHE_HOME=str(state / "cache"),
               DBUS_SESSION_BUS_ADDRESS="unix:path=" + str(runtime / "bus"))
    if desktop == "gnome":
        env.update(GDK_BACKEND="wayland", GSK_RENDERER="cairo", GTK_A11Y="atspi")
    else:
        env.update(QT_QPA_PLATFORM="wayland", QT_QUICK_BACKEND="software",
                   QT_STYLE_OVERRIDE="Breeze", QT_LINUX_ACCESSIBILITY_ALWAYS_ON="1")
        if theme != "system":
            env["KDE_COLOR_SCHEME_PATH"] = str(scheme)
    run("systemd-run", "--user", "--quiet", "--unit=" + unit, "--collect",
        "--property=Type=exec", "--working-directory=" + str(binary.parent),
        *["--setenv=" + k + "=" + v for k, v in env.items()], "--", str(binary),
        "--demo-state", scene, "--color-scheme", theme, "--width", width, "--height", height)
    for _ in range(100):
        time.sleep(0.1)
        if evidence():
            # Both clients open Preferences asynchronously after creating their main window.
            time.sleep(0.6 if scene == "prefs" else 0.15)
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
    displays = [s.name for s in runtime.glob("wayland-*") if s.is_socket()]
    if not compositor or not socket.is_socket() or len(displays) != 1:
        raise SystemExit("Faber: The guest requires a single running Faber Sway compositor.")
    display = displays[0]

    def sway(*args):
        return json.loads(run("swaymsg", "-s", str(socket), "-r", *args))

    def visible(node, pid):
        if node.get("pid") == pid and node.get("visible") and node.get("app_id") == "im.mochie.app." + desktop:
            return True
        return any(visible(child, pid) for child in node.get("nodes", []) + node.get("floating_nodes", []))

    def evidence():
        pid = main_pid(unit)
        if pid <= 1 or not visible(sway("-t", "get_tree"), pid):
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
        return dict(desktop=desktop, projectKey=key, pid=pid, appID="im.mochie.app." + desktop,
                    toolkit="gtk4" if desktop == "gnome" else "kirigami", observedDesktop="sway",
                    nativeDesktop=False, scene=scene, theme=theme, width=int(width), height=int(height))
    """#
}
