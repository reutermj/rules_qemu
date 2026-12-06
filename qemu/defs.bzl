"""Public API for QEMU system-mode guests. Requires Bazel 8 or later."""

load("//qemu:declare_toolchains.bzl", "SYSTEM_TARGET_TO_QEMU_SYSTEM")
load(
    "//qemu/private:guest.bzl",
    "GUEST_SETTINGS",
    "SYSTEM_TARGET_CPUS",
    _QemuGuestInfo = "QemuGuestInfo",
)
load("//qemu/private:system.bzl", _qemu_system_test = "qemu_system_test")

QemuGuestInfo = _QemuGuestInfo

qemu_system_test = _qemu_system_test

def _flag(attr_name, value):
    return "--{}={}".format(GUEST_SETTINGS[attr_name].flag, value)

def _qemu_guest_platform_impl(name, visibility, base, system_target, disk, kernel, initrd, bios, append, machine, accel):
    if system_target not in SYSTEM_TARGET_TO_QEMU_SYSTEM:
        fail("qemu_guest_platform {}: system_target {} is not one of {}".format(
            name,
            repr(system_target),
            sorted(SYSTEM_TARGET_TO_QEMU_SYSTEM),
        ))
    for a in accel:
        if not a or "," in a:
            fail("qemu_guest_platform {}: accel entries must be single accelerator names, got {}".format(name, repr(a)))

    flags = [
        _flag("system_target", system_target),
        _flag("base", base),
    ]
    for attr_name, value in [
        ("disk", disk),
        ("kernel", kernel),
        ("initrd", initrd),
        ("bios", bios),
        ("append", append),
        ("machine", machine),
    ]:
        if value:
            flags.append(_flag(attr_name, value))
    if accel:
        flags.append(_flag("accel", ",".join(accel)))

    native.platform(
        name = name,
        visibility = visibility,
        parents = [base],
        constraint_values = [Label("@platforms//cpu:" + SYSTEM_TARGET_CPUS[system_target][0])],
        flags = flags,
    )

qemu_guest_platform = macro(
    doc = """A guest QEMU can boot, declared once as a platform.

The guest is an ordinary `platform` with `base` as its parent. Its `flags` carry
the guest settings (emulator, machine, accelerators, images), so a rule that
runs a guest only needs the guest's label. Payloads that run in the guest are
built for `base`, not the guest, so they share their configuration with a plain
`--platforms=<base>` build and with every other guest on that base.

The guest adds the `@platforms//cpu` constraint that `system_target` runs, for
bases that leave the CPU open. A base that names a different CPU is an error
when a payload is built.
""",
    implementation = _qemu_guest_platform_impl,
    attrs = {
        "base": attr.label(
            mandatory = True,
            configurable = False,
            doc = "The platform the guest runs, e.g. `//platforms:linux_x86_64`. Payloads are built for it. " +
                  "Must be a `platform` target, not an alias, or payloads stop sharing its configuration.",
        ),
        "system_target": attr.string(
            mandatory = True,
            configurable = False,
            doc = "QEMU softmmu target that emulates the guest, e.g. `x86_64-softmmu`.",
        ),
        "disk": attr.label(
            allow_single_file = True,
            configurable = False,
            doc = "Disk image the guest boots from.",
        ),
        "kernel": attr.label(
            allow_single_file = True,
            configurable = False,
            doc = "Kernel passed to `-kernel`.",
        ),
        "initrd": attr.label(
            allow_single_file = True,
            configurable = False,
            doc = "Initial ramdisk passed to `-initrd`.",
        ),
        "bios": attr.label(
            allow_single_file = True,
            configurable = False,
            doc = "Firmware image passed to `-bios`.",
        ),
        "append": attr.string(
            configurable = False,
            doc = "Kernel command line passed to `-append`.",
        ),
        "machine": attr.string(
            configurable = False,
            doc = "QEMU machine type. Defaults to the toolchain's, e.g. `q35` or `virt`.",
        ),
        "accel": attr.string_list(
            configurable = False,
            doc = "QEMU accelerators, tried in order, each passed as `-accel`. Defaults to the toolchain's, which is `[\"kvm\", \"tcg\"]` unless the toolchain sets its own. Set `[\"tcg\"]` for reproducible runs.",
        ),
    },
)
