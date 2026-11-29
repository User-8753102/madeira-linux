.section .text
.globl _start
_start:
    mov $1, %eax
    mov $1, %edi
    lea message(%rip), %rsi
    mov $(message_end - message), %edx
    syscall
    cmp $(message_end - message), %rax
    setne %dil
    movzbl %dil, %edi
    mov $60, %eax
    syscall
    ud2

.section .rodata
message:
    .ascii "hello FEX\n"
message_end:

.section .note.GNU-stack,"",@progbits
