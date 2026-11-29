// SPDX-License-Identifier: MIT
// Freestanding Linux x86-64. Map a third slot first to keep the two guest
// neighbours disjoint in the host pool.
.set boundary, 0x44000000
.set page, 0x4000

.macro map address
  mov $9, %eax                  // mmap
  mov $\address, %edi
  mov $page, %esi
  mov $3, %edx                  // PROT_READ | PROT_WRITE
  mov $0x100022, %r10d          // MAP_FIXED_NOREPLACE | MAP_PRIVATE | MAP_ANONYMOUS
  mov $-1, %r8
  xor %r9d, %r9d
  syscall
  cmp %rdi, %rax
  jne fail
.endm

.text
.globl _start
_start:
  mov $1, %ebx
  map (boundary - page)
  map (boundary + 0x8000000)
  map boundary
  mov $boundary, %r12d
  lea -8(%r12), %r13
  movabs $0x123456789abcdef0, %r14

  mov $2, %ebx
  mov %r14, 8(%r13)
  cmp %r14, (%r12)
  jne fail
  mov $1, %r15d
  not %r14
  mov %r14, (%r13,%r15,8)
  cmp %r14, (%r12)
  jne fail
  mov (%r13,%r15,8), %rax
  cmp %r14, %rax
  jne fail

  mov $3, %ebx
  mov %r14, -6(%r12)
  mov -6(%r12), %rax
  cmp %r14, %rax
  jne fail

  mov $4, %ebx
  movdqu pattern(%rip), %xmm0
  movdqu %xmm0, -8(%r12)
  movdqu -8(%r12), %xmm1
  pcmpeqb %xmm0, %xmm1
  pmovmskb %xmm1, %eax
  cmp $65535, %eax
  jne fail

  mov $5, %ebx
  lea -16(%r12), %rdi
  mov $32, %ecx
  mov $0x5a, %eax
  cld
  rep stosb
  lea 16(%r12), %rsi
  cmp %rsi, %rdi
  jne fail
  movdqu -8(%r12), %xmm1
  movdqu fill(%rip), %xmm0
  pcmpeqb %xmm0, %xmm1
  pmovmskb %xmm1, %eax
  cmp $65535, %eax
  jne fail

  mov $6, %ebx
  lea pattern+15(%rip), %rsi
  lea 7(%r12), %rdi
  mov $16, %ecx
  std
  rep movsb
  cld
  lea -9(%r12), %rdx
  cmp %rdx, %rdi
  jne fail
  lea -8(%r12), %rsi
  lea 64(%r12), %rdi
  mov $16, %ecx
  rep movsb
  movdqu 64(%r12), %xmm1
  movdqu pattern(%rip), %xmm0
  pcmpeqb %xmm0, %xmm1
  pmovmskb %xmm1, %eax
  cmp $65535, %eax
  jne fail

  mov $7, %ebx
  lea -6(%r12), %rdi
  mov %r14, %rax
  mov $1, %ecx
  rep stosq
  cmp %r14, -6(%r12)
  jne fail
  lea -6(%r12), %rsi
  lea 128(%r12), %rdi
  mov $1, %ecx
  std
  rep movsq
  cld
  cmp %r14, 128(%r12)
  jne fail

  cmpq $1, (%rsp)
  je pass
  mov $8, %ebx
  mov $10, %eax                 // mprotect second page read-only
  mov %r12, %rdi
  mov $page, %esi
  mov $1, %edx
  syscall
  test %eax, %eax
  jne fail
  mov %r14, -6(%r12)            // genuine guest SIGSEGV
  jmp fail

pass:
  mov $1, %eax
  mov $1, %edi
  lea message(%rip), %rsi
  mov $(message_end - message), %edx
  syscall
  xor %ebx, %ebx
fail:
  mov $231, %eax
  mov %ebx, %edi
  syscall
  ud2

.section .rodata
pattern: .byte 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15
fill: .fill 16, 1, 0x5a
message: .ascii "PASS slot boundary: disp, index, 8/16-byte, REP STOS/MOVS\n"
message_end:
