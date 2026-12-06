"""Writes the guest images the boot tests attach as drives or kernels.

boot_ok.img prints BOOT_OK on the serial port and exits through isa-debug-exit
with value 0x21, so QEMU exits 67 (or halts forever without the device).
triple_fault.img loads an empty IDT and triple-faults, so QEMU exits 0 under
-no-reboot.
aarch64_poweroff.bin is a raw AArch64 kernel that powers off through PSCI
SYSTEM_OFF, so QEMU exits 0. It needs -cpu max: the virt machine defaults to a
32-bit CPU.
"""

import struct
import sys

from system_x86_boot_smoke import build_boot_sector

DISK_SIZE = 1024 * 1024


def triple_fault_sector():
    code = bytes([
        0xFA,  # cli
        0x31, 0xC0,  # xor ax, ax
        0x8E, 0xD8,  # mov ds, ax
        0x0F, 0x01, 0x1E, 0x0B, 0x7C,  # lidt [0x7c0b]
        0xCC,  # int3
    ]) + bytes(6)  # the IDT descriptor at 0x7c0b: limit 0, base 0
    return code + bytes(510 - len(code)) + b"\x55\xAA"


def aarch64_poweroff_kernel():
    return struct.pack(
        "<4I",
        0x52800100,  # mov w0, #0x8
        0x72B08000,  # movk w0, #0x8400, lsl #16: PSCI SYSTEM_OFF
        0xD4000002,  # hvc #0
        0x14000000,  # b .
    )


def write_disk(path, sector):
    with open(path, "wb") as disk:
        disk.write(sector)
        disk.truncate(DISK_SIZE)


def main():
    boot_ok, triple_fault, aarch64_poweroff = sys.argv[1:]
    write_disk(boot_ok, build_boot_sector())
    write_disk(triple_fault, triple_fault_sector())
    with open(aarch64_poweroff, "wb") as kernel:
        kernel.write(aarch64_poweroff_kernel())


if __name__ == "__main__":
    main()
