"""Analysis tests for qemu_system_test."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

_PLATFORMS = "//command_line_option:platforms"

def _to_platform_impl(_settings, attr):
    return {_PLATFORMS: [str(attr.platform)]}

_to_platform = transition(
    implementation = _to_platform_impl,
    inputs = [],
    outputs = [_PLATFORMS],
)

def _platform_file_impl(ctx):
    return [DefaultInfo(files = depset(ctx.files.target))]

platform_file = rule(
    implementation = _platform_file_impl,
    attrs = {
        "platform": attr.label(mandatory = True),
        "target": attr.label(mandatory = True, allow_files = True, cfg = _to_platform),
    },
    doc = "Forwards `target` built for `platform`, as `--platforms=<platform>` would build it.",
)

def _runner_substitutions(env):
    actions = [
        action
        for action in analysistest.target_actions(env)
        if action.mnemonic == "TemplateExpand"
    ]
    asserts.equals(env, 1, len(actions), "expected one runner template action")
    return actions[0].substitutions

def _runfile(target, basename):
    for file in target[DefaultInfo].default_runfiles.files.to_list():
        if file.basename == basename:
            return file
    fail("{} is not in the runfiles of {}".format(basename, target.label))

def _assert_contains(env, haystack, needle):
    asserts.true(
        env,
        needle in haystack,
        "expected to find\n{}\nin\n{}".format(needle, haystack),
    )

def _assert_built_for_base(env, target, plain, basename):
    want = plain[DefaultInfo].files.to_list()[0].root.path
    got = _runfile(target, basename).root.path
    asserts.equals(env, want, got, "{} was not built for the guest's base platform".format(basename))
    asserts.false(
        env,
        got == target[DefaultInfo].files_to_run.executable.root.path,
        "{} shares the runner's configuration".format(basename),
    )

def _drive(index, format):
    return "  '-drive'\n  \"file=$(qemu_opt_escape \"${{drive_{}}}\")\"',format={},if=virtio,snapshot=on'\n".format(index, format)

def _disk_guest_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    subs = _runner_substitutions(env)
    resolve = subs["{{RESOLVE}}"]
    args = subs["{{ARGS}}"]

    _assert_contains(env, resolve, "qemu=\"$(rlocation '")
    _assert_contains(env, resolve, "/bin/qemu-system-x86_64')\"")
    _assert_contains(env, resolve, "/share/qemu')\"")
    _assert_contains(env, args, "  '-L'\n  \"${system_data}\"\n")

    # The guest's accel replaces the toolchain's.
    _assert_contains(env, args, "  '-machine'\n  'pc'\n  '-accel'\n  'tcg'\n  '-nodefaults'\n")
    _assert_contains(env, args, "\n".join([
        "  '-nodefaults'",
        "  '-display'",
        "  'none'",
        "  '-monitor'",
        "  'none'",
        "  '-serial'",
        "  'stdio'",
        "  '-no-reboot'",
    ]))

    # The target's append follows the guest's.
    _assert_contains(env, args, "  '-append'\n  'console=ttyS0 msg='\\''hi'\\'''\n")

    # The guest's disk comes first, then the target's drives.
    _assert_contains(env, resolve, "drive_0=\"$(rlocation '_main/qemu/tests/guest_disk.img')\"")
    _assert_contains(env, resolve, "drive_1=\"$(rlocation '_main/qemu/tests/data.qcow2')\"")
    _assert_contains(env, resolve, "drive_2=\"$(rlocation '_main/qemu/tests/data.img')\"")
    _assert_contains(env, args, _drive(0, "raw") + _drive(1, "qcow2") + _drive(2, "raw"))

    asserts.true(env, args.endswith("  '-device'\n  'isa-debug-exit,iobase=0xf4,iosize=0x01'"), args)
    for flag in ["-bios", "-kernel", "-initrd"]:
        asserts.false(env, flag in args, "the guest has no " + flag)

    _assert_built_for_base(env, target, ctx.attr.plain, "data.qcow2")

    # success_exit_code defaults to 0; env and env_inherit reach the test.
    asserts.equals(env, "0", subs["{{SUCCESS_EXIT_CODE}}"])
    run_env = target[RunEnvironmentInfo]
    asserts.equals(env, {"QEMU_AUDIO_DRV": "none"}, run_env.environment)
    asserts.equals(env, ["HOME"], run_env.inherited_environment)

    return analysistest.end(env)

_disk_guest_test = analysistest.make(
    _disk_guest_test_impl,
    attrs = {"plain": attr.label(mandatory = True)},
)

def _kernel_guest_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    subs = _runner_substitutions(env)
    resolve = subs["{{RESOLVE}}"]
    args = subs["{{ARGS}}"]

    _assert_contains(env, resolve, "/bin/qemu-system-aarch64')\"")

    # Machine and accel default to the toolchain's: KVM, falling back to TCG.
    _assert_contains(env, args, "  '-machine'\n  'virt'\n  '-accel'\n  'kvm'\n  '-accel'\n  'tcg'\n  '-nodefaults'\n")
    _assert_contains(env, args, "  '-bios'\n  \"${bios}\"\n  '-kernel'\n  \"${kernel}\"\n  '-initrd'\n  \"${initrd}\"\n  '-append'\n  'earlycon'")

    # The target's kernel and initrd replace the guest's.
    _assert_contains(env, resolve, "kernel=\"$(rlocation '_main/qemu/tests/kernel.bin')\"")
    _assert_contains(env, resolve, "initrd=\"$(rlocation '_main/qemu/tests/initrd.img')\"")
    _assert_contains(env, resolve, "bios=\"$(rlocation '_main/qemu/tests/bios.bin')\"")
    asserts.false(env, "guest_vmlinuz" in resolve, "the guest's kernel was not replaced")
    asserts.false(env, "guest_initrd" in resolve, "the guest's initrd was not replaced")
    asserts.false(env, "-drive" in args, "the guest has no drives")

    _assert_built_for_base(env, target, ctx.attr.plain, "kernel.bin")
    asserts.equals(env, "67", subs["{{SUCCESS_EXIT_CODE}}"])

    return analysistest.end(env)

_kernel_guest_test = analysistest.make(
    _kernel_guest_test_impl,
    attrs = {"plain": attr.label(mandatory = True)},
)

def qemu_system_test_analysis_suite(name):
    _disk_guest_test(
        name = name + "_disk_guest",
        plain = ":plain_data_qcow2",
        target_under_test = ":disk_guest",
    )
    _kernel_guest_test(
        name = name + "_kernel_guest",
        plain = ":plain_kernel",
        target_under_test = ":kernel_guest",
    )
    native.test_suite(
        name = name,
        tests = [
            name + "_disk_guest",
            name + "_kernel_guest",
        ],
    )
