; =============================================================================
; term.asm - Raw terminal management, non-blocking input, and monotonic timing
; Intel-syntax x86-64 Assembly (NASM)
; =============================================================================

default rel
%include "common.inc"

extern tcgetattr
extern tcsetattr
extern fcntl
extern ioctl
extern read
extern write
extern clock_gettime
extern nanosleep
extern signal
extern _exit

section .rodata
    ; Enter alternate screen buffer, hide cursor, clear screen, home cursor
    ansi_term_enter:     db 0x1B, "[?1049h", 0x1B, "[?25l", 0x1B, "[2J", 0x1B, "[H"
    ansi_term_enter_len  equ $ - ansi_term_enter

    ; Reset attributes, show cursor, leave alternate screen buffer
    ansi_term_exit:      db 0x1B, "[0m", 0x1B, "[?25h", 0x1B, "[?1049l"
    ansi_term_exit_len   equ $ - ansi_term_exit

section .text
    global term_update_size
    global term_init
    global term_restore
    global term_sig_handler
    global term_poll_input
    global term_get_time_ms
    global term_sleep_ms

; -----------------------------------------------------------------------------
; term_update_size - Query terminal dimensions via ioctl(TIOCGWINSZ) and clamp
; Clobbers: rax, rcx, rdx, rsi, rdi
; -----------------------------------------------------------------------------
term_update_size:
    push    rbp
    mov     rbp, rsp
    sub     rsp, 16                 ; [rbp-8] = struct winsize (8 bytes)

    mov     qword [rbp - 8], 0
    mov     edi, STDOUT_FILENO
    mov     esi, TIOCGWINSZ
    lea     rdx, [rbp - 8]
    xor     eax, eax                ; variadic ABI: 0 vector args
    call    ioctl
    test    eax, eax
    js      .done

    ; Extract ws_col (offset 2, uint16) and ws_row (offset 0, uint16)
    movzx   eax, word [rbp - 6]     ; ws_col
    movzx   ecx, word [rbp - 8]     ; ws_row
    test    eax, eax
    jz      .done
    test    ecx, ecx
    jz      .done

    ; Clamp width to [MIN_SCREEN_W, MAX_SCREEN_W]
    cmp     eax, MIN_SCREEN_W
    jge     .chk_max_w
    mov     eax, MIN_SCREEN_W
.chk_max_w:
    cmp     eax, MAX_SCREEN_W
    jle     .store_w
    mov     eax, MAX_SCREEN_W
.store_w:
    mov     [screen_w], eax

    ; Clamp height to [MIN_SCREEN_H, MAX_SCREEN_H]
    cmp     ecx, MIN_SCREEN_H
    jge     .chk_max_h
    mov     ecx, MIN_SCREEN_H
.chk_max_h:
    cmp     ecx, MAX_SCREEN_H
    jle     .store_h
    mov     ecx, MAX_SCREEN_H
.store_h:
    mov     [screen_h], ecx

.done:
    leave
    ret

; -----------------------------------------------------------------------------
; term_init - Enable raw non-blocking terminal mode and alternate screen buffer
; -----------------------------------------------------------------------------
term_init:
    push    rbp
    mov     rbp, rsp

    ; Save original stdin fcntl flags
    mov     edi, STDIN_FILENO
    mov     esi, F_GETFL
    xor     edx, edx
    xor     eax, eax
    call    fcntl
    mov     [orig_stdin_flags], eax

    ; Enable O_NONBLOCK on stdin
    test    eax, eax
    js      .setup_termios
    mov     edx, eax
    or      edx, O_NONBLOCK
    mov     edi, STDIN_FILENO
    mov     esi, F_SETFL
    xor     eax, eax
    call    fcntl

.setup_termios:
    ; Read current terminal attributes
    mov     edi, STDIN_FILENO
    lea     rsi, [orig_termios]
    call    tcgetattr
    test    eax, eax
    jnz     .setup_signals          ; Not a tty (e.g. piped input): skip termios

    ; Copy orig_termios (64 bytes) -> raw_termios
    lea     rsi, [orig_termios]
    lea     rdi, [raw_termios]
    mov     ecx, 8
.copy_loop:
    mov     rax, [rsi]
    mov     [rdi], rax
    add     rsi, 8
    add     rdi, 8
    dec     ecx
    jnz     .copy_loop

    ; Disable canonical mode and echo; non-blocking VMIN=0, VTIME=0
    and     dword [raw_termios + TERMIOS_LFLAG_OFF], ~(ICANON | ECHO)
    mov     byte [raw_termios + TERMIOS_CC_OFF + VMIN], 0
    mov     byte [raw_termios + TERMIOS_CC_OFF + VTIME], 0

    mov     edi, STDIN_FILENO
    mov     esi, TCSANOW
    lea     rdx, [raw_termios]
    call    tcsetattr
    mov     dword [term_initialized], 1

.setup_signals:
    ; Ensure clean terminal restoration on Ctrl+C / termination
    mov     edi, SIGINT
    lea     rsi, [term_sig_handler]
    call    signal

    mov     edi, SIGTERM
    lea     rsi, [term_sig_handler]
    call    signal

    call    term_update_size

    ; Enter alternate screen and hide cursor
    mov     edi, STDOUT_FILENO
    lea     rsi, [ansi_term_enter]
    mov     edx, ansi_term_enter_len
    call    write

    pop     rbp
    ret

; -----------------------------------------------------------------------------
; term_restore - Restore terminal attributes, stdin flags, and main screen
; -----------------------------------------------------------------------------
term_restore:
    push    rbp
    mov     rbp, rsp

    ; Restore cursor visibility and leave alternate screen buffer
    mov     edi, STDOUT_FILENO
    lea     rsi, [ansi_term_exit]
    mov     edx, ansi_term_exit_len
    call    write

    ; Restore original termios if initialized
    cmp     dword [term_initialized], 0
    je      .restore_flags
    mov     edi, STDIN_FILENO
    mov     esi, TCSANOW
    lea     rdx, [orig_termios]
    call    tcsetattr
    mov     dword [term_initialized], 0

.restore_flags:
    mov     edx, [orig_stdin_flags]
    test    edx, edx
    js      .done
    mov     edi, STDIN_FILENO
    mov     esi, F_SETFL
    xor     eax, eax
    call    fcntl

.done:
    pop     rbp
    ret

; -----------------------------------------------------------------------------
; term_sig_handler - Signal handler for SIGINT/SIGTERM (edi = signal number)
; -----------------------------------------------------------------------------
term_sig_handler:
    push    rbp
    mov     rbp, rsp
    push    rbx
    sub     rsp, 8

    mov     ebx, edi
    call    term_restore
    lea     edi, [rbx + 128]
    call    _exit

; -----------------------------------------------------------------------------
; term_poll_input - Read one non-blocking key/escape sequence from stdin
; Returns: eax = INPUT_* action constant
; -----------------------------------------------------------------------------
term_poll_input:
    push    rbp
    mov     rbp, rsp
    sub     rsp, 16                 ; [rbp-8] = 1-byte read scratch buffer

    mov     edi, STDIN_FILENO
    lea     rsi, [rbp - 8]
    mov     edx, 1
    call    read
    cmp     rax, 1
    jl      .ret_none

    movzx   eax, byte [rbp - 8]

    ; Left 90-degree turn: a / A / h / H
    cmp     al, 'a'
    je      .ret_left
    cmp     al, 'A'
    je      .ret_left
    cmp     al, 'h'
    je      .ret_left
    cmp     al, 'H'
    je      .ret_left

    ; Right 90-degree turn: d / D / l / L
    cmp     al, 'd'
    je      .ret_right
    cmp     al, 'D'
    je      .ret_right
    cmp     al, 'l'
    je      .ret_right
    cmp     al, 'L'
    je      .ret_right

    ; Step forward immediately: w / W / k / K
    cmp     al, 'w'
    je      .ret_forward
    cmp     al, 'W'
    je      .ret_forward
    cmp     al, 'k'
    je      .ret_forward
    cmp     al, 'K'
    je      .ret_forward

    ; Restart: r / R
    cmp     al, 'r'
    je      .ret_restart
    cmp     al, 'R'
    je      .ret_restart

    ; Quit: q / Q
    cmp     al, 'q'
    je      .ret_quit
    cmp     al, 'Q'
    je      .ret_quit

    ; Escape or ANSI arrow sequence: ESC [ A/C/D
    cmp     al, 0x1B
    jne     .ret_none

    mov     edi, STDIN_FILENO
    lea     rsi, [rbp - 8]
    mov     edx, 1
    call    read
    cmp     rax, 1
    jl      .ret_quit               ; Bare ESC key quits

    movzx   eax, byte [rbp - 8]
    cmp     al, '['
    je      .read_csi
    cmp     al, 'O'
    je      .read_csi
    jmp     .ret_none

.read_csi:
    mov     edi, STDIN_FILENO
    lea     rsi, [rbp - 8]
    mov     edx, 1
    call    read
    cmp     rax, 1
    jl      .ret_none

    movzx   eax, byte [rbp - 8]
    cmp     al, 'D'                 ; Left Arrow
    je      .ret_left
    cmp     al, 'C'                 ; Right Arrow
    je      .ret_right
    cmp     al, 'A'                 ; Up Arrow
    je      .ret_forward
    jmp     .ret_none

.ret_left:
    mov     eax, INPUT_LEFT
    leave
    ret
.ret_right:
    mov     eax, INPUT_RIGHT
    leave
    ret
.ret_forward:
    mov     eax, INPUT_FORWARD
    leave
    ret
.ret_restart:
    mov     eax, INPUT_RESTART
    leave
    ret
.ret_quit:
    mov     eax, INPUT_QUIT
    leave
    ret
.ret_none:
    mov     eax, INPUT_NONE
    leave
    ret

; -----------------------------------------------------------------------------
; term_get_time_ms - Get monotonic timestamp in milliseconds
; Returns: rax = current monotonic time in ms
; -----------------------------------------------------------------------------
term_get_time_ms:
    push    rbp
    mov     rbp, rsp
    sub     rsp, 16                 ; [rbp-16] = tv_sec, [rbp-8] = tv_nsec

    mov     edi, CLOCK_MONOTONIC
    lea     rsi, [rbp - 16]
    call    clock_gettime

    mov     r8, [rbp - 16]
    imul    r8, r8, 1000            ; tv_sec * 1000

    mov     rax, [rbp - 8]          ; tv_nsec
    xor     edx, edx
    mov     ecx, 1000000
    div     rcx                     ; rax = tv_nsec / 1,000,000

    add     rax, r8
    leave
    ret

; -----------------------------------------------------------------------------
; term_sleep_ms - Sleep for rdi milliseconds via nanosleep
; Input: rdi = duration in milliseconds
; -----------------------------------------------------------------------------
term_sleep_ms:
    push    rbp
    mov     rbp, rsp
    sub     rsp, 16                 ; [rbp-16] = tv_sec, [rbp-8] = tv_nsec

    mov     rax, rdi
    xor     edx, edx
    mov     ecx, 1000
    div     rcx                     ; rax = sec, rdx = rem_ms

    mov     [rbp - 16], rax
    imul    rdx, rdx, 1000000
    mov     [rbp - 8], rdx

    lea     rdi, [rbp - 16]
    xor     esi, esi
    call    nanosleep

    leave
    ret

section .note.GNU-stack noalloc noexec nowrite progbits
