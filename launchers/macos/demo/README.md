# 示例 App：快速看界面、走流程

真的 Mac 启动器界面，后端换成假数据。出包、安装、登录、设备、存档都能从头按到尾，不需要游戏文件、手机或 Apple 账号。改界面时用它，不必每次出整份 `S2Arm.app`。

- 只给开发者用：独立的 Swift 包，`build_app.py` 不编它，也不会把它放进 `S2Arm.app` 或随包的引擎。
- 不碰装好的 S2Arm 和它的游戏库：文件都在自己的输出目录（缺省 `~/S2Arm-demo`，可用 `S2A_DEMO_OUT` 换），偏好设置用自己的标识 `org.s2arm.dev.launcher-demo`。不用了就把这个目录删掉。
- 唯一的例外是手柄面板：自动连接开关和玩家顺序跟装好的 S2Arm 共用一份偏好，在这里改了那边也会变。
- 账号、密码、验证码会自动带入假的，不要输入真的。

## 开窗口

在仓库根目录跑，编好就打开：

```sh
bash launchers/macos/demo/run.sh
```

直接到某个画面，指定语言和窗口大小：

```sh
bash launchers/macos/demo/run.sh --scene save-lost --lang fr --size 1200x720
```

| 参数 | 值 |
| --- | --- |
| `--scene` | 场景编号，`bash launchers/macos/demo/run.sh list` 列出全部 |
| `--lang` | `zh`、`zh-Hant`、`en`、`ja`、`fr`、`es` |
| `--size` | 宽x高，例如 `800x450` |

左边的控制台可以换场景、语言、窗口大小和进度快慢，接上或拔掉假设备，模拟手柄。标「停住」的场景停在半路，按「继续跑」（⌘R）往下走。App 开着时不能重编，先结束它。

## 自动走一遍

```sh
bash launchers/macos/demo/run.sh flows
```

| 模式 | 做什么 | 什么时候跑 |
| --- | --- | --- |
| `flows` | 按画面上真的按钮走完每条流程，并检查做完的结果 | 改了流程 |
| `tour` | 每个场景开一次并截图，能滚动的一段一段截到底 | 改了版面或共用组件 |
| `walk` | 用手柄方向键走遍每个控件，列出走不到的 | 改了按钮、列表或焦点 |
| `all` | 三种都跑 | 发 PR 前 |

后面可以接编号只跑几个，也可以加 `--lang` 和 `--size`（最长的文字通常在法文、西班牙文）：

```sh
bash launchers/macos/demo/run.sh tour save batch settings --lang fr --size 800x680
```

跑的时候会跳出很多窗口，别点它们；`choice-hover` 会移动鼠标。结果在 `<输出目录>/test.noindex/<时间>/`：`flows.txt` 等一行一个，`OK` 是过、`!!` 是没过，最后一栏写停在哪；截图在同名的文件夹里。有没过的，指令以非 0 退出。

## 加场景和流程

程序在 `Sources/S2ArmDemo/`：

- **场景**：在 `Scenarios.swift` 加一个 `Scenario`。`data` 改开场的假数据，`go` 走到那个画面。

  ```swift
  Scenario(id: "install-locked", title: "iPhone 锁定，iPad 装好", data: ready) { s in
      try await devices(s, fail: ["install@D1": "device_locked"])
  }
  ```

- **流程**：在 `Flows.swift` 加一个 `Flow`。`press("按钮编号")` 按按钮，`until("说明") { 条件 }` 等，`expect("说明", 条件)` 检查。按钮编号就是界面程序里的 `controllerID`。
- **让作业失败**：`scene.fail["作业名"] = "错误码"`，只写错误码，画面上的句子从 `pack/jobs` 和共用错误表取。`install@D1` 只让第一台失败。
- **停在半路**：先 `s.hold(0.4)` 再开始作业，之后 `s.resume()`。
- **假数据和假后端**：`DemoData.swift`。界面用到新的作业时，在 `DemoRunner` 补上它回什么；没补的一律回成功、没有内容。

它用 `@testable import` 直接用界面内部的类型，所以界面改名后这里可能编不过，照编译报错改就好。

## 测不到的

真的安装、连接、签名和传文件的速度，真手柄，游戏画面。截图里也看不到毛玻璃的模糊，要看就开窗口。
