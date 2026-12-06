"""qemu_system_test: boots a qemu_guest_platform and passes on the expected exit code.

The guest owns the emulator, firmware, machine, accelerators and its own boot
files; they reach the rule as `QemuGuestInfo` from the hidden `<name>.payload`
helper. The target's own files (`test`, `kernel`, `initrd`, `drives`) are
bundled in `<name>.files`, which the helper builds for the guest's base
platform.
"""

load(":guest.bzl", "QemuGuestInfo", "qemu_guest_payload", "to_guest_transition")

# Flags every guest gets: no default devices, no display or monitor, the guest
# console on stdout, and QEMU exits instead of rebooting.
_DEFAULT_QEMU_ARGS = [
    "-nodefaults",
    "-display",
    "none",
    "-monitor",
    "none",
    "-serial",
    "stdio",
    "-no-reboot",
]

_SystemFilesInfo = provider(
    doc = "Files a qemu_system_test adds to its guest's.",
    fields = {
        "drives": "List of disk image Files, attached after the guest's disk.",
        "initrd": "The -initrd File, or None to use the guest's.",
        "kernel": "The -kernel File, or None to use the guest's.",
    },
)

def _system_files_impl(ctx):
    return [
        _SystemFilesInfo(
            drives = ctx.files.drives,
            initrd = ctx.file.initrd,
            kernel = ctx.file.kernel,
        ),
        DefaultInfo(
            files = depset(ctx.files.drives + ctx.files.initrd + ctx.files.kernel + ctx.files.test),
            runfiles = ctx.runfiles(files = ctx.files.test).merge_all([
                test[DefaultInfo].default_runfiles
                for test in [ctx.attr.test]
                if test
            ]),
        ),
    ]

_system_files = rule(
    implementation = _system_files_impl,
    attrs = {
        "drives": attr.label_list(allow_files = True),
        "initrd": attr.label(allow_single_file = True),
        "kernel": attr.label(allow_single_file = True),
        "test": attr.label(),
    },
    doc = "Bundles a qemu_system_test's own files, so the payload helper builds them for the guest's base.",
)

def _rlocation_path(ctx, file):
    if file.short_path.startswith("../"):
        return file.short_path[3:]
    return "{}/{}".format(ctx.workspace_name, file.short_path)

def _shell_quote(s):
    return "'" + s.replace("'", "'\\''") + "'"

def _resolve(ctx, resolve, name, file):
    """Adds a runner line resolving `file` into `name`; returns its expansion."""
    resolve.append('{}="$(rlocation {})"'.format(name, _shell_quote(_rlocation_path(ctx, file))))
    return '"${{{}}}"'.format(name)

def _drive_format(file):
    return "qcow2" if file.extension == "qcow2" else "raw"

def _qemu_system_test_impl(ctx):
    guest = ctx.attr.payload[0][QemuGuestInfo]
    files = guest.payload[_SystemFilesInfo]

    # Each runfile is resolved into a shell variable before QEMU's argv is
    # built, so a missing file stops the runner instead of reaching QEMU.
    resolve = []
    _resolve(ctx, resolve, "qemu", guest.emulator)
    args = [
        "'-L'",
        _resolve(ctx, resolve, "system_data", guest.data_anchor),
        "'-machine'",
        _shell_quote(guest.machine),
    ]
    for accel in guest.accel:
        args += ["'-accel'", _shell_quote(accel)]
    args += [_shell_quote(arg) for arg in _DEFAULT_QEMU_ARGS]

    boot_files = []
    for flag, file in [
        ("-bios", guest.bios),
        ("-kernel", files.kernel or guest.kernel),
        ("-initrd", files.initrd or guest.initrd),
    ]:
        if file:
            boot_files.append(file)
            args += [_shell_quote(flag), _resolve(ctx, resolve, flag[1:], file)]

    append = " ".join([a for a in [guest.append, ctx.attr.append] if a])
    if append:
        args += ["'-append'", _shell_quote(append)]

    drives = ([guest.disk] if guest.disk else []) + files.drives
    for i, drive in enumerate(drives):
        boot_files.append(drive)
        var = "drive_{}".format(i)
        _resolve(ctx, resolve, var, drive)
        args += [
            "'-drive'",
            '"file=$(qemu_opt_escape "${{{}}}")"{}'.format(
                var,
                _shell_quote(",format={},if=virtio,snapshot=on".format(_drive_format(drive))),
            ),
        ]

    args += [_shell_quote(arg) for arg in ctx.attr.qemu_args]

    executable = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.expand_template(
        template = ctx.file._runner_template,
        output = executable,
        substitutions = {
            "{{ARGS}}": "\n".join(["  " + arg for arg in args]),
            "{{RESOLVE}}": "\n".join(resolve),
            "{{SUCCESS_EXIT_CODE}}": str(ctx.attr.success_exit_code),
        },
        is_executable = True,
    )

    runfiles = ctx.runfiles(
        files = [guest.emulator, guest.data_anchor] + boot_files,
        transitive_files = guest.data_files,
    ).merge(guest.payload[DefaultInfo].default_runfiles)

    return [
        DefaultInfo(
            executable = executable,
            files = depset([executable]),
            runfiles = runfiles,
        ),
        RunEnvironmentInfo(
            environment = ctx.attr.env,
            inherited_environment = ctx.attr.env_inherit,
        ),
    ]

_qemu_system_test = rule(
    implementation = _qemu_system_test_impl,
    attrs = {
        "append": attr.string(
            doc = "Kernel command line, added after the guest's `append`.",
        ),
        "env": attr.string_dict(
            doc = "Environment variables for the runner and QEMU.",
        ),
        "env_inherit": attr.string_list(
            doc = "Environment variables to inherit from the shell `bazel test` runs in.",
        ),
        "guest": attr.label(mandatory = True),
        "payload": attr.label(
            cfg = to_guest_transition,
            mandatory = True,
            providers = [QemuGuestInfo],
        ),
        "qemu_args": attr.string_list(
            doc = "Extra QEMU arguments, appended after the generated ones.",
        ),
        "success_exit_code": attr.int(
            default = 0,
            doc = "QEMU exit code that means the test passed. Any other code fails, including 0 when this is not 0. " +
                  "x86 `isa-debug-exit` turns a guest value `v` into `(v << 1) | 1`, so `v = 0x21` gives 67.",
        ),
        "_runner_template": attr.label(
            allow_single_file = True,
            default = "//qemu/private:qemu_system_runner.sh.tpl",
        ),
    },
    test = True,
)

def _qemu_system_test_macro_impl(name, visibility, guest, test, kernel, initrd, drives, **kwargs):
    _system_files(
        name = name + ".files",
        drives = drives,
        initrd = initrd,
        kernel = kernel,
        tags = ["manual"],
        test = test,
        testonly = True,
    )
    qemu_guest_payload(
        name = name + ".payload",
        payload = name + ".files",
        testonly = True,
    )
    _qemu_system_test(
        name = name,
        visibility = visibility,
        guest = guest,
        payload = name + ".payload",
        **kwargs
    )

qemu_system_test = macro(
    doc = """Boots a `qemu_guest_platform` under its QEMU system emulator as a test.

The test passes when QEMU exits with `success_exit_code`. Any other exit code
fails it with `rules_qemu: guest exited <rc>, expected <n>`. The guest console
(`-serial stdio`) goes to the test log and to `serial.log` in the test's
undeclared outputs. Bazel's `size` and `timeout` apply, and on timeout QEMU is
stopped with the test.

The guest supplies the emulator, firmware (`-L`), machine, accelerators,
`-bios` and its own disk, kernel, initrd and kernel command line. This target's
`kernel` and `initrd` replace the guest's, its `drives` are attached after the
guest's disk, and its `append` follows the guest's. They, and `test`, are built
for the guest's base platform.

The argv is:

    qemu-system-<arch> -L <share/qemu> -machine <machine> -accel <a>...
        -nodefaults -display none -monitor none -serial stdio -no-reboot
        [-bios <bios>] [-kernel <kernel>] [-initrd <initrd>] [-append <cmdline>]
        [-drive file=<disk>,format=<qcow2|raw>,if=virtio,snapshot=on]...
        <qemu_args>... <args>...
""",
    implementation = _qemu_system_test_macro_impl,
    inherit_attrs = _qemu_system_test,
    attrs = {
        "guest": attr.label(
            mandatory = True,
            configurable = False,
            doc = "The `qemu_guest_platform` to boot.",
        ),
        "test": attr.label(
            doc = "Test payload built for the guest's base platform and added to the runfiles, " +
                  "for guests whose own boot files run it.",
        ),
        "kernel": attr.label(
            allow_single_file = True,
            doc = "Kernel or boot image passed to `-kernel`. Replaces the guest's kernel.",
        ),
        "initrd": attr.label(
            allow_single_file = True,
            doc = "Initial ramdisk passed to `-initrd`. Replaces the guest's initrd.",
        ),
        "drives": attr.label_list(
            allow_files = True,
            doc = "Disk images attached as virtio drives after the guest's disk, with `snapshot=on` so the guest never writes to them. " +
                  "Files ending in `.qcow2` are attached as qcow2, all others as raw.",
        ),
        "payload": None,
    },
)
