; =============================================================================
; common.inc - Shared constants and external symbol declarations
; Intel-syntax x86-64 Assembly (NASM)
; =============================================================================

%ifndef COMMON_INC
%define COMMON_INC

; --- Arena Grid Dimensions ---
MAP_W               equ 16
MAP_H               equ 16
MAP_CELLS           equ (MAP_W * MAP_H)
MAX_SNAKE_LEN       equ 256

; --- Grid Cell Types ---
CELL_EMPTY          equ 0
CELL_WALL           equ 1
CELL_SNAKE          equ 2
CELL_FOOD           equ 3

; --- Cardinal Directions (90-degree clockwise steps) ---
DIR_EAST            equ 0       ; (+1,  0)
DIR_SOUTH           equ 1       ; ( 0, +1)
DIR_WEST            equ 2       ; (-1,  0)
DIR_NORTH           equ 3       ; ( 0, -1)

; --- Game Over / Death Reasons ---
DEATH_NONE          equ 0
DEATH_WALL          equ 1
DEATH_SELF          equ 2
DEATH_WIN           equ 3

; --- Player Input Actions ---
INPUT_NONE          equ 0
INPUT_LEFT          equ 1
INPUT_RIGHT         equ 2
INPUT_FORWARD       equ 3
INPUT_RESTART       equ 4
INPUT_QUIT          equ 5

; --- Viewport / Framebuffer Limits ---
MIN_SCREEN_W        equ 48
MIN_SCREEN_H        equ 16
DEF_SCREEN_W        equ 96
DEF_SCREEN_H        equ 30
MAX_SCREEN_W        equ 200
MAX_SCREEN_H        equ 64
MAX_PIXELS          equ (MAX_SCREEN_W * MAX_SCREEN_H)
OUT_BUF_SIZE        equ (MAX_PIXELS * 16 + 1024)

; --- Logical Color Palette IDs ---
COL_DEFAULT         equ 0
COL_SKY             equ 1
COL_FLOOR_A         equ 2
COL_FLOOR_B         equ 3
COL_WALL_NEAR       equ 4
COL_WALL_MID        equ 5
COL_WALL_FAR        equ 6
COL_WALL_EDGE       equ 7
COL_SNAKE_NEAR      equ 8
COL_SNAKE_FAR       equ 9
COL_SNAKE_EDGE      equ 10
COL_FOOD_CORE       equ 11
COL_FOOD_RIM        equ 12
COL_HUD             equ 13
COL_ALERT           equ 14

; --- Timing Parameters (milliseconds) ---
INIT_TICK_MS        equ 380
MIN_TICK_MS         equ 160
TICK_DEC_MS         equ 8
FRAME_SLEEP_MS      equ 16

; --- Linux x86-64 System / Libc Constants ---
STDIN_FILENO        equ 0
STDOUT_FILENO       equ 1

TCSANOW             equ 0
ICANON              equ 0x02
ECHO                equ 0x08
TERMIOS_LFLAG_OFF   equ 12
TERMIOS_CC_OFF      equ 17
VTIME               equ 5
VMIN                equ 6

TIOCGWINSZ          equ 0x5413
F_GETFL             equ 3
F_SETFL             equ 4
O_NONBLOCK          equ 0x800
CLOCK_MONOTONIC     equ 1
SIGINT              equ 2
SIGTERM             equ 15

; --- Shared Global State (defined in src/state.asm) ---
%ifndef IN_STATE_ASM
    extern dir_dx
    extern dir_dy

    extern screen_w
    extern screen_h
    extern term_initialized
    extern orig_stdin_flags
    extern orig_termios
    extern raw_termios

    extern rng_state
    extern grid
    extern snake_x
    extern snake_y
    extern snake_len
    extern snake_dir
    extern last_move_dir
    extern food_x
    extern food_y
    extern score
    extern tick_ms
    extern game_over
    extern death_reason
    extern running

    extern char_buf
    extern color_buf
    extern zbuf
    extern out_buf
%endif

%endif ; COMMON_INC
