// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Nishant Singh <nsinghksw@gmail.com>, Sanidhya Singh <sanidhya.shrey.2007@gmail.com>, Raj Kumar <raj.axion@gmail.com>
// Minimal arm64 "kernel" stand-in for the verified-boot experiment.
// It carries a valid arm64 Linux Image header so U-Boot's bootm accepts it as a kernel,
// prints a marker on the QEMU virt PL011 UART and powers off through PSCI.
// Reaching the marker means U-Boot handed control to the verified payload.
    .section .text
    .global _start
_start:
    b       code            // code0
    .long   0               // code1
    .quad   0               // text_offset
    .quad   _end - _start   // image_size
    .quad   0               // flags
    .quad   0, 0, 0         // res2..res4
    .ascii  "ARM\x64"       // magic
    .long   0               // res5
code:
    ldr     x1, =0x09000000 // PL011 UART data register on QEMU virt
    adr     x2, msg
1:  ldrb    w3, [x2], #1
    cbz     w3, 2f
    strb    w3, [x1]
    b       1b
2:  ldr     x0, =0x84000008 // PSCI SYSTEM_OFF
    hvc     #0
3:  wfi
    b       3b
    .align 3
msg:
    .asciz  "\nHROT_KERNEL_REACHED\n"
    .ltorg
_end:
