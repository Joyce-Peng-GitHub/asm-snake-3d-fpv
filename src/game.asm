; =============================================================================
; game.asm - Arena grid management, PRNG, 90-degree turning, and step/collision
; Intel-syntax x86-64 Assembly (NASM)
; =============================================================================

default rel
%include "common.inc"

extern clock_gettime

section .text
    global rng_seed
    global rng_next
    global game_sync_grid
    global game_spawn_food
    global game_init
    global game_turn_left
    global game_turn_right
    global game_step

; -----------------------------------------------------------------------------
; rng_seed - Seed xorshift64 PRNG from CLOCK_MONOTONIC nanoseconds
; -----------------------------------------------------------------------------
rng_seed:
    push    rbp
    mov     rbp, rsp
    sub     rsp, 16

    mov     edi, CLOCK_MONOTONIC
    lea     rsi, [rbp - 16]
    call    clock_gettime

    mov     rax, [rbp - 16]         ; tv_sec
    mov     rcx, 0x9E3779B97F4A7C15
    imul    rax, rcx
    xor     rax, [rbp - 8]          ; ^ tv_nsec
    test    rax, rax
    jnz     .store
    mov     rax, 0xCAFEBABEDEADBEEF
.store:
    mov     [rng_state], rax

    leave
    ret

; -----------------------------------------------------------------------------
; rng_next - Generate next 64-bit pseudo-random integer via xorshift64
; Returns: rax = 64-bit non-zero pseudo-random number
; -----------------------------------------------------------------------------
rng_next:
    mov     rax, [rng_state]
    test    rax, rax
    jnz     .mix
    mov     rax, 0xCAFEBABEDEADBEEF
.mix:
    mov     rcx, rax
    shl     rcx, 13
    xor     rax, rcx

    mov     rcx, rax
    shr     rcx, 7
    xor     rax, rcx

    mov     rcx, rax
    shl     rcx, 17
    xor     rax, rcx

    mov     [rng_state], rax
    ret

; -----------------------------------------------------------------------------
; game_sync_grid - Rebuild 16x16 arena grid from perimeter walls, food, and
;                  snake body segments (seg[1..len-1]; seg[0] is camera head)
; -----------------------------------------------------------------------------
game_sync_grid:
    push    rbp
    mov     rbp, rsp

    lea     rdi, [grid]
    xor     ecx, ecx                ; y = 0
.y_loop:
    xor     edx, edx                ; x = 0
.x_loop:
    mov     al, CELL_EMPTY
    test    ecx, ecx
    jz      .is_wall
    cmp     ecx, MAP_H - 1
    je      .is_wall
    test    edx, edx
    jz      .is_wall
    cmp     edx, MAP_W - 1
    je      .is_wall
    jmp     .write_cell
.is_wall:
    mov     al, CELL_WALL
.write_cell:
    mov     r8d, ecx
    shl     r8d, 4                  ; y * 16 (MAP_W == 16)
    add     r8d, edx
    mov     [rdi + r8], al

    inc     edx
    cmp     edx, MAP_W
    jl      .x_loop

    inc     ecx
    cmp     ecx, MAP_H
    jl      .y_loop

    ; Mark active food cell if present
    mov     eax, [food_x]
    test    eax, eax
    js      .mark_snake
    mov     ecx, [food_y]
    test    ecx, ecx
    js      .mark_snake
    shl     ecx, 4
    add     ecx, eax
    mov     byte [rdi + rcx], CELL_FOOD

.mark_snake:
    ; Mark body segments i = 1 .. snake_len - 1 (skip head i = 0)
    lea     rsi, [snake_x]
    lea     r9, [snake_y]
    mov     ecx, 1
    mov     edx, [snake_len]
.snake_loop:
    cmp     ecx, edx
    jge     .done
    mov     eax, [rsi + rcx * 4]    ; x
    mov     r8d, [r9 + rcx * 4]     ; y
    shl     r8d, 4
    add     r8d, eax
    mov     byte [rdi + r8], CELL_SNAKE
    inc     ecx
    jmp     .snake_loop

.done:
    pop     rbp
    ret

; -----------------------------------------------------------------------------
; game_spawn_food - Uniformly pick an unoccupied interior cell for the next food
; -----------------------------------------------------------------------------
game_spawn_food:
    push    rbp
    mov     rbp, rsp
    sub     rsp, 512                ; [rbp-256]: occ[256], [rbp-512]: cand[256]

    ; Clear occupancy table (256 bytes = 32 qwords)
    lea     rdi, [rbp - 256]
    xor     eax, eax
    mov     ecx, 32
.clr_occ:
    mov     [rdi], rax
    add     rdi, 8
    dec     ecx
    jnz     .clr_occ

    ; Mark all snake segments i = 0 .. snake_len - 1 (including head!)
    lea     rdi, [rbp - 256]
    lea     rsi, [snake_x]
    lea     r8, [snake_y]
    xor     ecx, ecx
    mov     edx, [snake_len]
.mark_occ:
    cmp     ecx, edx
    jge     .collect
    mov     eax, [rsi + rcx * 4]
    mov     r9d, [r8 + rcx * 4]
    shl     r9d, 4
    add     r9d, eax
    mov     byte [rdi + r9], 1
    inc     ecx
    jmp     .mark_occ

.collect:
    ; Gather all empty interior cells (x in 1..MAP_W-2, y in 1..MAP_H-2)
    lea     rsi, [rbp - 512]        ; cand[]
    xor     r10d, r10d              ; count = 0
    mov     ecx, 1                  ; y = 1
.cy_loop:
    mov     edx, 1                  ; x = 1
.cx_loop:
    mov     eax, ecx
    shl     eax, 4
    add     eax, edx                ; cell index = y * 16 + x
    cmp     byte [rdi + rax], 0
    jne     .next_cx
    mov     [rsi + r10], al
    inc     r10d
.next_cx:
    inc     edx
    cmp     edx, MAP_W - 1
    jl      .cx_loop

    inc     ecx
    cmp     ecx, MAP_H - 1
    jl      .cy_loop

    ; Check if arena is completely filled (victory!)
    test    r10d, r10d
    jnz     .pick_random
    mov     dword [food_x], -1
    mov     dword [food_y], -1
    mov     dword [game_over], 1
    mov     dword [death_reason], DEATH_WIN
    leave
    ret

.pick_random:
    push    r10                     ; preserve candidate count across rng_next
    sub     rsp, 8
    call    rng_next
    add     rsp, 8
    pop     r10

    xor     edx, edx
    div     r10                     ; rdx = rng % count
    lea     rsi, [rbp - 512]
    movzx   eax, byte [rsi + rdx]   ; chosen cell index

    mov     ecx, eax
    and     ecx, 0x0F               ; x = idx & 15
    shr     eax, 4                  ; y = idx >> 4
    mov     [food_x], ecx
    mov     [food_y], eax

    leave
    ret

; -----------------------------------------------------------------------------
; game_init - Initialize or reset arena, snake position, score, and initial food
; -----------------------------------------------------------------------------
game_init:
    push    rbp
    mov     rbp, rsp

    cmp     qword [rng_state], 0
    jne     .init_snake
    call    rng_seed

.init_snake:
    ; Place 3-segment snake horizontally near west-center facing East
    mov     dword [snake_len], 3
    mov     dword [snake_dir], DIR_EAST
    mov     dword [last_move_dir], DIR_EAST

    lea     rdi, [snake_x]
    lea     rsi, [snake_y]
    mov     dword [rdi + 0], 5      ; head (5, 8)
    mov     dword [rsi + 0], 8
    mov     dword [rdi + 4], 4      ; neck (4, 8)
    mov     dword [rsi + 4], 8
    mov     dword [rdi + 8], 3      ; tail (3, 8)
    mov     dword [rsi + 8], 8

    ; Place first food directly ahead in 3D view at (10, 8)
    mov     dword [food_x], 10
    mov     dword [food_y], 8

    mov     dword [score], 0
    mov     dword [tick_ms], INIT_TICK_MS
    mov     dword [game_over], 0
    mov     dword [death_reason], DEATH_NONE

    call    game_sync_grid

    pop     rbp
    ret

; -----------------------------------------------------------------------------
; game_turn_left - Instant 90-degree counter-clockwise turn
; Returns: eax = 1 if turned, 0 if ignored (game over or 180-degree neck block)
; -----------------------------------------------------------------------------
game_turn_left:
    xor     eax, eax
    cmp     dword [game_over], 0
    jne     .ret

    mov     edx, [snake_dir]
    add     edx, 3
    and     edx, 3                  ; new_dir = (snake_dir - 1) & 3

    cmp     dword [snake_len], 1
    jle     .apply
    mov     ecx, [last_move_dir]
    add     ecx, 2
    and     ecx, 3                  ; opposite of last step direction
    cmp     edx, ecx
    je      .ret                    ; block 180-degree self-reversal in 1 tick

.apply:
    mov     [snake_dir], edx
    mov     eax, 1
.ret:
    ret

; -----------------------------------------------------------------------------
; game_turn_right - Instant 90-degree clockwise turn
; Returns: eax = 1 if turned, 0 if ignored (game over or 180-degree neck block)
; -----------------------------------------------------------------------------
game_turn_right:
    xor     eax, eax
    cmp     dword [game_over], 0
    jne     .ret

    mov     edx, [snake_dir]
    add     edx, 1
    and     edx, 3                  ; new_dir = (snake_dir + 1) & 3

    cmp     dword [snake_len], 1
    jle     .apply
    mov     ecx, [last_move_dir]
    add     ecx, 2
    and     ecx, 3                  ; opposite of last step direction
    cmp     edx, ecx
    je      .ret                    ; block 180-degree self-reversal in 1 tick

.apply:
    mov     [snake_dir], edx
    mov     eax, 1
.ret:
    ret

; -----------------------------------------------------------------------------
; game_step - Advance snake one cell forward, checking walls, body, and food
; -----------------------------------------------------------------------------
game_step:
    push    rbp
    mov     rbp, rsp
    push    rbx
    push    r12

    cmp     dword [game_over], 0
    jne     .done

    ; Record step direction and compute target cell (ebx = nx, r12d = ny)
    mov     eax, [snake_dir]
    mov     [last_move_dir], eax

    lea     rcx, [dir_dx]
    lea     rdx, [dir_dy]
    mov     ebx, [snake_x]
    add     ebx, [rcx + rax * 4]    ; nx
    mov     r12d, [snake_y]
    add     r12d, [rdx + rax * 4]   ; ny

    ; 1. Check outer perimeter wall collision
    cmp     ebx, 0
    jle     .hit_wall
    cmp     ebx, MAP_W - 1
    jge     .hit_wall
    cmp     r12d, 0
    jle     .hit_wall
    cmp     r12d, MAP_H - 1
    jge     .hit_wall

    ; Double-check against grid cell type
    lea     rcx, [grid]
    mov     eax, r12d
    shl     eax, 4
    add     eax, ebx
    cmp     byte [rcx + rax], CELL_WALL
    je      .hit_wall

    ; 2. Determine whether target cell contains food (r8d = eating flag)
    xor     r8d, r8d
    cmp     ebx, [food_x]
    jne     .check_self
    cmp     r12d, [food_y]
    jne     .check_self
    mov     r8d, 1

.check_self:
    ; 3. Check self collision:
    ;    If eating (tail stays), check segments 0 .. snake_len - 1.
    ;    If not eating (tail vacates), check segments 0 .. snake_len - 2.
    mov     edx, [snake_len]
    test    r8d, r8d
    jnz     .self_loop_init
    dec     edx
.self_loop_init:
    lea     rsi, [snake_x]
    lea     rdi, [snake_y]
    xor     ecx, ecx
.self_loop:
    cmp     ecx, edx
    jge     .move_snake
    cmp     ebx, [rsi + rcx * 4]
    jne     .self_next
    cmp     r12d, [rdi + rcx * 4]
    je      .hit_self
.self_next:
    inc     ecx
    jmp     .self_loop

.move_snake:
    ; Grow length by 1 if eating and below MAX_SNAKE_LEN
    mov     edx, [snake_len]
    test    r8d, r8d
    jz      .shift_init
    cmp     edx, MAX_SNAKE_LEN
    jge     .shift_init
    inc     edx
    mov     [snake_len], edx

.shift_init:
    ; Shift segments backward: i = len - 1 down to 1
    lea     rsi, [snake_x]
    lea     rdi, [snake_y]
    mov     ecx, edx
    dec     ecx
.shift_loop:
    cmp     ecx, 1
    jl      .write_head
    mov     eax, [rsi + rcx * 4 - 4]
    mov     [rsi + rcx * 4], eax
    mov     eax, [rdi + rcx * 4 - 4]
    mov     [rdi + rcx * 4], eax
    dec     ecx
    jmp     .shift_loop

.write_head:
    mov     [rsi], ebx
    mov     [rdi], r12d

    ; Handle scoring, speed ramp, and food respawn if food was eaten
    test    r8d, r8d
    jz      .sync

    inc     dword [score]
    mov     eax, [tick_ms]
    sub     eax, TICK_DEC_MS
    cmp     eax, MIN_TICK_MS
    jge     .store_tick
    mov     eax, MIN_TICK_MS
.store_tick:
    mov     [tick_ms], eax
    call    game_spawn_food

.sync:
    call    game_sync_grid
    jmp     .done

.hit_wall:
    mov     dword [game_over], 1
    mov     dword [death_reason], DEATH_WALL
    jmp     .done

.hit_self:
    mov     dword [game_over], 1
    mov     dword [death_reason], DEATH_SELF

.done:
    pop     r12
    pop     rbx
    pop     rbp
    ret

section .note.GNU-stack noalloc noexec nowrite progbits
