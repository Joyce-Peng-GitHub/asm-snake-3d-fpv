# 第一人称 3D 贪吃蛇（Intel x86-64 汇编）文档

本项目使用 **NASM（Intel 语法 x86-64 汇编）** 实现了一个运行在终端中的第一人称 3D 贪吃蛇游戏，遵循 Linux System V AMD64 调用约定，采用 DDA 光线投射（Raycasting）与深度缓冲（Z-Buffer）渲染 ASCII + ANSI 彩色三维画面。

---

## 编译与运行

```bash
make        # 编译生成 ./snake3d
make run    # 编译并运行
make clean  # 清理编译产物
```

### 按键操作

| 按键 | 功能 |
| :--- | :--- |
| `A` / `←` / `H` | 向左瞬间转弯 90° |
| `D` / `→` / `L` | 向右瞬间转弯 90° |
| `W` / `↑` / `K` | 立即向前迈进一格（不按也会按计时器自动前进） |
| `R` | 重新开始游戏 |
| `Q` / `ESC` | 退出游戏并恢复终端状态 |

---

## 目录与模块概览

- `src/common.inc`：地图尺寸、格子类型、方向编码、输入事件、调色板编号、Linux/libc 常量与全局符号 `extern` 声明。
- `src/state.asm`：全局只读方向向量表（`dir_dx`, `dir_dy`）、游戏状态数组（`grid`, `snake_x`, `snake_y` 等）以及渲染帧缓冲（`char_buf`, `color_buf`, `zbuf`, `out_buf`）。
- `src/main.asm`：程序入口与实时事件/计时/重绘主循环。
- `src/term.asm`：终端 Raw 模式配置、非阻塞键盘输入解析、信号退出清理与单调时钟计时。
- `src/game.asm`：随机数生成、场地围墙同步、90° 转向控制、食物随机生成及移动碰撞检测。
- `src/render.asm`：第一人称 3D 地板透视投射、DDA 墙壁与蛇身光线投射、食物 3D 精灵投影、极简分数栏与无闪烁帧输出。

---

## 各模块函数逻辑说明

### 1. 主程序模块（`src/main.asm`）

#### `main`
- **输入**：无
- **返回**：`eax = 0`（正常退出码）
- **逻辑**：
  1. 调用 `term_init` 进入终端 Raw 非阻塞模式与备用屏幕缓冲区，调用 `game_init` 初始化地图、蛇和首个食物。
  2. 记录初始时间戳 `last_step_ms`（保存在 `r12`）并将重绘脏标志 `needs_render`（`r13d`）置 `1`。
  3. 在主循环中依次执行四个阶段：
     - **输入排空**：循环调用 `term_poll_input` 读取所有待处理按键；`Q`/`ESC` 退出主循环，`R` 重置游戏并重置计时器，`A`/`D` 调用左右 90° 转向并在转向生效时标记立即重绘，`W` 在未死亡时立即调用 `game_step` 前进一步并重置步进计时器。
     - **定时自动前进**：当 `game_over == 0` 时，通过 `term_get_time_ms` 计算距上次移动的耗时；若达到 `tick_ms`，调用 `game_step` 自动前进一步并置重绘标志。
     - **窗口尺寸检测**：保存旧尺寸后调用 `term_update_size`；若终端尺寸发生变化，输出清屏序列并触发重绘。
     - **按需渲染与帧率休眠**：仅当 `needs_render != 0` 时调用 `render_frame` 渲染并输出一帧，随后调用 `term_sleep_ms(16)` 休眠约 16 ms（约 60 FPS 响应频率），降低空闲 CPU 占用。
  4. 退出循环后调用 `term_restore` 恢复终端原始状态并返回 `0`。

---

### 2. 终端与计时模块（`src/term.asm`）

#### `term_update_size`
- **输入**：无
- **返回**：无（更新全局变量 `screen_w` 与 `screen_h`）
- **逻辑**：
  1. 调用 `ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws)` 查询当前终端行列数。
  2. 若系统调用失败或返回 `0`，保留默认/当前尺寸。
  3. 将列数限制在 `[MIN_SCREEN_W, MAX_SCREEN_W]`（`48..200`）、行数限制在 `[MIN_SCREEN_H, MAX_SCREEN_H]`（`16..64`），防止越界访问帧缓冲区，最后写入 `screen_w` 和 `screen_h`。

#### `term_init`
- **输入**：无
- **返回**：无
- **逻辑**：
  1. 通过 `fcntl(F_GETFL)` 保存 `stdin` 原始文件状态标志到 `orig_stdin_flags`，并通过 `F_SETFL` 附加 `O_NONBLOCK` 实现非阻塞读取。
  2. 调用 `tcgetattr` 读取原始终端属性到 `orig_termios`；若成功，复制一份到 `raw_termios`，清除 `ICANON`（行缓冲）与 `ECHO`（按键回显）标志，将 `VMIN`、`VTIME` 均设为 `0`，再调用 `tcsetattr(TCSANOW)` 激活 Raw 模式并将 `term_initialized` 置 `1`。
  3. 通过 `signal` 为 `SIGINT`（Ctrl+C）与 `SIGTERM` 注册 `term_sig_handler`，保证异常中断时终端不会残留混乱状态。
  4. 调用 `term_update_size` 获取初始窗口大小，并向 `stdout` 写入 ANSI 序列切换至备用屏幕缓冲区（`?1049h`）并隐藏光标（`?25l`）。

#### `term_restore`
- **输入**：无
- **返回**：无
- **逻辑**：
  1. 向 `stdout` 输出 ANSI 序列重置颜色（`0m`）、显示光标（`?25h`）并退回主屏幕缓冲区（`?1049l`）。
  2. 若 `term_initialized != 0`，调用 `tcsetattr` 恢复 `orig_termios`。
  3. 若 `orig_stdin_flags >= 0`，调用 `fcntl(F_SETFL)` 恢复 `stdin` 原始阻塞标志。

#### `term_sig_handler`
- **输入**：`edi` = 信号编号（如 `SIGINT=2`、`SIGTERM=15`）
- **返回**：不返回（直接终止进程）
- **逻辑**：
  1. 保存信号编号后调用 `term_restore` 还原终端设置与主屏幕。
  2. 以标准 Unix 信号退出码 `128 + sig` 调用 `_exit` 立即退出。

#### `term_poll_input`
- **输入**：无
- **返回**：`eax` = `INPUT_*` 动作枚举值
- **逻辑**：
  1. 每次仅从 `stdin` 非阻塞读取 `1` 字节，避免一次性吞掉连续快速按键；若无数据可读则返回 `INPUT_NONE`。
  2. 匹配单字节按键：`a/A/h/H` 返回 `INPUT_LEFT`，`d/D/l/L` 返回 `INPUT_RIGHT`，`w/W/k/K` 返回 `INPUT_FORWARD`，`r/R` 返回 `INPUT_RESTART`，`q/Q` 返回 `INPUT_QUIT`。
  3. 若首字节为 `0x1B`（`ESC`），继续尝试非阻塞读取下一字节：
     - 若无后续字节，说明用户按下独立 `ESC` 键，返回 `INPUT_QUIT`。
     - 若为 `'['` 或 `'O'`（ANSI 方向键 CSI/SS3 前缀），再读取第 3 字节：`'D'` 映射为 `INPUT_LEFT`（左方向键），`'C'` 映射为 `INPUT_RIGHT`（右方向键），`'A'` 映射为 `INPUT_FORWARD`（上方向键）。

#### `term_get_time_ms`
- **输入**：无
- **返回**：`rax` = 当前单调递增毫秒时间戳
- **逻辑**：调用 `clock_gettime(CLOCK_MONOTONIC, &ts)`，计算 `tv_sec * 1000 + tv_nsec / 1000000` 并返回。

#### `term_sleep_ms`
- **输入**：`rdi` = 休眠毫秒数
- **返回**：无
- **逻辑**：将毫秒拆分为 `tv_sec = ms / 1000` 与 `tv_nsec = (ms % 1000) * 1000000` 构造 `struct timespec`，调用 `nanosleep` 挂起当前线程。

---

### 3. 游戏核心逻辑模块（`src/game.asm`）

#### `rng_seed`
- **输入**：无
- **返回**：无（初始化全局变量 `rng_state`）
- **逻辑**：调用 `clock_gettime(CLOCK_MONOTONIC)`，将秒数乘以黄金分割混合常数 `0x9E3779B97F4A7C15` 后与纳秒数异或；若结果恰好为 `0` 则使用非零兜底常数，写入 `rng_state`。

#### `rng_next`
- **输入**：无
- **返回**：`rax` = 64 位伪随机整数
- **逻辑**：对 `rng_state` 执行经典 `xorshift64` 位移异或变换（左移 13、右移 7、左移 17），更新 `rng_state` 并返回新随机数。

#### `game_sync_grid`
- **输入**：无
- **返回**：无（重建 `16x16` 的 `grid` 数组）
- **逻辑**：
  1. 遍历 `16x16` 网格：四周边界（`x == 0`、`x == 15`、`y == 0`、`y == 15`）写入 `CELL_WALL`，内部格子清空为 `CELL_EMPTY`。
  2. 若当前存在有效食物（`food_x >= 0`），对应格写入 `CELL_FOOD`。
  3. 遍历蛇身下标 `i = 1 .. snake_len - 1`（跳过 `i = 0` 蛇头所在格，因为第一人称摄像机位于蛇头中心，不能遮挡自身视线），将各节身体写入 `CELL_SNAKE`。

#### `game_spawn_food`
- **输入**：无
- **返回**：无（更新 `food_x`、`food_y`，若场地填满则置胜利状态）
- **逻辑**：
  1. 在栈上建立 `256` 字节占用表 `occ[]` 并清零，将蛇的全部节段 `i = 0 .. snake_len - 1`（包含蛇头）标记为已占用。
  2. 扫描内部可活动区域 `x, y in 1..14`，将所有未占用格子的线性下标收集到候选表 `cand[]`。
  3. 若候选空位数量为 `0`，说明整张地图已被蛇填满，置 `game_over = 1`、`death_reason = DEATH_WIN`。
  4. 否则调用 `rng_next`，取 `rng % count` 等概率选中一个空闲候选格，解码出 `food_x = idx & 15`、`food_y = idx >> 4`。由于直接从空位集合采样，即使后期蛇身很长也绝不会退化为死循环。

#### `game_init`
- **输入**：无
- **返回**：无
- **逻辑**：
  1. 若 `rng_state == 0`，调用 `rng_seed` 初始化随机种子。
  2. 初始化蛇长为 `3`，朝向东（`DIR_EAST`），三节坐标依次为蛇头 `(5, 8)`、颈部 `(4, 8)`、尾部 `(3, 8)`。
  3. 将开局第一个食物置于正前方 `(10, 8)`，使玩家进入游戏第一眼即可在 3D 视野正中央看到食物目标。
  4. 重置 `score = 0`、`tick_ms = INIT_TICK_MS (380 ms)`、`game_over = 0`、`death_reason = DEATH_NONE`，最后调用 `game_sync_grid` 构建网格。

#### `game_turn_left` / `game_turn_right`
- **输入**：无
- **返回**：`eax` = `1`（转向生效）或 `0`（已结束或被防自咬保护拦截）
- **逻辑**：
  1. 若 `game_over != 0` 直接返回 `0`。
  2. 计算左转 90° 新方向 `(snake_dir + 3) & 3` 或右转 90° 新方向 `(snake_dir + 1) & 3`（无任何过渡帧，瞬间旋转 90°）。
  3. 当 `snake_len > 1` 时，检查新方向是否与**上一次实际迈步方向 `last_move_dir` 的反方向** `(last_move_dir + 2) & 3` 相同；若相同则拒绝该次转向并返回 `0`，防止玩家在同一步进周期内连按两次同向转弯导致原地 180° 掉头撞进自身颈部格。
  4. 更新 `snake_dir` 并返回 `1`。

#### `game_step`
- **输入**：无
- **返回**：无
- **逻辑**：
  1. 若 `game_over != 0` 直接返回。
  2. 将当前 `snake_dir` 记录到 `last_move_dir`，并根据方向向量表 `dir_dx`/`dir_dy` 计算蛇头目标坐标 `(nx, ny)`。
  3. **围墙碰撞检测**：若 `nx <= 0`、`nx >= 15`、`ny <= 0`、`ny >= 15` 或 `grid` 对应格为 `CELL_WALL`，判定撞墙死亡（`game_over = 1, death_reason = DEATH_WALL`）并返回。
  4. **食物判定**：比较 `(nx, ny)` 与 `(food_x, food_y)`，设置 `eating` 标志。
  5. **自身碰撞检测**：
     - 若本步吃到食物（尾部不缩回），检查 `(nx, ny)` 是否与 `0 .. snake_len - 1` 任意一节重合；
     - 若未吃到食物（尾部将在本步同时腾空），检查 `(nx, ny)` 是否与 `0 .. snake_len - 2` 任意一节重合；
     - 若重合，判定撞自己死亡（`game_over = 1, death_reason = DEATH_SELF`）并返回。
  6. **推进与生长**：若 `eating == 1` 且未达上限则将 `snake_len` 加 `1`；将数组 `snake_x`/`snake_y` 从尾到头依次向后搬移一格，在 `[0]` 写入新蛇头 `(nx, ny)`。
  7. 若本步吃到食物：`score` 加 `1`，将步进间隔 `tick_ms` 减少 `TICK_DEC_MS`（下限 `MIN_TICK_MS`），并调用 `game_spawn_food` 生成新食物。
  8. 调用 `game_sync_grid` 刷新地图网格。

---

### 4. 第一人称 3D 渲染模块（`src/render.asm`）

#### `render_u32_to_dec`
- **输入**：`edi` = 32 位无符号整数，`rsi` = 输出缓冲区指针
- **返回**：`eax` = 写入的十进制字符长度
- **逻辑**：通过循环除以 `10` 取余数逆序生成数字字符，再正序拷贝回 `rsi`，用于高效格式化分数与 ANSI 行号，无需调用 `sprintf`。

#### `render_put_str`
- **输入**：`edi` = 起始列 `x`，`esi` = 行 `y`，`rdx` = 以 `\0` 结尾的字符串指针，`ecx` = 颜色编号 `COL_*`
- **返回**：无
- **逻辑**：在边界 `[0, screen_w)` 与 `[0, screen_h)` 裁剪范围内，将字符串逐字符写入 `char_buf[y * W + x]`，并同步在 `color_buf[y * W + x]` 写入颜色编号。

#### `render_clear_and_bg`
- **输入**：无
- **返回**：无
- **逻辑**：
  1. **计算摄像机基向量**：摄像机位于蛇头格中心 `(snake_x[0] + 0.5, snake_y[0] + 0.5)`；由 `snake_dir` 查表得到单位前向向量 `(dir_x, dir_y)`，并计算与之正交的视平面向量 `plane = (-dir_y * FOV_TAN, dir_x * FOV_TAN)`（其中 `FOV_TAN = 0.70`）。
  2. **计算视口参数**：第 `0` 行留给分数栏，`1 .. H-1` 为 3D 视口，计算地平线行坐标 `vp_half_y` 及按终端字符 `1:2` 宽高比校正的垂直投影缩放系数 `vp_proj_scale = W / (4 * FOV_TAN)`。
  3. **清空缓冲区**：将 `char_buf` 填为空格、`color_buf` 填为默认色，并将每个像素的浮点深度缓冲 `zbuf` 初始化为 `+1.0e9`。
  4. **3D 地板透视投射（Floor Casting）**：对地平线以下的每一行计算地面垂直距离 `row_dist = (0.5 * vp_proj_scale) / (y - vp_half_y)`，沿扫描线线性插值世界坐标 `(fx, fy)`，根据 `(floor(fx) + floor(fy)) & 1` 棋盘格奇偶性与距离远近绘制 `:` / `.` 透视地砖，使蛇在场地中央前进时也能清晰感知三维移动速度与格距。

#### `render_raycast_world`
- **输入**：无
- **返回**：无
- **逻辑**：
  1. 对屏幕每一列 `col = 0 .. W - 1` 计算归一化视平面坐标 `camera_x = 2 * (col + 0.5) / W - 1` 与光线方向 `ray_dir = cam_dir + cam_plane * camera_x`。
  2. 计算 DDA 跨格步长 `delta_dist_x = |1 / ray_dir_x|`、`delta_dist_y = |1 / ray_dir_y|`；由于摄像机严格位于蛇头格正中心 `(map_x + 0.5, map_y + 0.5)`，初始边界距离恒为 `0.5 * delta_dist`。
  3. **DDA 步进与多目标记录**：沿网格逐步推进，计算无鱼眼畸变的精确垂直入射距离 `hit_dist` 及命中面横向纹理坐标 `wall_u in [0, 1)`：
     - 若途中穿过 `CELL_SNAKE`（自己的蛇身格），将该节蛇身的 `(hit_dist, wall_u, hit_side)` 记录到栈上数组 `snake_hits[]`，光线继续向后穿透以渲染蛇身后方更高的围墙；
     - 若命中 `CELL_WALL`（四周外围墙），停止 DDA。
  4. **绘制外围墙列**：按高度 `z in [0.0, 1.0]` 投影计算屏幕上下边界，结合距离衰减与朝向明暗（南北面乘 `1.25` 阴影系数）选择 `#`、`H`、`=`、`+`、`:` 字符与青蓝色调；在方块接缝处（`wall_u < 0.06` 或 `> 0.94`）绘制竖向灰缝 `|`、上下沿绘制 `-`，并更新每个像素的 `zbuf`。
  5. **由远及近绘制 3D 蛇身方块**：逆序遍历 `snake_hits[]`，将蛇身作为高度 `z in [0.0, 0.58]` 的三维绿色方块投影到屏幕（高于视线 `0.50` 因而相邻节段严丝合缝无镂空，同时低于 `1.0` 外墙从而不遮挡远处高墙），通过 `zbuf` 深度测试后绘制 `@`、`O`、`o`、`*` 及节段边框 `|` / `=` 并写入新深度。

#### `render_food_sprite`
- **输入**：无
- **返回**：无
- **逻辑**：
  1. 计算食物中心 `(food_x + 0.5, food_y + 0.5)` 相对摄像机的偏移 `(dx, dy)`。
  2. 投影到摄像机空间：纵向深度 `tz = dx * dir_x + dy * dir_y`（若 `tz <= 0.25` 说明在身后则跳过），横向偏移 `tx = (dx * plane_x + dy * plane_y) / FOV_TAN^2`。
  3. 计算屏幕水平中心 `center_x = 0.5 * W * (1 + tx / tz)`，按高度区间 `z in [0.22, 0.82]` 与字符宽高比计算投影包围盒。
  4. 遍历包围盒内每个字符像素，计算归一化椭圆半径 `r^2 = u^2 + v^2`（`<= 1.05` 裁剪出球形轮廓），逐像素对比 `tz < zbuf[y * W + x]` 进行遮挡裁剪，由内向外填充高亮红心 `@`、`O` 与金色外缘 `*`。

#### `render_hud_and_overlay`
- **输入**：无
- **返回**：无
- **逻辑**：
  1. 将屏幕第 `0` 行清空并以高亮白色绘制极简分数栏 `SCORE: <N>`。
  2. 当 `game_over != 0` 时，在屏幕正中央叠加简洁提示框，根据 `death_reason` 显示死因（`GAME OVER - HIT WALL`、`GAME OVER - HIT SELF` 或 `VICTORY - FULL!`）及重开/退出按键提示（`[R] Restart  [Q] Quit`）。

#### `render_present`
- **输入**：无
- **返回**：无
- **逻辑**：
  1. 遍历 `H` 行 `W` 列，在每行开头向 `out_buf` 写入精确光标定位序列 `ESC[<y+1>;1H`（避免写满终端最后一列时触发终端自动换行滚屏 bug）。
  2. 记录当前激活颜色 `cur_col`，仅当相邻像素的 `color_buf` 颜色发生变化时才从 `ansi_col_table` 拷贝对应的 ANSI SGR 颜色转义码，大幅压缩输出字节数。
  3. 帧尾追加 `ESC[0m`，并通过循环 `write(STDOUT_FILENO, ...)` 一次性原子刷新整帧缓冲，实现零闪烁渲染。

#### `render_frame`
- **输入**：无
- **返回**：无
- **逻辑**：渲染总调度入口，按顺序调用 `render_clear_and_bg` → `render_raycast_world` → `render_food_sprite` → `render_hud_and_overlay` → `render_present` 完成一帧完整输出。
