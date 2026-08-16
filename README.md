# G3M Pro Control for macOS

原生 Apple Silicon 工具。2.4G 模式可读取和写入板载配置，Bluetooth 模式提供连接状态与电量只读视图。

## 支持范围

- macOS 26
- Apple Silicon `arm64`
- HECATE / 漫步者 G3M Pro 2.4G 接收器：`VID 320F / PID 706E`
- Bluetooth 模式自动识别设备并订阅标准 Battery Service 电量；DPI 和回报率配置需要 2.4G 接收器

## 功能

- 读取当前板载配置、传感器型号、DPI 步进和电量
- 自动区分 2.4G 完整控制、Bluetooth 只读和未连接状态，切换连接时不保留旧配置值
- 显示并编辑 7 个 DPI 档位，按传感器支持的步进编码
- 切换当前 DPI 档位，并在完整 profile 写入后读回确认
- 鼠标 DPI 按键与软件界面双向同步；退出时恢复原始按键映射
- 设置 125 / 250 / 500 / 1000 / 2000 Hz 回报率
- 设置直线修正、波纹修正、防抖和静默高度
- 写入前自动备份 profile，写入后完整读回验证
- 原生 `.icns` 图标、紧凑三页产品界面

## 电量与续航

主页同时显示：

- **可用时长**：按当前电量和最近综合耗电速度估算的剩余时间
- **综合续航**：按相同使用方式，从 100% 到 0% 的预计总时长

两项指标都包含实际使用、待机和鼠标休眠，不代表纯连续游戏时长。估算使用最近一次放电周期中满足条件的样本对，以耗电斜率中位数降低电量百分比量化和刷新间隔带来的波动。数据不足时不会输出推测数字。

## 构建

依赖 Homebrew `hidapi`：

```bash
brew install hidapi
git clone git@github.com:BoBppy/g3mpro-macos.git
cd g3mpro-macos
./build.sh
open "dist/G3M Pro Control.app"
```

构建结果为 `dist/G3M Pro Control.app`。应用使用稳定 bundle identifier `local.g3mpro.control` 和本地 designated requirement，避免每次重建都改变输入监控授权身份。

## 回归测试

```bash
./Tools/run_regressions.sh
```

脚本执行纯 Swift 连接与电量算法回归、C HID 按键监听 mock，以及 Swift 格式检查。真机发布前仍需检查 2.4G 连接、DPI 档位、回报率、退出映射恢复和系统日志。

## 项目结构

- `Sources/G3MCore`：可独立验证的连接能力、电量估算与格式化
- `Sources/G3MProControl`：AppKit 界面、配置模型、持久化和 BLE 电量
- `Sources/CHIDBridge`：已验证的 64 字节 HID 协议和设备会话
- `Tests/G3MCoreRegression`：无需完整 Xcode 的 Swift 回归程序
- `Tests/CHIDBridgeRegression`：不连接真机的 HID 按键监听协议回归
- `research`：本地逆向证据和探针源码，不是生产依赖

## 协议摘要

- HID 报告长度 64 字节，Report ID `0x04`
- 校验和为字节 3...63 的 16 位求和，写入字节 1...2
- `0x01` 开始配置会话，`0x02` 提交并结束
- `0x28` 切换 DPI 档位，`0x29` 设置回报率
- 完整板载 profile 写入后必须重新读取并逐字节校验
- DPI 按键同步优先使用原驱动的临时 `0x0B` 映射；不支持时回退至可恢复的 `0x09` 路径

## License

[MIT](LICENSE)
