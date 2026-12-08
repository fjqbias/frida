# Frida arm64 入口桩改造：LDR 字面量 → MOVZ/MOVK

## 背景

部分反调试按指令形态检测 inline hook：

```asm
LDR X16, #8      ; 0x58000050
BR  X16          ; 0xD61F0200
.quad target
```

判据通常是首 4 字节等于 `0x58000050` / `0x58000051`，或掩码
`(insn & 0xFFFFFC1F) == 0x58000000`。目标是让入口不再呈现这种形态，语义保持等价。

## Frida 已有的三档入口桩

`_gum_interceptor_backend_activate_trampoline` 按 `redirect_code_size` 分支：

| size | 形态 | 触发条件 |
| --- | --- | --- |
| 4 | `B trampoline` | Linux/Android + 近分配成功（±128MB） |
| 8 | `ADRP Xn, page` + `BR Xn` | ADRP ±4GB 内可达 |
| 16 | `LDR Xn, #8` + `BR Xn` + literal | 以上失败时的兜底 |

本次只改第 3 档，其余两档不动。

## 改动范围

| 文件 | 内容 |
| --- | --- |
| `gum/arch-arm64/gumarm64writer.c` | 新增 `gum_arm64_writer_put_movz_reg_imm` |
| `gum/arch-arm64/gumarm64writer.h` | 一行声明 |
| `gum/backend-arm64/guminterceptor-arm64.c` | `case GUM_INTERCEPTOR_FULL_REDIRECT_SIZE` 分支 |

MOVZ 编码与已有 MOVK 对齐：

```c
/* MOVK */  ri.sf | 0x72800000 | (hw << 21) | (imm << 5) | ri.index
/* MOVZ */  ri.sf | 0x52800000 | (hw << 21) | (imm << 5) | ri.index
```

64 位下 `sf = 0x80000000`，得基址 `0xD2800000` / `0xF2800000`。

## 生成结果

目标 `0x7B08DC6500`：

```asm
; 改前（16 字节）
0x58000050  LDR X16, #8
0xD61F0200  BR  X16
0x0000007B08DC6500   .quad

; 改后（16 字节）
0xD28CA010  MOVZ X16, #0x6500
0xF2A11B90  MOVK X16, #0x08DC, LSL#16
0xF2C00F70  MOVK X16, #0x007B, LSL#32
0xD61F0200  BR  X16
```

字节数仍为 16，`g_assert(offset <= redirect_code_size)` 不受影响；
寄存器沿用 `data->scratch_reg`（默认 X16），ABI 语义不变。

## 48 位兜底

`MOVZ + 2×MOVK` 覆盖 48 位；更高需第 4 条 MOVK，加 `BR` 共 20 字节，超出 16：

```c
if (on_enter <= 0xFFFFFFFFFFFFULL)  { MOVZ 路径 }
else                                { 原 LDR 字面量路径 }
```

Android 用户态地址约 2³⁹，恒走 MOVZ 分支。

## 未改动

- `GUM_INTERCEPTOR_FULL_REDIRECT_SIZE` 仍为 16，避免牵动 `min_reloc_bytes`、`available_space` 与重定位逻辑；
- `case 4`、`case 8` 保留；
- `gum_arm64_writer_put_ldr_reg_address` 未动，其它调用方行为不变。

## 验证

静态检查通过，未编译（Windows 缺 glib 等依赖）。实机验证方式：

1. 用改造后的 gum 构建 gadget；
2. hook 一个远端函数；
3. dump 入口 16 字节，确认首字为 `0xD28xxxxx` 且无 `.quad`。

## 局限

只规避"按 LDR 字面量形态"匹配的检测。以下两类仍会命中：

- **内存 vs 磁盘字节比对**：任何入口改写都会暴露，与指令形态无关；
- **trampoline 位置**：gum 的可执行页在匿名映射里，扫 maps 的检测照样能发现。
