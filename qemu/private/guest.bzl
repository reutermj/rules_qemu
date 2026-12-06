"""Guest settings, transitions and the payload helper behind `qemu_guest_platform`.

A guest is an ordinary `platform` whose `flags` set the rules_qemu guest
settings below. A rule that runs something in a guest transitions a hidden
helper (`qemu_guest_payload`) to `platforms = [guest]`. The helper reads the
guest settings, resolves the system exec toolchain, and builds the payload back
on the guest's base platform with every guest setting reset, so payloads for
guests that share a base share one configuration with a plain
`--platforms=<base>` build.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("//qemu:declare_toolchains.bzl", "SYSTEM_TARGET_TO_QEMU_SYSTEM")

_EXEC_TOOLCHAIN_TYPE = Label("//qemu:exec_toolchain_type")
_PLATFORMS = "//command_line_option:platforms"

# Value of the guest label settings outside a guest.
NO_GUEST_FILE = Label("//qemu/private:no_guest_file")

# Every guest setting, keyed by the attribute of `qemu_guest_platform` that
# sets it. Each one is a setting a guest platform may set, and the payload
# edge resets all of them, so adding a setting here keeps the two in step.
GUEST_SETTINGS = {
    "system_target": struct(flag = str(Label("//qemu:system_target")), default = ""),
    "base": struct(flag = str(Label("//qemu:build_platform")), default = NO_GUEST_FILE),
    "machine": struct(flag = str(Label("//qemu:machine")), default = ""),
    "accel": struct(flag = str(Label("//qemu:accel")), default = []),
    "append": struct(flag = str(Label("//qemu:append")), default = ""),
    "disk": struct(flag = str(Label("//qemu:guest_disk")), default = NO_GUEST_FILE),
    "kernel": struct(flag = str(Label("//qemu:guest_kernel")), default = NO_GUEST_FILE),
    "initrd": struct(flag = str(Label("//qemu:guest_initrd")), default = NO_GUEST_FILE),
    "bios": struct(flag = str(Label("//qemu:guest_bios")), default = NO_GUEST_FILE),
}

_BUILD_PLATFORM = GUEST_SETTINGS["base"].flag

# The `@platforms//cpu` constraints each system target can run. A guest adds
# the first one to its base; a base that already names a CPU must name one of
# these.
SYSTEM_TARGET_CPUS = {
    "aarch64-softmmu": ["aarch64", "arm64"],
    "arm-softmmu": ["arm", "armv7", "aarch32"],
    "i386-softmmu": ["x86_32", "i386"],
    "mips64-softmmu": ["mips64"],
    "ppc-softmmu": ["ppc", "ppc32"],
    "ppc64-softmmu": ["ppc64le"],
    "riscv32-softmmu": ["riscv32"],
    "riscv64-softmmu": ["riscv64"],
    "s390x-softmmu": ["s390x"],
    "x86_64-softmmu": ["x86_64"],
}

def _check_cpu_table():
    missing = [t for t in SYSTEM_TARGET_TO_QEMU_SYSTEM if t not in SYSTEM_TARGET_CPUS]
    if missing:
        fail("SYSTEM_TARGET_CPUS is missing {}".format(missing))

_check_cpu_table()

_ALL_CPUS = sorted({cpu: None for cpus in SYSTEM_TARGET_CPUS.values() for cpu in cpus}.keys())

QemuGuestInfo = provider(
    doc = "The guest a `qemu_guest_payload` helper was built for, and its payload.",
    fields = {
        "accel": "List of QEMU accelerators, tried in order.",
        "append": "Kernel command line from the guest, or an empty string.",
        "bios": "The guest's -bios image File, or None.",
        "data_anchor": "The share/qemu directory to pass to -L.",
        "data_files": "Depset of the QEMU firmware and data files.",
        "disk": "The guest's disk image File, or None.",
        "emulator": "The qemu-system-* executable File.",
        "initrd": "The guest's -initrd File, or None.",
        "kernel": "The guest's -kernel File, or None.",
        "machine": "QEMU machine type.",
        "payload": "The payload Target, built for the guest's base platform, or None.",
        "system_target": "The QEMU softmmu target, such as x86_64-softmmu.",
    },
)

def _to_guest_impl(_settings, attr):
    return {_PLATFORMS: [str(attr.guest)]}

# For the rule that runs a guest: put its `qemu_guest_payload` helper in the
# guest configuration. The rule must have a `guest` label attribute.
to_guest_transition = transition(
    implementation = _to_guest_impl,
    inputs = [],
    outputs = [_PLATFORMS],
)

_RESET_OUTPUTS = [_PLATFORMS] + [s.flag for s in GUEST_SETTINGS.values()]

def _to_base_impl(settings, _attr):
    base = settings[_BUILD_PLATFORM]
    if str(base) == str(NO_GUEST_FILE):
        # Not in a guest, e.g. the helper was built by hand. Change nothing;
        # the helper reports the problem.
        return {key: settings[key] for key in _RESET_OUTPUTS}
    reset = {s.flag: s.default for s in GUEST_SETTINGS.values()}
    reset[_PLATFORMS] = [str(base)]
    return reset

_to_base_transition = transition(
    implementation = _to_base_impl,
    inputs = _RESET_OUTPUTS,
    outputs = _RESET_OUTPUTS,
)

_GuestBaseInfo = provider(
    doc = "What the payload configuration's target platform looks like.",
    fields = {
        "cpus": "Names of the @platforms//cpu constraints the platform has.",
        "platform": "Label of the target platform, as the configuration names it.",
    },
)

def _guest_base_probe_impl(ctx):
    # Some @platforms//cpu names are aliases of others, so dedupe by the name
    # they resolve to.
    cpus = {
        cpu.label.name: None
        for cpu in ctx.attr._cpus
        if ctx.target_platform_has_constraint(cpu[platform_common.ConstraintValueInfo])
    }
    return [_GuestBaseInfo(
        cpus = list(cpus),
        platform = ctx.fragments.platform.platform,
    )]

guest_base_probe = rule(
    implementation = _guest_base_probe_impl,
    attrs = {
        "_cpus": attr.label_list(
            default = [Label("@platforms//cpu:" + cpu) for cpu in _ALL_CPUS],
            providers = [platform_common.ConstraintValueInfo],
        ),
    },
    fragments = ["platform"],
    doc = "Reports the target platform of the payload configuration.",
)

def _single_file(ctx, attr_name):
    files = getattr(ctx.files, attr_name)
    if len(files) > 1:
        fail("guest {} must be a single file, got {}".format(
            attr_name.removeprefix("_"),
            [f.short_path for f in files],
        ))
    return files[0] if files else None

def _qemu_guest_payload_impl(ctx):
    build_platform = ctx.attr._build_platform
    system_target = ctx.attr._system_target[BuildSettingInfo].value
    if platform_common.PlatformInfo not in build_platform or not system_target:
        fail("no guest selected: {} must be built through a rule that runs a qemu_guest_platform".format(ctx.label))

    base = ctx.attr._base_probe[0][_GuestBaseInfo]
    base_label = build_platform.label
    if base.platform != base_label:
        fail("qemu_guest_platform base {} is not a platform target; name the platform itself ({}) so payloads share its configuration".format(
            base.platform,
            base_label,
        ))
    cpus = SYSTEM_TARGET_CPUS[system_target]
    if base.cpus and not [cpu for cpu in base.cpus if cpu in cpus]:
        fail("qemu_guest_platform base {} has CPU {}, but system_target {} runs {}".format(
            base.platform,
            ", ".join(base.cpus),
            system_target,
            ", ".join(cpus),
        ))

    toolchain = ctx.toolchains[_EXEC_TOOLCHAIN_TYPE]
    if not toolchain:
        fail("no QEMU system toolchain for {} on this execution platform".format(system_target))
    if toolchain.system_target != system_target:
        fail("guest wants {}, but the resolved QEMU system toolchain is {}".format(
            system_target,
            toolchain.system_target,
        ))

    payload = ctx.attr.payload[0] if ctx.attr.payload else None
    return [
        QemuGuestInfo(
            accel = ctx.attr._accel[BuildSettingInfo].value or [toolchain.accel],
            append = ctx.attr._append[BuildSettingInfo].value,
            bios = _single_file(ctx, "_bios"),
            data_anchor = toolchain.system_data_anchor,
            data_files = toolchain.system_data_files,
            disk = _single_file(ctx, "_disk"),
            emulator = toolchain.qemu_system,
            initrd = _single_file(ctx, "_initrd"),
            kernel = _single_file(ctx, "_kernel"),
            machine = ctx.attr._machine[BuildSettingInfo].value or toolchain.machine,
            payload = payload,
            system_target = system_target,
        ),
        DefaultInfo(files = payload[DefaultInfo].files if payload else depset()),
    ]

_qemu_guest_payload = rule(
    implementation = _qemu_guest_payload_impl,
    attrs = {
        "payload": attr.label(
            cfg = _to_base_transition,
            doc = "Built for the guest's base platform, with no guest settings.",
        ),
        "_accel": attr.label(default = "//qemu:accel"),
        "_append": attr.label(default = "//qemu:append"),
        "_base_probe": attr.label(
            cfg = _to_base_transition,
            default = "//qemu/private:guest_base_probe",
        ),
        "_bios": attr.label(default = "//qemu:guest_bios", allow_files = True),
        "_build_platform": attr.label(default = "//qemu:build_platform"),
        "_disk": attr.label(default = "//qemu:guest_disk", allow_files = True),
        "_initrd": attr.label(default = "//qemu:guest_initrd", allow_files = True),
        "_kernel": attr.label(default = "//qemu:guest_kernel", allow_files = True),
        "_machine": attr.label(default = "//qemu:machine"),
        "_system_target": attr.label(default = "//qemu:system_target"),
    },
    toolchains = [config_common.toolchain_type(_EXEC_TOOLCHAIN_TYPE, mandatory = False)],
    doc = "Reads the guest it is built for and builds its payload on the guest's base platform.",
)

def qemu_guest_payload(*, name, payload = None, testonly = False, **kwargs):
    """Declares the hidden helper that a guest-running rule depends on.

    The depending rule reaches it through `to_guest_transition`. Tagged manual,
    because it only builds inside a guest.

    Args:
        name: Name of the helper, by convention `<target>.payload`.
        payload: Optional target to build for the guest's base platform.
        testonly: Set for tests, so the payload may be a test or testonly.
        **kwargs: Passed to the rule, e.g. visibility.
    """
    _qemu_guest_payload(
        name = name,
        payload = payload,
        tags = ["manual"],
        testonly = testonly,
        **kwargs
    )
