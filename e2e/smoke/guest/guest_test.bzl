"""Analysis tests for qemu_guest_platform and the guest payload helper."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("@rules_qemu//qemu:defs.bzl", "QemuGuestInfo")

# buildifier: disable=bzl-visibility
load("@rules_qemu//qemu/private:guest.bzl", "to_guest_transition")

_PLATFORMS = "//command_line_option:platforms"

ProbeInfo = provider(
    doc = "The configuration a probe was built in.",
    fields = ["bin_dir", "platform", "settings"],
)

def _config_probe_impl(ctx):
    return [ProbeInfo(
        bin_dir = ctx.bin_dir.path,
        platform = ctx.fragments.platform.platform,
        settings = {
            "accel": ctx.attr._accel[BuildSettingInfo].value,
            "append": ctx.attr._append[BuildSettingInfo].value,
            "bios": [f.short_path for f in ctx.files._bios],
            "build_platform": str(ctx.attr._build_platform.label),
            "disk": [f.short_path for f in ctx.files._disk],
            "initrd": [f.short_path for f in ctx.files._initrd],
            "kernel": [f.short_path for f in ctx.files._kernel],
            "machine": ctx.attr._machine[BuildSettingInfo].value,
            "system_target": ctx.attr._system_target[BuildSettingInfo].value,
        },
    )]

config_probe = rule(
    implementation = _config_probe_impl,
    attrs = {
        "_accel": attr.label(default = "@rules_qemu//qemu:accel"),
        "_append": attr.label(default = "@rules_qemu//qemu:append"),
        "_bios": attr.label(default = "@rules_qemu//qemu:guest_bios", allow_files = True),
        "_build_platform": attr.label(default = "@rules_qemu//qemu:build_platform"),
        "_disk": attr.label(default = "@rules_qemu//qemu:guest_disk", allow_files = True),
        "_initrd": attr.label(default = "@rules_qemu//qemu:guest_initrd", allow_files = True),
        "_kernel": attr.label(default = "@rules_qemu//qemu:guest_kernel", allow_files = True),
        "_machine": attr.label(default = "@rules_qemu//qemu:machine"),
        "_system_target": attr.label(default = "@rules_qemu//qemu:system_target"),
    },
    fragments = ["platform"],
    doc = "Payload stand-in that reports its configuration and the guest settings it sees.",
)

def _guest_view_impl(ctx):
    return [ctx.attr.helper[0][QemuGuestInfo]]

# What a rule that runs a guest sees: its helper, built in the guest.
guest_view = rule(
    implementation = _guest_view_impl,
    attrs = {
        "guest": attr.label(mandatory = True),
        "helper": attr.label(mandatory = True, cfg = to_guest_transition),
    },
)

def _to_platform_impl(_settings, attr):
    return {_PLATFORMS: [str(attr.platform)]}

_to_platform = transition(
    implementation = _to_platform_impl,
    inputs = [],
    outputs = [_PLATFORMS],
)

def _platform_view_impl(ctx):
    return [ctx.attr.target[0][ProbeInfo]]

# The target built as a plain `--platforms=<platform>` build would build it.
platform_view = rule(
    implementation = _platform_view_impl,
    attrs = {
        "platform": attr.label(mandatory = True),
        "target": attr.label(mandatory = True, cfg = _to_platform),
    },
)

def _result_test(ctx, errors):
    script = ctx.actions.declare_file(ctx.label.name + ".sh")
    lines = ["#!/bin/sh"]
    for error in errors:
        lines.append("echo '{}'".format(("FAIL: " + error).replace("'", "'\\''")))
    lines.append("exit {}".format(1 if errors else 0))
    ctx.actions.write(script, "\n".join(lines) + "\n", is_executable = True)
    return [DefaultInfo(executable = script)]

def _shared_config_test_impl(ctx):
    want = ctx.attr.plain[ProbeInfo]
    errors = []
    for view in ctx.attr.views:
        got = view[QemuGuestInfo].payload[ProbeInfo]
        if got.bin_dir != want.bin_dir:
            errors.append("{}: payload configuration {} differs from the plain base build {}".format(view.label, got.bin_dir, want.bin_dir))
        if got.platform != want.platform:
            errors.append("{}: payload platform {} differs from {}".format(view.label, got.platform, want.platform))
        if got.settings != want.settings:
            errors.append("{}: payload sees guest settings {}, want {}".format(view.label, got.settings, want.settings))
    return _result_test(ctx, errors)

shared_config_test = rule(
    implementation = _shared_config_test_impl,
    attrs = {
        "plain": attr.label(mandatory = True, providers = [ProbeInfo]),
        "views": attr.label_list(mandatory = True, providers = [QemuGuestInfo]),
    },
    test = True,
    doc = "Payloads built through guests land in the plain base build's configuration.",
)

def _basename(file):
    return file.basename if file else None

def _guest_settings_test_impl(ctx):
    info = ctx.attr.view[QemuGuestInfo]
    got = {
        "accel": info.accel,
        "append": info.append,
        "bios": _basename(info.bios),
        "data_anchor": _basename(info.data_anchor),
        "disk": _basename(info.disk),
        "emulator": _basename(info.emulator),
        "initrd": _basename(info.initrd),
        "kernel": _basename(info.kernel),
        "machine": info.machine,
        "payload": str(info.payload.label) if info.payload else None,
        "system_target": info.system_target,
    }
    want = json.decode(ctx.attr.expected)
    errors = [
        "{}: got {}, want {}".format(key, repr(got.get(key)), repr(want[key]))
        for key in sorted(want)
        if got.get(key) != want[key]
    ]
    if not info.data_files:
        errors.append("data_files is empty")
    return _result_test(ctx, errors)

guest_settings_test = rule(
    implementation = _guest_settings_test_impl,
    attrs = {
        "expected": attr.string(mandatory = True, doc = "JSON object of QemuGuestInfo fields to check."),
        "view": attr.label(mandatory = True, providers = [QemuGuestInfo]),
    },
    test = True,
    doc = "The guest's settings reach the helper.",
)

def _failure_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, ctx.attr.message)
    return analysistest.end(env)

failure_test = analysistest.make(
    _failure_test_impl,
    attrs = {"message": attr.string(mandatory = True)},
    expect_failure = True,
)
