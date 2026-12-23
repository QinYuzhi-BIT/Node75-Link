# Node75 Link

**在 macOS 27 上缓解 NuPhy Node75 HP 蓝牙断连的 Swift 小工具。** 它在 Mac 端向系统请求低延迟连接，保留原有配对和键盘固件。应用在后台运行，不占用菜单栏和 Dock。

在一把 Node75 HP 上，Mac 接受请求后，连接间隔从 15 ms 变为 30 ms，允许键盘连续跳过的连接事件从 22 次变为 0 次。一次 15 分钟的被动测试中没有记录到断连。**次日系统切回原参数后，键盘仍发生过两次超时，随后工具再次确认了 30 ms / 0。** 这是一种临时缓解办法，不能保证消除断连。

[排查过程与实测数据](docs/diagnosis.md) · [Swift 源码](Sources/Node75.swift) · [只读统计脚本](Tools/check-link.sh)

## 适用范围

| 项目 | 本次验证环境 |
|---|---|
| Mac | Apple Silicon，macOS 27.3.1（26C91） |
| 键盘 | NuPhy Node75 HP 高轴版，固件 1.0.10.6 |
| 连接 | 低功耗蓝牙，通道 1，设备名 `Node 75 HP-1` |
| 设备筛选 | 厂商 ID 2007，HID 用途页 1、用途 6 |

程序只处理已经连接且符合以上条件的键盘。USB、2.4 GHz 接收器、其他蓝牙通道和 LP 版均不在当前范围内。其他系统版本未经验证。本项目与 NuPhy、Apple 无隶属关系。

## 先确认是否有相同症状

在装有 Git 和 Command Line Tools 的 Mac 上运行以下命令。只想检查日志时，无需构建应用。

```sh
git clone https://github.com/QinYuzhi-BIT/Node75-Link.git
cd Node75-Link
./Tools/check-link.sh 10m
```

脚本统计最近 10 分钟内这把键盘的断开、重新就绪和参数事件，只输出汇总和最后一条参数记录。若反复出现断开、重新就绪，且经常看到 `15.00 ms latency(22)`，可尝试下方方案。如果没有匹配记录，无法仅凭零计数判断键盘稳定。单纯的按键重复或输入法卡顿也可能有其他原因。

## 构建与使用

先阅读[构建脚本](build.sh)。在仓库目录中执行以下命令，脚本会在本机编译、临时签名并执行自检，无需 sudo。

```sh
./build.sh
open "build/Node75 Link.app"
```

1. 在 Mac 的蓝牙设置中确认 `Node 75 HP-1` 已连接。首次启动时允许蓝牙访问。
2. **再次打开应用**即可显示控制窗口。首次启动默认不弹窗。查看最近连接间隔、延迟参数和断连次数。显示“已请求”时说明还在等系统记录。
3. 保持与基线相近的打字量，测试相同时长，再运行统计脚本。单独记录空闲、连续打字、睡眠唤醒三种情况。
4. 需要长期使用时，先在窗口里退出，将应用移至个人“应用程序”文件夹，重新打开，再按需勾选“登录时自动启动”。关闭窗口后应用会继续运行。

构建自检中的 `BLE HID present: false` 表示当时未检测到目标键盘。若显示 `runtime: false`，当前系统的接口与本程序不匹配，不要跳过检查。应用采用本地签名，重新构建后系统可能再次询问蓝牙权限。

## 如何停止

- **暂停优化**会释放本应用的连接请求。后续参数由 macOS 协商，可能暂时保留之前的值。
- 完全移除时，再次打开应用，取消“登录时自动启动”，选择“退出 Node75 Link”，再移除应用。无需删除蓝牙配对。

## 原理、风险与隐私

应用通过 IOKit 检查键盘类型，再用 CoreBluetooth 找到唯一的同名已连接设备。系统重新连上键盘后，应用会再次请求低延迟。它不能强制键盘配对或保证 Mac 始终采用同一组参数。

- **续航和手感**。空闲时键盘可能需要更频繁地唤醒，活跃时基础连接间隔也可能变长。尚未测量实际续航和端到端按键延迟。
- **兼容性**。使用两个非公开 CoreBluetooth 接口。系统更新可能改变接口或行为。程序调用前检查方法签名，签名不符时停止请求。
- **本地处理**。程序读取设备属性和经过筛选的 `bluetoothd` 日志，不读取按键内容，不主动联网，不写入键盘固件，也不更改全局蓝牙配置。后台监测会占用少量系统资源。日志缺失时，断连计数可能偏低。

## 参考与致谢

低延迟请求和已连接设备的查找方法参考了 Leonardo Fundora 的 [KeyBoost 设计说明](https://github.com/leonardofundora/KeyBoost/blob/main/docs/DESIGN.md) 与 [CoreBluetooth 接口实现](https://github.com/leonardofundora/KeyBoost/blob/main/Sources/Agent/CBPrivate.swift)。[上游 MIT 许可声明](docs/KeyBoost-LICENSE.txt)适用于上游相关内容。蓝牙连接事件与外设延迟的定义见 [Bluetooth SIG《The Bluetooth LE Primer》§7.6.1.3](https://www.bluetooth.com/wp-content/uploads/2022/05/the-bluetooth-le-primer-v1.2.0.pdf#page=23)。
