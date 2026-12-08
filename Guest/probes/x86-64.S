/* A static Linux x86-64 ELF with no x86 userspace dependencies. */
.text
.global _start
_start:
    mov $1, %eax
    mov $1, %edi
    lea message(%rip), %rsi
    mov $(message_end-message), %edx
    syscall
    cmp $(message_end-message), %rax
    setne %dil
    movzbl %dil, %edi
    mov $60, %eax
    syscall
.section .rodata
message:
    .ascii "FEX x86-64 syscall probe passed\n"
message_end:
.section .note.GNU-stack,"",@progbits
