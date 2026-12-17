; =============================================================================
; render.asm - First-person 3D ASCII + ANSI DDA raycaster and sprite renderer
; Intel-syntax x86-64 Assembly (NASM)
; =============================================================================

default rel
%include "common.inc"

extern write

section .rodata
    align 16
    abs_mask:           dq 0x7FFFFFFFFFFFFFFF, 0x7FFFFFFFFFFFFFFF

    dbl_zero:           dq 0.0
    dbl_half:           dq 0.5
    dbl_one:            dq 1.0
    dbl_two:            dq 2.0
    dbl_fov_tan:        dq 0.70
    dbl_fov_sq:         dq 0.49                 ; 0.70 * 0.70
    dbl_proj_k:         dq 0.35714285714285715  ; 1.0 / (4.0 * 0.70)
    dbl_inf:            dq 1.0e9
    dbl_eps:            dq 1.0e-12
    dbl_huge:           dq 1.0e30

    ; Floor shading thresholds
    dbl_flr_min_dy:     dq 0.35
    dbl_flr_max_d:      dq 16.0
    dbl_flr_near:       dq 2.8
    dbl_flr_mid:        dq 7.5

    ; Wall & snake geometry / shading constants
    dbl_seam_lo:        dq 0.06
    dbl_seam_hi:        dq 0.94
    dbl_seg_seam_lo:    dq 0.08
    dbl_seg_seam_hi:    dq 0.92
    dbl_seam_max_d:     dq 11.0
    dbl_side_shade:     dq 1.25
    dbl_wall_d1:        dq 2.2
    dbl_wall_d2:        dq 4.5
    dbl_wall_d3:        dq 7.5
    dbl_wall_d4:        dq 11.0

    ; Snake body vertical extent: z in [0.0, 0.58] (eye height = 0.50)
    dbl_seg_top_k:      dq 0.08                 ; 0.58 - 0.50
    dbl_seg_d1:         dq 2.5
    dbl_seg_d2:         dq 5.5
    dbl_seg_d3:         dq 9.0

    ; Food 3D billboard vertical extent: z in [0.22, 0.82]
    dbl_food_min_z:     dq 0.25
    dbl_food_top_k:     dq 0.32                 ; 0.82 - 0.50
    dbl_food_bot_k:     dq 0.28                 ; 0.50 - 0.22
    dbl_food_hw_k:      dq 0.60                 ; 2.0 * 0.30 (aspect-corrected half width)
    dbl_food_min_hw:    dq 0.65
    dbl_food_r_core:    dq 0.35
    dbl_food_r_mid:     dq 0.75
    dbl_food_r_max:     dq 1.05

    ; ANSI SGR color table indexed by COL_* (0..14)
    ansi_col_0:         db 0x1B, "[0m", 0
    ansi_col_1:         db 0x1B, "[0;90m", 0
    ansi_col_2:         db 0x1B, "[0;37m", 0
    ansi_col_3:         db 0x1B, "[0;90m", 0
    ansi_col_4:         db 0x1B, "[1;36m", 0
    ansi_col_5:         db 0x1B, "[0;36m", 0
    ansi_col_6:         db 0x1B, "[0;34m", 0
    ansi_col_7:         db 0x1B, "[0;90m", 0
    ansi_col_8:         db 0x1B, "[1;92m", 0
    ansi_col_9:         db 0x1B, "[0;32m", 0
    ansi_col_10:        db 0x1B, "[0;32m", 0
    ansi_col_11:        db 0x1B, "[1;91m", 0
    ansi_col_12:        db 0x1B, "[1;93m", 0
    ansi_col_13:        db 0x1B, "[1;97m", 0
    ansi_col_14:        db 0x1B, "[1;91m", 0

    align 8
    ansi_col_table:
        dq ansi_col_0, ansi_col_1, ansi_col_2, ansi_col_3, ansi_col_4
        dq ansi_col_5, ansi_col_6, ansi_col_7, ansi_col_8, ansi_col_9
        dq ansi_col_10, ansi_col_11, ansi_col_12, ansi_col_13, ansi_col_14

    str_score_prefix:   db "SCORE: ", 0
    str_over_wall:      db " GAME OVER - HIT WALL ", 0
    str_over_self:      db " GAME OVER - HIT SELF ", 0
    str_over_win:       db "   VICTORY - FULL!    ", 0
    str_over_hint:      db " [R] Restart  [Q] Quit ", 0
    str_box_border:     db "+------------------------+", 0
    str_box_empty:      db "|                        |", 0

section .bss
    align 16
    cam_pos_x:          resq 1
    cam_pos_y:          resq 1
    cam_dir_x:          resq 1
    cam_dir_y:          resq 1
    cam_plane_x:        resq 1
    cam_plane_y:        resq 1
    vp_half_y:          resq 1
    vp_proj_scale:      resq 1

section .text
    global render_u32_to_dec
    global render_put_str
    global render_clear_and_bg
    global render_raycast_world
    global render_food_sprite
    global render_hud_and_overlay
    global render_present
    global render_frame

; -----------------------------------------------------------------------------
; render_u32_to_dec - Convert uint32 in edi to ASCII decimal digits at [rsi]
; Inputs:  edi = unsigned 32-bit integer, rsi = destination buffer
; Returns: eax = number of characters written (not null-terminated)
; -----------------------------------------------------------------------------
render_u32_to_dec:
    mov     eax, edi
    lea     r8, [rsi + 16]          ; temporary reverse write pointer
    mov     r9, r8
    mov     ecx, 10
.digit_loop:
    xor     edx, edx
    div     ecx
    add     dl, '0'
    dec     r8
    mov     [r8], dl
    test    eax, eax
    jnz     .digit_loop

    mov     rax, r9
    sub     rax, r8                 ; length
    mov     rcx, rax
    mov     rdi, rsi
.copy_fwd:
    mov     dl, [r8]
    mov     [rdi], dl
    inc     r8
    inc     rdi
    dec     rcx
    jnz     .copy_fwd
    ret

; -----------------------------------------------------------------------------
; render_put_str - Write null-terminated string into char_buf/color_buf at (x,y)
; Inputs: edi = start x, esi = y, rdx = c-string ptr, ecx = color ID
; -----------------------------------------------------------------------------
render_put_str:
    test    esi, esi
    js      .done
    cmp     esi, [screen_h]
    jge     .done

    mov     r8d, [screen_w]
    mov     r9d, esi
    imul    r9d, r8d                ; row base = y * W
    lea     r10, [char_buf]
    lea     r11, [color_buf]

.loop:
    movzx   eax, byte [rdx]
    test    al, al
    jz      .done
    test    edi, edi
    js      .next
    cmp     edi, r8d
    jge     .done

    push    rbx
    mov     ebx, r9d
    add     ebx, edi
    mov     [r10 + rbx], al
    mov     [r11 + rbx], cl
    pop     rbx

.next:
    inc     edi
    inc     rdx
    jmp     .loop
.done:
    ret

; -----------------------------------------------------------------------------
; render_clear_and_bg - Compute camera basis, clear buffers, cast 3D floor tiles
; -----------------------------------------------------------------------------
render_clear_and_bg:
    push    rbp
    mov     rbp, rsp
    push    rbx
    push    r12
    push    r13
    push    r14
    sub     rsp, 48

    ; 1. Compute camera position at center of head cell: (head_x + 0.5, head_y + 0.5)
    xorps   xmm0, xmm0
    cvtsi2sd xmm0, dword [snake_x]
    addsd   xmm0, [dbl_half]
    movsd   [cam_pos_x], xmm0

    xorps   xmm0, xmm0
    cvtsi2sd xmm0, dword [snake_y]
    addsd   xmm0, [dbl_half]
    movsd   [cam_pos_y], xmm0

    ; 2. Compute forward direction and orthogonal camera plane
    mov     eax, [snake_dir]
    and     eax, 3
    lea     rcx, [dir_dx]
    lea     rdx, [dir_dy]

    xorps   xmm0, xmm0
    cvtsi2sd xmm0, dword [rcx + rax * 4]
    movsd   [cam_dir_x], xmm0       ; dir_x

    xorps   xmm1, xmm1
    cvtsi2sd xmm1, dword [rdx + rax * 4]
    movsd   [cam_dir_y], xmm1       ; dir_y

    ; plane_x = -dir_y * FOV_TAN, plane_y = dir_x * FOV_TAN
    movsd   xmm2, [dbl_zero]
    subsd   xmm2, xmm1
    mulsd   xmm2, [dbl_fov_tan]
    movsd   [cam_plane_x], xmm2

    movsd   xmm3, xmm0
    mulsd   xmm3, [dbl_fov_tan]
    movsd   [cam_plane_y], xmm3

    ; 3. Compute viewport horizon (vp_half_y) and projection scale (vp_proj_scale)
    mov     r12d, [screen_w]
    mov     r13d, [screen_h]

    mov     eax, r13d
    dec     eax                     ; VP_H = H - 1 (row 0 reserved for score)
    xorps   xmm0, xmm0
    cvtsi2sd xmm0, eax
    mulsd   xmm0, [dbl_half]
    addsd   xmm0, [dbl_one]         ; 1.0 + 0.5 * (H - 1)
    movsd   [vp_half_y], xmm0

    xorps   xmm1, xmm1
    cvtsi2sd xmm1, r12d
    mulsd   xmm1, [dbl_proj_k]      ; W / (4.0 * FOV_TAN)
    movsd   [vp_proj_scale], xmm1

    ; 4. Clear char_buf (' '), color_buf (COL_DEFAULT), and zbuf (+INF)
    mov     ecx, r12d
    imul    ecx, r13d               ; total pixels = W * H
    lea     rdi, [char_buf]
    lea     rsi, [color_buf]
    lea     rdx, [zbuf]
    movsd   xmm0, [dbl_inf]
    xor     eax, eax
.clr_loop:
    cmp     eax, ecx
    jge     .floor_start
    mov     byte [rdi + rax], ' '
    mov     byte [rsi + rax], COL_DEFAULT
    movsd   [rdx + rax * 8], xmm0
    inc     eax
    jmp     .clr_loop

.floor_start:
    ; 5. Cast 3D perspective floor checkerboard for rows y = 1 .. H - 1
    xorps   xmm7, xmm7
    cvtsi2sd xmm7, r12d             ; double(W)
    mov     r14d, 1                 ; y = 1
.row_loop:
    cmp     r14d, r13d
    jge     .done

    xorps   xmm0, xmm0
    cvtsi2sd xmm0, r14d
    subsd   xmm0, [vp_half_y]       ; dy = y - vp_half_y
    ucomisd xmm0, [dbl_flr_min_dy]
    jbe     .next_row               ; ceiling / horizon: leave dark space

    ; row_dist = (0.5 * vp_proj_scale) / dy
    movsd   xmm1, [vp_proj_scale]
    mulsd   xmm1, [dbl_half]
    divsd   xmm1, xmm0              ; xmm1 = row_dist
    ucomisd xmm1, [dbl_flr_max_d]
    ja      .next_row

    ; step_x = row_dist * 2 * plane_x / W, step_y = row_dist * 2 * plane_y / W
    movsd   xmm2, [cam_plane_x]
    mulsd   xmm2, [dbl_two]
    mulsd   xmm2, xmm1
    divsd   xmm2, xmm7              ; xmm2 = step_x

    movsd   xmm3, [cam_plane_y]
    mulsd   xmm3, [dbl_two]
    mulsd   xmm3, xmm1
    divsd   xmm3, xmm7              ; xmm3 = step_y

    ; fx = cam_pos_x + row_dist * (dir_x - plane_x)
    movsd   xmm4, [cam_dir_x]
    subsd   xmm4, [cam_plane_x]
    mulsd   xmm4, xmm1
    addsd   xmm4, [cam_pos_x]       ; xmm4 = fx

    ; fy = cam_pos_y + row_dist * (dir_y - plane_y)
    movsd   xmm5, [cam_dir_y]
    subsd   xmm5, [cam_plane_y]
    mulsd   xmm5, xmm1
    addsd   xmm5, [cam_pos_y]       ; xmm5 = fy

    mov     ebx, r14d
    imul    ebx, r12d               ; row offset = y * W
    lea     rdi, [char_buf]
    lea     rsi, [color_buf]
    xor     ecx, ecx                ; x = 0

.col_loop:
    cmp     ecx, r12d
    jge     .next_row

    ; Compute floor(fx) + floor(fy) parity
    cvttsd2si eax, xmm4
    xorps   xmm6, xmm6
    cvtsi2sd xmm6, eax
    ucomisd xmm4, xmm6
    sbb     eax, 0                  ; true floor(fx)

    cvttsd2si edx, xmm5
    xorps   xmm6, xmm6
    cvtsi2sd xmm6, edx
    ucomisd xmm5, xmm6
    sbb     edx, 0                  ; true floor(fy)

    add     eax, edx
    and     eax, 1                  ; parity in {0, 1}

    ; Distance-graded subtle floor ASCII tiles
    ucomisd xmm1, [dbl_flr_near]
    jb      .flr_near
    ucomisd xmm1, [dbl_flr_mid]
    jb      .flr_mid

    ; Far floor: only parity 0 shows faint dark dot
    test    eax, eax
    jnz     .advance_flr
    mov     r8d, ebx
    add     r8d, ecx
    mov     byte [rdi + r8], '.'
    mov     byte [rsi + r8], COL_FLOOR_B
    jmp     .advance_flr

.flr_near:
    mov     r8d, ebx
    add     r8d, ecx
    test    eax, eax
    jnz     .flr_near_odd
    mov     byte [rdi + r8], ':'
    mov     byte [rsi + r8], COL_FLOOR_A
    jmp     .advance_flr
.flr_near_odd:
    mov     byte [rdi + r8], '.'
    mov     byte [rsi + r8], COL_FLOOR_B
    jmp     .advance_flr

.flr_mid:
    test    eax, eax
    jnz     .advance_flr
    mov     r8d, ebx
    add     r8d, ecx
    mov     byte [rdi + r8], '.'
    mov     byte [rsi + r8], COL_FLOOR_A

.advance_flr:
    addsd   xmm4, xmm2
    addsd   xmm5, xmm3
    inc     ecx
    jmp     .col_loop

.next_row:
    inc     r14d
    jmp     .row_loop

.done:
    add     rsp, 48
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    pop     rbp
    ret

; -----------------------------------------------------------------------------
; render_raycast_world - Per-column DDA raycasting for outer walls & snake body
; -----------------------------------------------------------------------------
%define RC_RAY_DX       (rbp - 48)
%define RC_RAY_DY       (rbp - 56)
%define RC_DELTA_X      (rbp - 64)
%define RC_DELTA_Y      (rbp - 72)
%define RC_SIDE_X       (rbp - 80)
%define RC_SIDE_Y       (rbp - 88)
%define RC_HIT_DIST     (rbp - 96)
%define RC_WALL_U       (rbp - 104)
%define RC_STEP_X       (rbp - 108)
%define RC_STEP_Y       (rbp - 112)
%define RC_MAP_X        (rbp - 116)
%define RC_MAP_Y        (rbp - 120)
%define RC_HIT_SIDE     (rbp - 124)
%define RC_SNAKE_CNT    (rbp - 128)
%define RC_SNAKE_ARR    (rbp - 1152)

render_raycast_world:
    push    rbp
    mov     rbp, rsp
    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 1152               ; 6 pushes -> aligned; 1152 = 16 * 72

    mov     r13d, [screen_w]        ; W
    mov     r14d, [screen_h]        ; H
    lea     r15, [grid]
    xor     r12d, r12d              ; col = 0

.col_loop:
    cmp     r12d, r13d
    jge     .done

    ; camera_x = 2.0 * (col + 0.5) / W - 1.0
    xorps   xmm0, xmm0
    cvtsi2sd xmm0, r12d
    addsd   xmm0, [dbl_half]
    mulsd   xmm0, [dbl_two]
    xorps   xmm1, xmm1
    cvtsi2sd xmm1, r13d
    divsd   xmm0, xmm1
    subsd   xmm0, [dbl_one]         ; xmm0 = camera_x

    ; ray_dir = cam_dir + cam_plane * camera_x
    movsd   xmm1, [cam_plane_x]
    mulsd   xmm1, xmm0
    addsd   xmm1, [cam_dir_x]
    movsd   [RC_RAY_DX], xmm1

    movsd   xmm2, [cam_plane_y]
    mulsd   xmm2, xmm0
    addsd   xmm2, [cam_dir_y]
    movsd   [RC_RAY_DY], xmm2

    ; Initialize map_x, map_y to camera head cell
    mov     eax, [snake_x]
    mov     [RC_MAP_X], eax
    mov     eax, [snake_y]
    mov     [RC_MAP_Y], eax
    mov     dword [RC_SNAKE_CNT], 0

    ; delta_dist_x = (|ray_dir_x| < 1e-12) ? 1e30 : |1.0 / ray_dir_x|
    movdqu  xmm7, [abs_mask]
    movsd   xmm3, xmm1
    andpd   xmm3, xmm7
    ucomisd xmm3, [dbl_eps]
    jae     .calc_dx
    movsd   xmm4, [dbl_huge]
    jmp     .store_dx
.calc_dx:
    movsd   xmm4, [dbl_one]
    divsd   xmm4, xmm3
.store_dx:
    movsd   [RC_DELTA_X], xmm4

    ; step_x and initial side_dist_x = 0.5 * delta_dist_x
    mov     dword [RC_STEP_X], 1
    ucomisd xmm1, [dbl_zero]
    jae     .init_sx
    mov     dword [RC_STEP_X], -1
.init_sx:
    mulsd   xmm4, [dbl_half]
    movsd   [RC_SIDE_X], xmm4

    ; delta_dist_y = (|ray_dir_y| < 1e-12) ? 1e30 : |1.0 / ray_dir_y|
    movsd   xmm3, xmm2
    andpd   xmm3, xmm7
    ucomisd xmm3, [dbl_eps]
    jae     .calc_dy
    movsd   xmm4, [dbl_huge]
    jmp     .store_dy
.calc_dy:
    movsd   xmm4, [dbl_one]
    divsd   xmm4, xmm3
.store_dy:
    movsd   [RC_DELTA_Y], xmm4

    ; step_y and initial side_dist_y = 0.5 * delta_dist_y
    mov     dword [RC_STEP_Y], 1
    ucomisd xmm2, [dbl_zero]
    jae     .init_sy
    mov     dword [RC_STEP_Y], -1
.init_sy:
    mulsd   xmm4, [dbl_half]
    movsd   [RC_SIDE_Y], xmm4

    ; --- DDA Ray Marching Loop ---
    mov     ecx, 48                 ; hard step cap
.dda_step:
    movsd   xmm0, [RC_SIDE_X]
    movsd   xmm1, [RC_SIDE_Y]
    ucomisd xmm0, xmm1
    jae     .step_y_axis

    ; Step along X grid boundary (side = 0)
    movsd   [RC_HIT_DIST], xmm0     ; exact perpendicular entry distance
    addsd   xmm0, [RC_DELTA_X]
    movsd   [RC_SIDE_X], xmm0
    mov     eax, [RC_MAP_X]
    add     eax, [RC_STEP_X]
    mov     [RC_MAP_X], eax
    mov     dword [RC_HIT_SIDE], 0
    jmp     .check_cell

.step_y_axis:
    ; Step along Y grid boundary (side = 1)
    movsd   [RC_HIT_DIST], xmm1     ; exact perpendicular entry distance
    addsd   xmm1, [RC_DELTA_Y]
    movsd   [RC_SIDE_Y], xmm1
    mov     eax, [RC_MAP_Y]
    add     eax, [RC_STEP_Y]
    mov     [RC_MAP_Y], eax
    mov     dword [RC_HIT_SIDE], 1

.check_cell:
    ; Bounds guard -> treat out-of-bounds as outer wall
    mov     eax, [RC_MAP_X]
    mov     edx, [RC_MAP_Y]
    test    eax, eax
    js      .hit_outer_wall
    cmp     eax, MAP_W
    jge     .hit_outer_wall
    test    edx, edx
    js      .hit_outer_wall
    cmp     edx, MAP_H
    jge     .hit_outer_wall

    ; Compute fractional face coordinate wall_u in [0, 1)
    cmp     dword [RC_HIT_SIDE], 0
    jne     .u_from_x
    movsd   xmm2, [RC_HIT_DIST]
    mulsd   xmm2, [RC_RAY_DY]
    addsd   xmm2, [cam_pos_y]
    jmp     .u_frac
.u_from_x:
    movsd   xmm2, [RC_HIT_DIST]
    mulsd   xmm2, [RC_RAY_DX]
    addsd   xmm2, [cam_pos_x]
.u_frac:
    cvttsd2si r8d, xmm2
    xorps   xmm3, xmm3
    cvtsi2sd xmm3, r8d
    subsd   xmm2, xmm3
    ucomisd xmm2, [dbl_zero]
    jae     .store_u
    addsd   xmm2, [dbl_one]
.store_u:
    movsd   [RC_WALL_U], xmm2

    ; Inspect cell type in grid[map_y * 16 + map_x]
    mov     r8d, edx
    shl     r8d, 4
    add     r8d, eax
    movzx   r9d, byte [r15 + r8]

    cmp     r9d, CELL_WALL
    je      .hit_outer_wall

    cmp     r9d, CELL_SNAKE
    jne     .next_dda

    ; Record intermediate snake body cube hit (up to 32 per ray)
    mov     r10d, [RC_SNAKE_CNT]
    cmp     r10d, 32
    jge     .next_dda
    lea     rbx, [RC_SNAKE_ARR]
    shl     r10d, 5                 ; * 32 bytes per record
    movsd   xmm0, [RC_HIT_DIST]
    movsd   [rbx + r10 + 0], xmm0
    movsd   xmm0, [RC_WALL_U]
    movsd   [rbx + r10 + 8], xmm0
    mov     eax, [RC_HIT_SIDE]
    mov     [rbx + r10 + 16], eax
    inc     dword [RC_SNAKE_CNT]

.next_dda:
    dec     ecx
    jnz     .dda_step

.hit_outer_wall:
    ; --- Draw Outer Wall Column ---
    movsd   xmm0, [RC_HIT_DIST]
    movsd   xmm1, [vp_proj_scale]
    divsd   xmm1, xmm0              ; scale = vp_proj_scale / dist

    movsd   xmm2, xmm1
    mulsd   xmm2, [dbl_half]        ; half_wall_h = 0.5 * scale

    movsd   xmm3, [vp_half_y]
    subsd   xmm3, xmm2
    cvttsd2si r8d, xmm3             ; raw_y0

    movsd   xmm4, [vp_half_y]
    addsd   xmm4, xmm2
    cvttsd2si r9d, xmm4             ; raw_y1

    ; Clamp draw range [y0..y1] to viewport [1 .. H - 1]
    mov     r10d, r8d
    cmp     r10d, 1
    jge     .w_chk_y0
    mov     r10d, 1
.w_chk_y0:
    mov     r11d, r9d
    mov     eax, r14d
    dec     eax
    cmp     r11d, eax
    jle     .w_chk_y1
    mov     r11d, eax
.w_chk_y1:
    cmp     r10d, r11d
    jg      .draw_snake_hits

    ; Determine base wall character (al) and color (ah) from shaded distance
    movsd   xmm5, xmm0              ; eff_dist = dist
    cmp     dword [RC_HIT_SIDE], 1
    jne     .w_pick_shade
    mulsd   xmm5, [dbl_side_shade]
.w_pick_shade:
    ucomisd xmm5, [dbl_wall_d1]
    jb      .w_s1
    ucomisd xmm5, [dbl_wall_d2]
    jb      .w_s2
    ucomisd xmm5, [dbl_wall_d3]
    jb      .w_s3
    ucomisd xmm5, [dbl_wall_d4]
    jb      .w_s4
    mov     al, ':'
    mov     dl, COL_WALL_FAR
    jmp     .w_check_seam
.w_s1:
    mov     al, '#'
    mov     dl, COL_WALL_NEAR
    jmp     .w_check_seam
.w_s2:
    mov     al, 'H'
    mov     dl, COL_WALL_NEAR
    cmp     dword [RC_HIT_SIDE], 0
    je      .w_check_seam
    mov     dl, COL_WALL_MID
    jmp     .w_check_seam
.w_s3:
    mov     al, '='
    mov     dl, COL_WALL_MID
    jmp     .w_check_seam
.w_s4:
    mov     al, '+'
    mov     dl, COL_WALL_FAR

.w_check_seam:
    ; Highlight vertical block boundary mortar lines ('|') when not too far
    ucomisd xmm0, [dbl_seam_max_d]
    jae     .w_fill_init
    movsd   xmm6, [RC_WALL_U]
    ucomisd xmm6, [dbl_seam_lo]
    jb      .w_is_seam
    ucomisd xmm6, [dbl_seam_hi]
    jbe     .w_fill_init
.w_is_seam:
    mov     al, '|'
    mov     dl, COL_WALL_EDGE

.w_fill_init:
    lea     rdi, [char_buf]
    lea     rsi, [color_buf]
    lea     rbx, [zbuf]
.w_row_loop:
    cmp     r10d, r11d
    jg      .draw_snake_hits

    mov     ecx, r10d
    imul    ecx, r13d
    add     ecx, r12d               ; idx = y * W + col

    mov     r15b, al
    cmp     r10d, r8d
    je      .w_trim
    cmp     r10d, r9d
    je      .w_trim
    jmp     .w_store
.w_trim:
    mov     r15b, '-'
.w_store:
    mov     [rdi + rcx], r15b
    mov     [rsi + rcx], dl
    movsd   [rbx + rcx * 8], xmm0

    inc     r10d
    jmp     .w_row_loop

.draw_snake_hits:
    lea     r15, [grid]             ; restore r15 = &grid[0]
    mov     ecx, [RC_SNAKE_CNT]
    dec     ecx                     ; draw back-to-front: cnt - 1 down to 0
.s_hit_loop:
    test    ecx, ecx
    js      .next_col

    lea     rbx, [RC_SNAKE_ARR]
    mov     eax, ecx
    shl     eax, 5
    movsd   xmm0, [rbx + rax + 0]   ; seg_dist
    movsd   xmm6, [rbx + rax + 8]   ; seg_u
    mov     edx, [rbx + rax + 16]   ; seg_side

    ; Project snake cube: z in [0.0, 0.58] -> [half_y - 0.08*scale, half_y + 0.50*scale]
    movsd   xmm1, [vp_proj_scale]
    divsd   xmm1, xmm0              ; scale

    movsd   xmm2, xmm1
    mulsd   xmm2, [dbl_seg_top_k]
    movsd   xmm3, [vp_half_y]
    subsd   xmm3, xmm2
    cvttsd2si r8d, xmm3             ; raw_seg_y0

    movsd   xmm2, xmm1
    mulsd   xmm2, [dbl_half]
    movsd   xmm4, [vp_half_y]
    addsd   xmm4, xmm2
    cvttsd2si r9d, xmm4             ; raw_seg_y1

    ; Clamp [r10d .. r11d] to [1 .. H - 1]
    mov     r10d, r8d
    cmp     r10d, 1
    jge     .s_chk_y0
    mov     r10d, 1
.s_chk_y0:
    mov     r11d, r9d
    mov     eax, r14d
    dec     eax
    cmp     r11d, eax
    jle     .s_chk_y1
    mov     r11d, eax
.s_chk_y1:
    cmp     r10d, r11d
    jg      .s_next_hit

    ; Pick green snake body character & color
    movsd   xmm5, xmm0
    cmp     edx, 1
    jne     .s_pick_shade
    mulsd   xmm5, [dbl_side_shade]
.s_pick_shade:
    ucomisd xmm5, [dbl_seg_d1]
    jb      .s_c1
    ucomisd xmm5, [dbl_seg_d2]
    jb      .s_c2
    ucomisd xmm5, [dbl_seg_d3]
    jb      .s_c3
    mov     al, '*'
    mov     dl, COL_SNAKE_FAR
    jmp     .s_chk_seam
.s_c1:
    mov     al, '@'
    mov     dl, COL_SNAKE_NEAR
    jmp     .s_chk_seam
.s_c2:
    mov     al, 'O'
    mov     dl, COL_SNAKE_NEAR
    jmp     .s_chk_seam
.s_c3:
    mov     al, 'o'
    mov     dl, COL_SNAKE_FAR

.s_chk_seam:
    ucomisd xmm6, [dbl_seg_seam_lo]
    jb      .s_is_seam
    ucomisd xmm6, [dbl_seg_seam_hi]
    jbe     .s_fill_rows
.s_is_seam:
    mov     al, '|'
    mov     dl, COL_SNAKE_EDGE

.s_fill_rows:
    lea     rdi, [char_buf]
    lea     rsi, [color_buf]
    lea     rbx, [zbuf]
.s_row_loop:
    cmp     r10d, r11d
    jg      .s_next_hit

    push    rcx
    mov     ecx, r10d
    imul    ecx, r13d
    add     ecx, r12d               ; idx = y * W + col

    ; Depth test against zbuf
    ucomisd xmm0, [rbx + rcx * 8]
    jae     .s_skip_px

    movsd   [rbx + rcx * 8], xmm0
    mov     byte [rdi + rcx], al
    mov     byte [rsi + rcx], dl

    cmp     r10d, r8d
    je      .s_top_bot_edge
    cmp     r10d, r9d
    je      .s_top_bot_edge
    jmp     .s_skip_px
.s_top_bot_edge:
    mov     byte [rdi + rcx], '='
    mov     byte [rsi + rcx], COL_SNAKE_EDGE

.s_skip_px:
    pop     rcx
    inc     r10d
    jmp     .s_row_loop

.s_next_hit:
    dec     ecx
    jmp     .s_hit_loop

.next_col:
    inc     r12d
    jmp     .col_loop

.done:
    add     rsp, 1152
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    pop     rbp
    ret

; -----------------------------------------------------------------------------
; render_food_sprite - Project and rasterize 3D circular food sprite with Z-test
; -----------------------------------------------------------------------------
render_food_sprite:
    push    rbp
    mov     rbp, rsp
    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 72                 ; 6 pushes -> aligned; 72 keeps 8-byte slots (no calls)

    mov     eax, [food_x]
    test    eax, eax
    js      .done
    mov     ecx, [food_y]
    test    ecx, ecx
    js      .done

    ; Relative position (dx, dy) from camera
    xorps   xmm0, xmm0
    cvtsi2sd xmm0, eax
    addsd   xmm0, [dbl_half]
    subsd   xmm0, [cam_pos_x]       ; dx

    xorps   xmm1, xmm1
    cvtsi2sd xmm1, ecx
    addsd   xmm1, [dbl_half]
    subsd   xmm1, [cam_pos_y]       ; dy

    ; Camera depth tz = dx * dir_x + dy * dir_y
    movsd   xmm2, xmm0
    mulsd   xmm2, [cam_dir_x]
    movsd   xmm3, xmm1
    mulsd   xmm3, [cam_dir_y]
    addsd   xmm2, xmm3              ; xmm2 = tz
    ucomisd xmm2, [dbl_food_min_z]
    jbe     .done
    movsd   [rbp - 48], xmm2        ; save tz

    ; Lateral tx = (dx * plane_x + dy * plane_y) / (FOV_TAN^2)
    mulsd   xmm0, [cam_plane_x]
    mulsd   xmm1, [cam_plane_y]
    addsd   xmm0, xmm1
    divsd   xmm0, [dbl_fov_sq]      ; xmm0 = tx

    mov     r12d, [screen_w]        ; W
    mov     r13d, [screen_h]        ; H

    ; center_x = 0.5 * W * (1.0 + tx / tz)
    divsd   xmm0, xmm2
    addsd   xmm0, [dbl_one]
    xorps   xmm4, xmm4
    cvtsi2sd xmm4, r12d
    mulsd   xmm4, [dbl_half]
    mulsd   xmm0, xmm4              ; xmm0 = center_x
    movsd   [rbp - 56], xmm0

    ; Projected vertical span: [vp_half_y - 0.32*scale, vp_half_y + 0.28*scale]
    movsd   xmm1, [vp_proj_scale]
    divsd   xmm1, xmm2              ; scale

    movsd   xmm3, xmm1
    mulsd   xmm3, [dbl_food_top_k]
    movsd   xmm4, [vp_half_y]
    subsd   xmm4, xmm3              ; f_y0

    movsd   xmm5, xmm1
    mulsd   xmm5, [dbl_food_bot_k]
    movsd   xmm6, [vp_half_y]
    addsd   xmm6, xmm5              ; f_y1

    ; center_y and half_h_f
    movsd   xmm7, xmm4
    addsd   xmm7, xmm6
    mulsd   xmm7, [dbl_half]
    movsd   [rbp - 64], xmm7        ; center_y

    movsd   xmm7, xmm6
    subsd   xmm7, xmm4
    mulsd   xmm7, [dbl_half]
    ucomisd xmm7, [dbl_half]
    jae     .save_hh
    movsd   xmm7, [dbl_half]
.save_hh:
    movsd   [rbp - 72], xmm7        ; half_h_f

    ; half_w_f = max(0.65, 0.60 * scale)
    movsd   xmm3, xmm1
    mulsd   xmm3, [dbl_food_hw_k]
    ucomisd xmm3, [dbl_food_min_hw]
    jae     .save_hw
    movsd   xmm3, [dbl_food_min_hw]
.save_hw:
    movsd   [rbp - 80], xmm3        ; half_w_f

    ; Integer bounding box [r8d..r9d] x [r10d..r11d]
    cvttsd2si r10d, xmm4            ; y0
    cvttsd2si r11d, xmm6            ; y1
    cmp     r11d, r10d
    jge     .clamp_y
    mov     r11d, r10d
.clamp_y:
    cmp     r10d, 1
    jge     .chk_y1
    mov     r10d, 1
.chk_y1:
    mov     eax, r13d
    dec     eax
    cmp     r11d, eax
    jle     .calc_x_box
    mov     r11d, eax

.calc_x_box:
    movsd   xmm0, [rbp - 56]
    subsd   xmm0, xmm3
    cvttsd2si r8d, xmm0             ; x0
    movsd   xmm0, [rbp - 56]
    addsd   xmm0, xmm3
    cvttsd2si r9d, xmm0             ; x1

    test    r8d, r8d
    jns     .chk_x1
    xor     r8d, r8d
.chk_x1:
    mov     eax, r12d
    dec     eax
    cmp     r9d, eax
    jle     .rast_init
    mov     r9d, eax

.rast_init:
    cmp     r8d, r9d
    jg      .done
    cmp     r10d, r11d
    jg      .done

    lea     rdi, [char_buf]
    lea     rsi, [color_buf]
    lea     rbx, [zbuf]
    movsd   xmm2, [rbp - 48]        ; tz

    mov     r14d, r10d              ; y = y0
.fy_loop:
    cmp     r14d, r11d
    jg      .done

    ; v = (y - center_y) / half_h_f
    xorps   xmm5, xmm5
    cvtsi2sd xmm5, r14d
    subsd   xmm5, [rbp - 64]
    divsd   xmm5, [rbp - 72]
    mulsd   xmm5, xmm5              ; v^2

    mov     r15d, r8d               ; x = x0
.fx_loop:
    cmp     r15d, r9d
    jg      .next_fy

    ; u = (x - center_x) / half_w_f
    xorps   xmm4, xmm4
    cvtsi2sd xmm4, r15d
    subsd   xmm4, [rbp - 56]
    divsd   xmm4, [rbp - 80]
    mulsd   xmm4, xmm4              ; u^2
    addsd   xmm4, xmm5              ; r2 = u^2 + v^2

    ; Always allow at least center pixel for tiny distant sprites
    mov     eax, r9d
    sub     eax, r8d
    cmp     eax, 1
    jle     .z_check
    ucomisd xmm4, [dbl_food_r_max]
    ja      .next_fx

.z_check:
    mov     ecx, r14d
    imul    ecx, r12d
    add     ecx, r15d               ; idx = y * W + x
    ucomisd xmm2, [rbx + rcx * 8]
    jae     .next_fx

    movsd   [rbx + rcx * 8], xmm2

    ucomisd xmm4, [dbl_food_r_core]
    jb      .f_core
    ucomisd xmm4, [dbl_food_r_mid]
    jb      .f_mid
    mov     byte [rdi + rcx], '*'
    mov     byte [rsi + rcx], COL_FOOD_RIM
    jmp     .next_fx
.f_core:
    mov     byte [rdi + rcx], '@'
    mov     byte [rsi + rcx], COL_FOOD_CORE
    jmp     .next_fx
.f_mid:
    mov     byte [rdi + rcx], 'O'
    mov     byte [rsi + rcx], COL_FOOD_CORE

.next_fx:
    inc     r15d
    jmp     .fx_loop

.next_fy:
    inc     r14d
    jmp     .fy_loop

.done:
    add     rsp, 72
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    pop     rbp
    ret

; -----------------------------------------------------------------------------
; render_hud_and_overlay - Minimal top-line SCORE bar and Game Over prompt box
; -----------------------------------------------------------------------------
render_hud_and_overlay:
    push    rbp
    mov     rbp, rsp
    push    rbx
    push    r12
    sub     rsp, 32                 ; [rbp-48 .. rbp-17] decimal string scratch

    ; Clear top row 0 with COL_HUD
    mov     ecx, [screen_w]
    lea     rdi, [char_buf]
    lea     rsi, [color_buf]
    xor     eax, eax
.top_clr:
    cmp     eax, ecx
    jge     .draw_score
    mov     byte [rdi + rax], ' '
    mov     byte [rsi + rax], COL_HUD
    inc     eax
    jmp     .top_clr

.draw_score:
    mov     edi, 1
    xor     esi, esi
    lea     rdx, [str_score_prefix]
    mov     ecx, COL_HUD
    call    render_put_str

    mov     edi, [score]
    lea     rsi, [rbp - 48]
    call    render_u32_to_dec
    mov     byte [rbp - 48 + rax], 0

    mov     edi, 8                  ; right after "SCORE: "
    xor     esi, esi
    lea     rdx, [rbp - 48]
    mov     ecx, COL_HUD
    call    render_put_str

    ; Check if game over overlay is needed
    cmp     dword [game_over], 0
    je      .done

    ; Center 26-char wide overlay box
    mov     ebx, [screen_w]
    sub     ebx, 26
    sar     ebx, 1                  ; box_x = (W - 26) / 2
    mov     r12d, [screen_h]
    sub     r12d, 5
    sar     r12d, 1                 ; box_y = (H - 5) / 2

    mov     edi, ebx
    mov     esi, r12d
    lea     rdx, [str_box_border]
    mov     ecx, COL_HUD
    call    render_put_str

    mov     edi, ebx
    lea     esi, [r12d + 1]
    lea     rdx, [str_box_empty]
    mov     ecx, COL_HUD
    call    render_put_str

    ; Reason line
    lea     rdx, [str_over_wall]
    cmp     dword [death_reason], DEATH_SELF
    jne     .chk_win
    lea     rdx, [str_over_self]
    jmp     .put_reason
.chk_win:
    cmp     dword [death_reason], DEATH_WIN
    jne     .put_reason
    lea     rdx, [str_over_win]
.put_reason:
    lea     edi, [ebx + 2]
    lea     esi, [r12d + 1]
    mov     ecx, COL_ALERT
    call    render_put_str

    mov     edi, ebx
    lea     esi, [r12d + 2]
    lea     rdx, [str_box_empty]
    mov     ecx, COL_HUD
    call    render_put_str

    mov     edi, ebx
    lea     esi, [r12d + 3]
    lea     rdx, [str_box_empty]
    mov     ecx, COL_HUD
    call    render_put_str

    lea     edi, [ebx + 2]
    lea     esi, [r12d + 3]
    lea     rdx, [str_over_hint]
    mov     ecx, COL_HUD
    call    render_put_str

    mov     edi, ebx
    lea     esi, [r12d + 4]
    lea     rdx, [str_box_border]
    mov     ecx, COL_HUD
    call    render_put_str

.done:
    add     rsp, 32
    pop     r12
    pop     rbx
    pop     rbp
    ret

; -----------------------------------------------------------------------------
; render_present - Encode ANSI cursor positions & color spans into out_buf
;                  and flush atomically to stdout
; -----------------------------------------------------------------------------
render_present:
    push    rbp
    mov     rbp, rsp
    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 32                 ; maintain 16-byte stack alignment before call write

    mov     r12d, [screen_w]        ; W
    mov     r13d, [screen_h]        ; H
    lea     r14, [out_buf]          ; write cursor into out_buf
    mov     r15d, -1                ; active color ID (-1 = none)
    xor     ebx, ebx                ; y = 0

.row_loop:
    cmp     ebx, r13d
    jge     .flush

    ; Emit ESC [ <y+1> ; 1 H to position cursor without auto-wrap scrolling
    mov     byte [r14], 0x1B
    mov     byte [r14 + 1], '['
    add     r14, 2

    lea     edi, [ebx + 1]
    mov     rsi, r14
    call    render_u32_to_dec
    add     r14, rax

    mov     byte [r14], ';'
    mov     byte [r14 + 1], '1'
    mov     byte [r14 + 2], 'H'
    add     r14, 3

    ; Emit row characters with run-length ANSI color transitions
    mov     ecx, ebx
    imul    ecx, r12d               ; row_base = y * W
    xor     edx, edx                ; x = 0
    lea     r8, [char_buf]
    lea     r9, [color_buf]
    lea     r10, [ansi_col_table]

.col_loop:
    cmp     edx, r12d
    jge     .next_row

    mov     eax, ecx
    add     eax, edx                ; pixel index
    movzx   edi, byte [r9 + rax]    ; target color ID
    cmp     edi, r15d
    je      .emit_char

    cmp     edi, 14
    jbe     .valid_col
    xor     edi, edi
.valid_col:
    mov     r15d, edi
    mov     rsi, [r10 + rdi * 8]    ; pointer to ANSI SGR string
.copy_ansi:
    movzx   r11d, byte [rsi]
    test    r11b, r11b
    jz      .emit_char
    mov     [r14], r11b
    inc     r14
    inc     rsi
    jmp     .copy_ansi

.emit_char:
    mov     r11b, [r8 + rax]
    mov     [r14], r11b
    inc     r14

    inc     edx
    jmp     .col_loop

.next_row:
    inc     ebx
    jmp     .row_loop

.flush:
    ; Append trailing ESC[0m reset
    mov     byte [r14 + 0], 0x1B
    mov     byte [r14 + 1], '['
    mov     byte [r14 + 2], '0'
    mov     byte [r14 + 3], 'm'
    add     r14, 4

    ; Flush entire frame buffer to STDOUT_FILENO (loop on partial writes)
    lea     rbx, [out_buf]
    sub     r14, rbx                ; total byte count
.write_loop:
    test    r14, r14
    jle     .done
    mov     edi, STDOUT_FILENO
    mov     rsi, rbx
    mov     rdx, r14
    call    write
    test    rax, rax
    jle     .done
    add     rbx, rax
    sub     r14, rax
    jmp     .write_loop

.done:
    add     rsp, 32
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    pop     rbp
    ret

; -----------------------------------------------------------------------------
; render_frame - Render complete 3D first-person scene, score bar, and present
; -----------------------------------------------------------------------------
render_frame:
    push    rbp
    mov     rbp, rsp

    call    render_clear_and_bg
    call    render_raycast_world
    call    render_food_sprite
    call    render_hud_and_overlay
    call    render_present

    pop     rbp
    ret

section .note.GNU-stack noalloc noexec nowrite progbits
