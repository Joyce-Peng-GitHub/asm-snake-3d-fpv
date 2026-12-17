; =============================================================================
; main.asm - Application entry point and real-time event/tick/render loop
; Intel-syntax x86-64 Assembly (NASM)
; =============================================================================

default rel
%include "common.inc"

extern write
extern term_init
extern term_restore
extern term_update_size
extern term_poll_input
extern term_get_time_ms
extern term_sleep_ms
extern game_init
extern game_turn_left
extern game_turn_right
extern game_step
extern render_frame

section .rodata
    ansi_clear_resize:      db 0x1B, "[0m", 0x1B, "[2J"
    ansi_clear_resize_len   equ $ - ansi_clear_resize

section .text
    global main

; -----------------------------------------------------------------------------
; main - Initialize terminal & game state, run real-time game loop, restore tty
; Returns: eax = 0
; -----------------------------------------------------------------------------
main:
    push    rbp
    mov     rbp, rsp
    push    rbx                     ; packed previous terminal size
    push    r12                     ; last_step_ms timestamp
    push    r13                     ; needs_render dirty flag
    sub     rsp, 8                  ; 16-byte stack alignment

    call    term_init
    call    game_init
    call    term_get_time_ms
    mov     r12, rax                ; last_step_ms = now
    mov     r13d, 1                 ; render initial frame immediately

.main_loop:
    cmp     dword [running], 0
    je      .shutdown

    ; --- 1. Drain and process all pending keyboard inputs ---
.input_loop:
    call    term_poll_input
    cmp     eax, INPUT_NONE
    je      .after_input

    cmp     eax, INPUT_QUIT
    je      .request_quit

    cmp     eax, INPUT_RESTART
    je      .handle_restart

    cmp     eax, INPUT_LEFT
    je      .handle_left

    cmp     eax, INPUT_RIGHT
    je      .handle_right

    cmp     eax, INPUT_FORWARD
    je      .handle_forward

    jmp     .input_loop

.request_quit:
    mov     dword [running], 0
    jmp     .shutdown

.handle_restart:
    call    game_init
    call    term_get_time_ms
    mov     r12, rax
    mov     r13d, 1
    jmp     .input_loop

.handle_left:
    call    game_turn_left
    or      r13d, eax
    jmp     .input_loop

.handle_right:
    call    game_turn_right
    or      r13d, eax
    jmp     .input_loop

.handle_forward:
    cmp     dword [game_over], 0
    jne     .input_loop
    call    game_step
    call    term_get_time_ms
    mov     r12, rax
    mov     r13d, 1
    jmp     .input_loop

.after_input:
    ; --- 2. Advance snake automatically when tick_ms has elapsed ---
    cmp     dword [game_over], 0
    jne     .check_resize

    call    term_get_time_ms
    mov     rcx, rax
    sub     rcx, r12                ; elapsed_ms = now - last_step_ms
    mov     edx, [tick_ms]
    cmp     rcx, rdx
    jb      .check_resize

    mov     r12, rax                ; last_step_ms = now
    call    game_step
    mov     r13d, 1

.check_resize:
    ; --- 3. Detect terminal resize and trigger clean redraw if changed ---
    mov     ebx, [screen_w]
    shl     ebx, 16
    or      ebx, [screen_h]

    call    term_update_size

    mov     eax, [screen_w]
    shl     eax, 16
    or      eax, [screen_h]
    cmp     eax, ebx
    je      .check_render

    mov     edi, STDOUT_FILENO
    lea     rsi, [ansi_clear_resize]
    mov     edx, ansi_clear_resize_len
    call    write
    mov     r13d, 1

.check_render:
    ; --- 4. Render 3D frame when state or viewport changed ---
    test    r13d, r13d
    jz      .sleep

    call    render_frame
    xor     r13d, r13d

.sleep:
    mov     edi, FRAME_SLEEP_MS
    call    term_sleep_ms
    jmp     .main_loop

.shutdown:
    call    term_restore
    xor     eax, eax

    add     rsp, 8
    pop     r13
    pop     r12
    pop     rbx
    pop     rbp
    ret

section .note.GNU-stack noalloc noexec nowrite progbits
