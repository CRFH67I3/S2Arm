# Mac 启动器界面规范

首页的深色画布、Manrope 字体和暖白色操作是整套界面的基准。工具窗口使用系统毛玻璃，卡片只增加轻微的明暗分层，保留首页背景的颜色与层次。

## 唯一入口

`Sources/NXLauncher/LauncherTheme.swift` 管理间距、字号、颜色、圆角、窗口尺寸与通用组件。`LauncherStyles.swift`、`LauncherCard.swift` 和 `LauncherDropdown.swift` 消费同一套 token。页面不再自行选择胶囊或矩形下拉框，也不在共享控件外叠加另一套宽度。

| 用途 | 规范 |
|---|---|
| 设置窗口 | 首选 820 × 700 pt，按当前屏幕可用空间收缩 |
| 表单 / 简短确认 | 首选 680 / 560 pt 宽，高度按内容或页面用途确定 |
| 页面左右边距 | 32 pt |
| 分组间距 | 24 pt |
| 普通控件高度 | 36 pt |
| 设置行的操作 | 下拉框 220 pt；按钮跟着文字宽，右边缘对齐 |
| 摇杆组合操作列 | 40 pt 说明、40 pt 开关、124 pt 下拉框，间距共 16 pt |
| 整页底栏操作 | 出包、批量出包、作业、游玩页的主次按钮均为 40 pt 高的胶囊，用按钮样式的 `prominent` 尺寸，间隔 8；按钮都带图标；底栏边距用 `launcherPageFooter()` |

### 主题系统

界面代码只写名字，不写数字；`LauncherStyleTests` 会扫源码，直接写字号、颜色、圆角、图标大小或档位外的间距都会报出是哪一行。需要新的值时，先看能不能归到已有的一档，真归不进再改主题。

| 类别 | 名字与值 |
|---|---|
| 大字 `TypeStyle` | `display` 44、`hero` 36，bold；`heroField` 36 是系统字体，只给就地改名的输入框 |
| 标题 | `page` 28、`title` 22、`panelTitle` 18、`card` 16，bold；`section` 14 semibold |
| 正文 | `lead` 16、`body` 14、`detail` 13、`caption` 12；13 和 12 另有 `…Strong`（semibold），小字只有这两种粗细 |
| 控件与标记 | `buttonLarge` 16、`button` 13、`buttonSmall` 12、`badge` 11、`tag` 9（只给 BETA，用 `LauncherBadge.beta()`），semibold；`micro` 11 |
| 等宽 | `code` 22（要抄写的代码）、`log` 12 |
| 文字深浅 `Colors` | `text` 94%、`secondary` 72%、`tertiary` 50%、`disabled` 32%；亮色底上用 `onAccent` |
| 填充 | `card` 4.5%（并排的选项）、`control` 6.5%、`hover` 11%、`active` 16%（按下和选中） |
| 线 | `divider` 6%（行与行之间）、`border` 10%（标题下、控件外框）、`borderStrong` 20%（叠在图上） |
| 指到和焦点 | `focus` 92% 白：鼠标指到、手柄焦点、正在输入的框都用它；鼠标指到用 `launcherHoverEdge()`，渐层透明的亮边淡入淡出，按钮、图标钮、下拉的亮边 5 秒绕一圈，整行的不转；手柄和键盘焦点用 `LauncherFocusRing`：奶油色整圈（最暗处 42%），亮光同样 5 秒绕一圈，亮的那段往外有很淡的月牙形光晕（正中最宽、两边收窄，不占版面，不照进控件里），鼠标指到的没有光晕；亮的是能点的控件，整行就是按钮（展开、勾选）时才整行亮；能点的控件换手指游标（`controllerButtonStyle` / `controllerControl` 自带，其余用 `launcherHandCursor()`）；置灰的控件换「禁止」游标；不出现 macOS 自带的蓝色焦点框，键盘焦点画同一个框；选中靠勾选框 / 圆点，并排的选项块再加 `active` 底色，不靠框 |
| 强调 `LauncherPalette` | `cream` 只给主按钮、打开的开关、选中的勾和进度（`Colors.progress`）；主按钮不能点时退成中性灰；行首图标用 `secondary`；列表行选中只看勾选框，不垫底色（底色会比分隔线宽，看起来没对齐） |
| 带颜色的按钮 | 停止、删除用 `danger`；滑过的流光、焦点框、按下的底色、平常的边都跟按钮自己的颜色（`tintHover`、`tintActive`、`tintBorder`），不混用白光和奶油框 |
| 状态 | `ready` 做好了、`warning` 要用户处理的事、`danger` 出错；正在进行用进度色，不用琥珀；不用系统的橙黄绿红 |
| 金色 | `gold`、`goldLight`、`goldDeep`、`goldSheen`，只给 S 级优化 |
| 间距 `Space` | 4、8、12、16、20、24、32、48；6 只用在图标和它的文字之间 |
| 圆角 `Radius` | `small` 6、`control` 10、`card` 14、`large` 20；胶囊用 `Capsule(style: .circular)` |
| 图标 `IconSize` | 一律用线条图标，实心只留给有含义的地方：已收藏的心、手柄按键照实物、输入框的清除钮；结果标记是线条圆圈（`StatusSeal` / `SuccessSeal`），不垫底色；13 以下的小字旁边不用带圆框的图标（`checkmark.circle` 等），用 `checkmark` / `xmark` / `exclamationmark.triangle` / `minus`；`tiny` 10、`small` 12、`button` 14、`row` 18、`status` 22、`large` 32（空状态，全站最大） |
| 阴影 | `launcherFloatingShadow()` 给浮层，`launcherArtShadow()` 给封面和压在背景图上的内容；页面里的内容不加阴影 |

游戏封面、手柄示意图、品牌徽标和首页的主操作保留各自的内容比例，不套用普通设置控件的尺寸。 封面边框：没选中 1 pt 14% 白（指到 45%），选中 1 pt 淡奶油色，手柄或键盘焦点停在上面时 3 pt 的 `LauncherFocusRing`（`Focus.cardWidth`）。

### 导航流光与焦点框原型（唯一入口）

业务页不手工拼装 `PadRingBox`、`LauncherFocusRing`、`launcherHoverEdge` 或 `.controllerButtonStyle(.launcherSteady).controllerRingRadius(...)`，全部按交互原型选用 `Sources/NXLauncher/LauncherFocusPrimitives.swift` 里的共用入口（`LauncherStyleTests.testFocusRingsUseSharedPrimitives` 扫描源码把关）：

| 原型 | 共用入口 | 圆角 / 外扩 / 颜色 | 说明 |
|---|---|---|---|
| 标准 / 奶油 / 危险按钮 | `LauncherPrimaryButtonStyle` / `Secondary` / `Tint` | 控件圆角或胶囊；奶油底外扩 `creamOutset` (3)；带色按钮跟自身 `tint` | 悬停亮边旋转，手柄焦点带月牙光晕 |
| 整列可点 / 展开列 | `.controllerButtonStyle(.launcherRow)` | `Focus.rowRadius` (8) / outset 0 | 稳定按压不闪暗，配合 `launcherRow(interactive: true)` 或 `launcherExpandRow()` |
| 并排选项卡（Tile） | `.controllerButtonStyle(.launcherTile)` | `Radius.card` (14) / outset 0 | 配合 `launcherTile(selected:)` |
| 整列可点 + 右侧动作区 | `LauncherActionRow` | `Focus.rowRadius` (8) + 自动 `launcherRowRingBox` | 自动量右侧按钮宽，悬停底和焦点框都包住整列（含右侧按钮） |
| 清单列 + 行尾 24×24 图标钮 | `LauncherRowBox` + `LauncherRowIconStyle` | 列 `rowRadius` (8)；图标钮 `Radius.small` (6)、outset 2、支持 `tint` | 图标钮内置手柄焦点监听，不再手写 `LauncherFocusWatch`；危险钮传 `LauncherPalette.danger` |
| 顶栏 / 标题胶囊文字钮 | `.controllerButtonStyle(.launcherPillText)` | 胶囊（高 26 / 2） / outset 0 | 平时纯文字，悬停或手柄焦点自动亮出胶囊底 |
| 分页标签（含首页分组） | `LauncherTabs`（窄窗传 `compact: true`） | `Focus.plainRadius` (8)，框只圈字、收在下划线上面 | 全站禁止手写 `LauncherTabUnderline`，悬停底和焦点框共用同一块圆角底 |
| 圆形小图标钮（ⓘ / ? / 清除） | `.controllerButtonStyle(.launcherInfoGlyph)` / `.launcherGlyph` | 正圆 `.infinity`；信息钮 outset `-2`，一般圆钮 `0` | 框收紧在图标外圈，不贴旁字 |
| 会缩放／展开收合的容器（封面卡、可展开搜索胶囊） | 在动画容器自身的 `.clipShape` 之外自绘 `LauncherFocusRing`（`LauncherPadNavigation.draw` 跳过外层浮框） | 与容器同圆角 | 焦点框随容器动画同步变形，避免外层浮框卡在旧位置、动画结束后再瞬移 |

## 布局与交互

- 页头、滚动内容、底部操作栏分层；标题和操作栏固定，只有中间内容滚动。页头用 `launcherSheetHeader()`、滚动内容用 `LauncherSheetScroll`、不滚的内容用 `launcherSheetBody()`、底栏用 `LauncherSheetFooter`，不各写各的边距：上下各一条细线、和弹窗同底色；滚动一律用 `LauncherScroll`：哪一边还有内容，那一边淡出 40 pt，到头恢复完整，不把字和按钮从中间切断；主按钮在底栏最右；标题下最多一句说明，其余放底栏左侧（`LauncherSheetNote`）或内容里；弹窗内切换页面一律用 `LauncherTabs`（图标 + 文字，下面一条线，和首页分类同一个样子），放在页头里；`LauncherSegmented` 只用在设置行里选一个值
- 弹窗和页面的说明、版本、路径都在标题下面自成一行，放不下就折行，不截断（页面用 `LauncherHeadingLine`）；会不停换字的阶段名固定一行，下面不跟着跳
- 一组内容 = `LauncherSection` / `CardGroup`：组标签（`launcherLabel()`，12 半粗、淡灰，比行名小且淡）、一条细线、平铺的行，不画外框。行用 `launcherRow()`，外面套 `launcherList()`，文字和标题左边对齐，指到时的亮框往两侧伸出去；标题线下的第一行不再画线，不叠出两条；无状态图标时不保留空列
- 并排的选项（安装方式、出包平台）用 `launcherTile()`；要用户处理的话用 `launcherNotice()`，左边一道色条，不画框
- 进度一律是直条 `LauncherProgressBar`，放在它说明的那行字下面，和同一栏内容同宽，整页时最宽 `Metrics.pageWidth`；不画圆环。只有「在忙、没有进度」的小图标可以转圈
- 正在进行的文字用 `launcherProcessing()`：平常的文字颜色，一道亮光慢慢扫过；不用琥珀色或其他颜色。排队、做完、出错都不用
- 会换行的说明用 `launcherWrap()`，各行差不多长，最后一行不剩一两个字
- 弹窗的整体状态和警告放在底栏左侧，不在内容里另放横幅；单独一项的状态跟在那一项旁边
- 几组设置排在一起用 `LauncherGroups`：组名在左栏，横线只画在组与组之间；右栏不到 520 时改成组名在上
- 诊断码、Team ID 这类从别处复制来的代码，输入框用 `LauncherPasteField`，粘贴图标放在框里靠右，没有底色和边框；账号、密码和自己打字的输入框不放
- 浮动提示在右上，和搜索那排右缘对齐，浮在内容上面；出现和消失时下面什么都不动
- 说明区允许换行，路径单行从中间省略，完整路径与选项可通过悬停或辅助功能读取
- 普通按钮和主要按钮共用高度、圆角、字号及图标间距，通过颜色表达主次
- 下拉列表由当前窗口持有，选择后关闭，不能出现在后面的主窗口
- 开关保留标准辅助功能语义；滑块支持鼠标、键盘、手柄和系统辅助功能调整
- 键位录入与清除是两个独立按钮，清除后只移除当前按键的绑定
- 首页搜索在控制栏内以 0.24 秒动画展开和收起，遵循减少动态效果设置；收起保留查询，清除后继续输入，Escape 或手柄 B 收起
- 首页窄于 1000 pt 时分组使用 40 pt 图标按钮并保留悬停与辅助功能名称，避免展开搜索后文字换行
- 首页按全部、已就绪、最近和收藏顺序切换游戏列表，已就绪只展示可在 Mac 直接启动的游戏
- 搜索框提供清除入口与可读的占位文字，输入框显示焦点边框
- 首次签名引导按步骤排版，Team ID 单独成区；填过 Team ID 后仍可收起引导
- 签名子区只缩进左侧，身份选择框和引导卡片的右边缘与父选项对齐
- 打开引导项目失败时在该操作旁显示原因，避免把错误写进其他窗口
- 确认页和升级列表使用有最小可见高度的滚动阅读区，短内容按实际高度排版，长内容不挤走操作按钮
- 手柄焦点按窗口和下拉菜单隔离；方向导航先将下一项完整滚入视口，再绘制焦点框，滚动或缩放后按实际裁剪边界更新
- 方向键要走得到页面上每一个能用的控件，也走得开：ⓘ 弹出的说明浮窗不接管手柄；输入框用 `LauncherTextFieldStyle`（自己登记，按 A 打开屏幕键盘）；从别处回到首页卡片那一排，落在选着的那张
- 指到或选中会出现框的控件，四周要留够位置：框不压到、不紧贴旁边的字、图标和控件。没有自己边框的控件，框往外让开左右 8、上下 5，离下一行至少 `Space.small`。框的圆角跟控件外形一致，胶囊配胶囊（正圆弧 `.circular`）。带勾选框的整行，框只圈勾选框（`controllerRingOnCheckmark`）。系统提示框没有选中框：每颗按钮固定标着手柄上对应的键（确认 A、取消 B，其余 X、Y），按哪个键就是哪颗。`LauncherGalleryTests.crowdedRings` 逐页看画面检查
- 焦点框贴着控件自己的外形：圆的配圆框，整行和方块配同一圆角；ⓘ 和标题的间距用 `Space.info`，图标和小标题的字一样高
- 逻辑 A 操作当前焦点；弹窗底栏显示主玩家映射后的实体 A / B / X / Y 图标，Menu / Options 保留直接提交的别名，禁用按钮不响应快捷键
- 按键图标跟随玩家分配中的主手柄；未设置时 PS / Xbox 下方确认、右侧返回，四键修改收在手柄弹窗的浮层（玩家行最右边的四键方钮打开，键盘不显示，同齿轮选单画在面板里、不改面板高度；开着时手柄方向键只在浮层里移动，改了立刻生效，B、Esc 或点外面关闭并回到方钮）：上方「四键布局」选单列默认 / Switch 布局（任天堂手柄为 Xbox 布局）/ 自定义，四键不等于前两种时自动显示自定义；所有非 Switch Pro / Joy-Con 手柄共用一份设置，Switch Pro / Joy-Con / Switch 2 手柄共用另一份独立设置；点击玩家行只改变实体键帽外观，两侧键帽和下拉选项按实物颜色、轮廓与反光绘制；屏幕键盘逻辑 B 放弃输入，右扳机键（RT / R2 / ZR）提交，返回后恢复原控件焦点
- 统一四键配置原子写入 `pad-order.face.json`，schema 2 的 `mapping` 保存一份排列，schema 1 按 PS、Xbox、其他顺序迁入首份已保存配置；启动器操作、提示和 Mac 游戏所有玩家共用此排列，游戏在输入边界只映射一次，其他按键与键鼠配置保留
- 游戏内长按 L3 + R3 一秒切换四键半透明对照，显示实际主手柄的 PS / Xbox / Switch 键帽及当前映射；失焦或断开时收起，浮窗不接管鼠标
- 手柄提示仅在系统手柄或 Switch 专用通道已连接时显示，断开后隐藏且不保留图标占位；一个按钮只显示一个主快捷键图标，返回别名仍可使用
- 确认键操作当前焦点组件，右扳机（PS R2 / Xbox RT / Switch ZR）执行确认、完成、保存、准备和启动；可登记的原生确认框遵循同一规则，Menu 不再提交。多任务页面的行内启动动作需先聚焦，再按右扳机；下拉层、子窗口及禁用动作不穿透父页。系统文件选择器沿用 macOS 的操作方式
- 手柄设置选中 X / Y / A / B 时隐藏手柄绑定下拉框；四键由顶栏手柄弹窗统一管理，所有玩家共用。其他按键的绑定列表对所有玩家排除实体四键，键盘与鼠标仍按玩家分别设置
- 出包页不放左上角返回按钮，右下角并列取消与开始出包；取消对应逻辑 B，开始出包聚焦后按逻辑 A，也可按 Menu / Options 直接提交
- 出包页上方内容最多 1120 pt 宽并靠左，与底栏共用 48 pt 左边距；窄窗口按可用宽度收缩，整页底栏上下留 12 pt；出包结束后，磁盘空间和日志跟结果标题的文字同一条左缘；弹窗底栏共用 32 pt 横向、16 pt 纵向内边距

### 弹窗、任务和设备

- 主按钮和次要按钮都带图标，取消、关闭、停止也一样：取消 / 关闭 `xmark`，停止 `stop.fill`，重试 `arrow.clockwise`，确认 `checkmark`；移除设备用 `minus.circle`，删除才用 `trash`。次要按钮一律白字，停止和删除是红字
- 同一个流程只用一个弹窗，换步骤只换内容，用 `minHeight` 或固定高度，出现错误行时底栏也不上下跳
- 跑得久的工作进任务整页，弹窗按开始就关；确认和几秒做完的事才用弹窗
- 停止、取消都先确认一次；停下会弄坏东西的步骤不放按钮，写明不能停止。进行中不放关闭按钮，Esc 和手柄 B 等于按停止。倒数结束不替玩家动作
- 有真的进度才写百分比和剩余时间；拿不到就用来回流动的进度条
- 失败原因用红字；未连接、等待解锁、等待重新连接用黄字，任务因此失败才转红
- 小字只留一句，六种语言都要一行放得下；做法和保存规则收进 ⓘ，最多三行。状态、错误原因和下一步直接写出来，不收进 ⓘ
- 会换掉、删掉东西的，先写后果：换掉什么、有没有先备份、怎么找回。还没做到的保护不写
- 没连接的设备只停用做不了的按钮，旁边写怎么连

### 选项和步骤

- 步骤全站只有一种样子（`LauncherStep`）：编号圆圈加细线，做完把编号换成绿勾；步骤里的子项目打勾在右边。欢迎页每步是标题加一句说明，按钮在右边、同一条右缘；三步都做完才出现「进入游戏库」（次要）和「一键出包」（主要）。右上角切换 Apple / Android，Android 不用另外装工具。苹果官方工具（`AppleTools`）收在第 1 步里，用细线分隔、不另套卡片：还缺就自动展开，准备好后自动收合，整列可点。装好 Xcode 和 Metal 就算这台 Mac 已准备好，只有 iPhone / iPad 才要的写在小字里。窗口矮时面板边框保持完整、内容在面板里滚（`LauncherFadingScroll`：贴边 20 完全看不到字、再 32 渐出，右边一条细滚动条），底栏固定；800×450 时标题区收成两行，一打开就看得到步骤。标题上面的图是一整张（`WelcomeDevices`）：手柄 → 手机、电脑，按键原样出现在屏幕里，宽 324（800×450 时 178）。一轮 8 秒，从左到右渐亮、不闪，流星的头亮到最后；外框的亮光和按钮选中时同色同速，5 秒一圈。「减弱动态效果」时停在全亮的一帧，窗口不在前面时暂停。引导页直接用它，照着做的说明用 `LauncherGuideSteps`，有先后的表单用 `LauncherFormStep`（标题比选项大一级，内容缩进）；不属于这个顺序的一组不编号，用细线隔开。
- 一个选项：名字在上，说明在下并和名字的字对齐，按钮在行尾；选项之间用 `Space.large`，选项里面用 `Space.xSmall`。
- 展开和收合用 `LauncherDisclosureArrow`：箭头固定在标题列最右，标题整列可点（详细记录例外：箭头紧跟在笔数右边），不另放「展开 / 收起」文字按钮。
- 转圈用 `LauncherSpinner`。窗口模式下左上角是系统的红绿灯，字标排在它后面；全屏时没有红绿灯，字标回到和内容同一条左缘。

## 材质

弹窗 `launcherSheet()` 的底是 `LauncherSheetGlass`：毛玻璃化开后面的主窗口，再压一层深色（`LauncherGlassTint.sheet`），亮色封面上小字也看得清；叠第二层时，下面那层再压暗（`covered`）。系统开了「降低透明度」时换成不透明的柔光底。

主窗口用 `LauncherWindowMaterial`：选中游戏的封面取色模糊成一层柔光，没有封面时是默认的深蓝柔光。底是不透明的，柔光最亮处有上限（`LauncherGlow`），封面再亮，上面的字也看得清。页面不另铺底色，也不在每行叠加模糊层；能点的控件（按钮、图标按钮、下拉、分段选择）的底用 `launcherGlass()`：毛玻璃加一层淡白；奶油色主按钮用 `launcherCreamGlass()`：86% 奶油色的毛玻璃，指到或手柄选中时一团淡柔光飘过一次（一指到就在左侧亮起，1.7 秒慢慢往右淡开，「减弱动态效果」时只亮一点点），平时不打光、不加渐层。没有封面的格子和首页的 S2Arm 卡用 `LauncherPalette.emptyArt`，跟这层柔光同色系，不用中性灰黑。

清晰的封面只给首页当背景；别的整页（出包、手机作业、结果）都用柔光，字不和画面打架。

浮在上面的一层（下拉、选单、ⓘ 说明、浮动提示、四键布局）用 `launcherFloatingSurface()`：和弹窗同一种毛玻璃，压的深色浅一点。后面没有自己窗口内容的（单独一个透明窗口）要另外垫不透明的底，`LauncherPalette.raised` 只做这种底色。

背景是柔光的整页（引导、总控台、出包、手机作业、结果）和没有封面的首页，一直有淡淡的流动光（`DriftingGlow`）：几道缓慢翻动的丝绸光加远近几层光尘，近的略失焦，亮度低于静止画面的标题。首页在抓封面时换成 `loading`：流得快一些，一道柔光每隔几秒斜着扫过，扫到的光尘跟着亮。开了「减少动态效果」就静止。

它由显卡直接画，有自己的线程，不占界面的主线程。盖着清晰封面、窗口不在前面或被挡住、有游戏在跑时都停住，不跟游戏抢显卡。边框流光、扫过的柔光、转圈、进度条反光、载入文字的亮光都用 `LauncherLoop`（一张图交给系统动画转或移，主线程不参与）。装饰的光会停（鼠标正指着的按钮边框例外：窗口不在前面也照走，只在有游戏在跑时停），「正在做」的（`decorative: false`）只降到一秒 4 格；不要直接用 `TimelineView(.animation)` 或 `repeatForever`。

## 动画

动画只做移动、缩放、淡入淡出，途中不重排内容，也不挡操作：点下去立刻换内容，动画在后面跟。放大缩小的卡片（`HomeCardSurface`）把内容照最终大小排一次，途中整张缩放；图、边框、焦点框、阴影、角标跟同一个数走，不各自带动画。会动的东西不用 `.shadow`，用事先画好的图。每一格都会走到的代码（手柄轮询、焦点框）不问系统、不扫整个窗口。

这与 Apple 对[窗口内容材质](https://developer.apple.com/design/human-interface-guidelines/materials)及[自定义玻璃控件](https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views)的分层建议一致。

## 文案

说明用一句简洁的话表达，末尾不加中文或英文句号。必要的步骤使用编号，不把长段说明、输入框与多个操作挤在同一行。共享说明修改 `../../shared/experience.v1.json` 或 `../../shared/game_settings.v1.json` 的实际来源；Mac 私有文案修改 `l10n/zh.json` 和 `l10n/en.json`。

作业层返回的说明在展示时去掉末尾句号，原始数据与日志保留原文。文件路径、版本和技术标识按原样显示。

## 验证

在仓库根目录运行：

```sh
swift test --disable-sandbox --package-path launchers/macos/frontend --filter SettingsLayoutTests
bash launchers/macos/test_controller.sh
bash launchers/macos/test.sh
python3 launchers/macos/prepare_build.py
build/venv/bin/python3 launchers/macos/build_app.py
bash tools/contrib_check.sh --base origin/main
```

`SettingsLayoutTests` 使用原创、无游戏资源的夹具，检查中英文页面尺寸、操作边界、下拉选择、键位清除与保存、滑块调整、签名引导和文案规则。首页搜索还检查输入框属于原窗口、展开不新增窗口、查询保留、清除后保持展开，以及四种宽度下控制栏不越界或换行；签名布局在两种宽度下核对父子右边缘。前端测试已接入 `launchers/macos/test.sh`，独立核对发现数与完成数。设置 `S2A_SETTINGS_SHOTS` 可输出真实 SwiftUI 窗口截图；截图不代替交互测试。新增页面或变体时一并检查禁用、加载、失败、长名称与滚动状态。
