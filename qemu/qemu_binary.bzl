"""Rules for running target binaries and tests through QEMU user-mode emulators."""

load("@bazel_lib//lib:transitions.bzl", "platform_transition_binary")
load("@hermetic_launcher//launcher:lib.bzl", "launcher")

_QEMU_TOOLCHAIN_TYPE = Label("//qemu:toolchain_type")

def _qemu_binary_impl(ctx):
    qemu = ctx.toolchains[_QEMU_TOOLCHAIN_TYPE].qemu
    binary = ctx.attr.binary[DefaultInfo]
    binary_executable = binary.files_to_run.executable

    if not binary_executable:
        fail("qemu_binary requires an executable binary")

    executable = ctx.actions.declare_file(ctx.label.name)
    embedded_args, transformed_args = launcher.args_from_entrypoint(
        executable_file = qemu,
    )
    embedded_args, transformed_args = launcher.append_runfile(
        file = binary_executable,
        embedded_args = embedded_args,
        transformed_args = transformed_args,
    )
    launcher.compile_stub(
        ctx = ctx,
        embedded_args = embedded_args,
        transformed_args = transformed_args,
        output_file = executable,
        cfg = "exec",
    )

    runfiles = ctx.runfiles(files = [
        qemu,
        binary_executable,
    ]).merge(binary.default_runfiles)

    providers = [
        DefaultInfo(
            files = depset([executable]),
            executable = executable,
            runfiles = runfiles,
        ),
    ]

    # Starlark executables drop the env and env_inherit of the wrapped target
    # unless they return it themselves.
    if RunEnvironmentInfo in ctx.attr.binary:
        providers.append(ctx.attr.binary[RunEnvironmentInfo])

    return providers

_qemu_binary = rule(
    implementation = _qemu_binary_impl,
    attrs = {
        "binary": attr.label(
            executable = True,
            cfg = "target",
            mandatory = True,
        ),
    },
    executable = True,
    toolchains = [
        _QEMU_TOOLCHAIN_TYPE,
        "@hermetic_launcher//launcher:finalizer_toolchain_type",
        "@hermetic_launcher//launcher:template_exec_toolchain_type",
    ],
)

def qemu_binary(name, binary, target_platform, testonly = False, **kwargs):
    _qemu_binary(
        name = name + "_raw",
        binary = binary,
        tags = ["manual"],
        testonly = testonly,
    )

    platform_transition_binary(
        name = name,
        binary = name + "_raw",
        target_platform = target_platform,
        testonly = testonly,
        **kwargs
    )

def _target_platform_transition_impl(_settings, attr):
    return {"//command_line_option:platforms": str(attr.target_platform)}

_target_platform_transition = transition(
    implementation = _target_platform_transition_impl,
    inputs = [],
    outputs = ["//command_line_option:platforms"],
)

def _qemu_test_impl(ctx):
    raw = ctx.attr.raw[0]
    default_info = raw[DefaultInfo]

    # Bazel requires a test's executable to be created by the test rule itself.
    executable = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.symlink(
        output = executable,
        target_file = default_info.files_to_run.executable,
        is_executable = True,
    )

    providers = [
        DefaultInfo(
            files = depset([executable]),
            executable = executable,
            runfiles = ctx.runfiles([executable]).merge(default_info.default_runfiles),
        ),
    ]
    if RunEnvironmentInfo in raw:
        providers.append(raw[RunEnvironmentInfo])

    return providers

# Unlike bazel_lib's platform_transition_test, the transition is outgoing. The
# test itself stays on the host platform, so Bazel runs it on a host executor
# instead of looking for an execution platform that matches the guest.
_qemu_test = rule(
    implementation = _qemu_test_impl,
    attrs = {
        "raw": attr.label(
            cfg = _target_platform_transition,
            executable = True,
            mandatory = True,
        ),
        "target_platform": attr.label(mandatory = True),
    },
    test = True,
)

def qemu_test(name, test, target_platform, **kwargs):
    """Runs a test built for target_platform under the matching qemu-user emulator.

    The guest's exit code is the test result. qemu-user passes the host
    environment through, so TEST_TMPDIR, XML_OUTPUT_FILE and the sharding
    variables reach the guest unchanged. The env and env_inherit of `test` are
    forwarded.

    Args:
        name: Name of the test target.
        test: The test (or any executable) to run, built for target_platform.
        target_platform: The platform to build `test` for. Its CPU picks the
            qemu-user emulator.
        **kwargs: Common test attributes such as size, timeout, tags, args
            and target_compatible_with.
    """
    _qemu_binary(
        name = name + "_raw",
        binary = test,
        tags = ["manual"],
        testonly = True,
    )

    _qemu_test(
        name = name,
        raw = name + "_raw",
        target_platform = target_platform,
        **kwargs
    )
