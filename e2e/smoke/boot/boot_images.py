"""Writes the x86 boot-sector disk images the boot tests attach as drives.

boot_ok.img prints BOOT_OK on the serial port and exits through isa-debug-exit
with value 0x21, so QEMU exits 67 (or halts forever without the device).
triple_fault.img loads an empty IDT and triple-faults, so QEMU exits 0 under
-no-reboot.
"""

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


def write_disk(path, sector):
    with open(path, "wb") as disk:
        disk.write(sector)
        disk.truncate(DISK_SIZE)


def main():
    boot_ok, triple_fault = sys.argv[1:]
    write_disk(boot_ok, build_boot_sector())
    write_disk(triple_fault, triple_fault_sector())


if __name__ == "__main__":
    main()
