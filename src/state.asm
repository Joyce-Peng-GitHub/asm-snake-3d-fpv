; =============================================================================
; state.asm - Global game state, direction lookup tables, and render buffers
; Intel-syntax x86-64 Assembly (NASM)
; =============================================================================

default rel
%define IN_STATE_ASM
%include "common.inc"

section .rodata
    align 16
    ; Cardinal unit step vectors indexed by DIR_EAST(0), DIR_SOUTH(1), DIR_WEST(2), DIR_NORTH(3)
    global dir_dx
    global dir_dy
    dir_dx: dd  1,  0, -1,  0
    dir_dy: dd  0,  1,  0, -1

section .data
    align 8
    global screen_w
    global screen_h
    global term_initialized
    global running

    screen_w:           dd DEF_SCREEN_W
    screen_h:           dd DEF_SCREEN_H
    term_initialized:   dd 0
    running:            dd 1

section .bss
    align 16
    ; --- Terminal Saved State ---
    global orig_stdin_flags
    global orig_termios
    global raw_termios
    orig_stdin_flags:   resd 1
    alignb 16
    orig_termios:       resb 64
    raw_termios:        resb 64

    ; --- PRNG & Arena State ---
    alignb 16
    global rng_state
    global grid
    global snake_x
    global snake_y
    global snake_len
    global snake_dir
    global last_move_dir
    global food_x
    global food_y
    global score
    global tick_ms
    global game_over
    global death_reason

    rng_state:          resq 1
    grid:               resb MAP_CELLS
    alignb 16
    snake_x:            resd MAX_SNAKE_LEN
    snake_y:            resd MAX_SNAKE_LEN
    snake_len:          resd 1
    snake_dir:          resd 1
    last_move_dir:      resd 1
    food_x:             resd 1
    food_y:             resd 1
    score:              resd 1
    tick_ms:            resd 1
    game_over:          resd 1
    death_reason:       resd 1

    ; --- 3D Framebuffer & Depth Buffer ---
    alignb 16
    global char_buf
    global color_buf
    global zbuf
    global out_buf

    char_buf:           resb MAX_PIXELS
    color_buf:          resb MAX_PIXELS
    alignb 16
    zbuf:               resq MAX_PIXELS
    out_buf:            resb OUT_BUF_SIZE

section .note.GNU-stack noalloc noexec nowrite progbits
