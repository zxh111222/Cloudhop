<p align="center"><img src="docs/images/icon.png" width="88" alt="冰蓝色双翼"></p>
<h1 align="center">Cloudhop · 云跃</h1>
<p align="center">用中文告诉 Mac 下一步做什么。需要时，打开「边聊」随时追问。</p>
<p align="center"><img src="docs/images/panel.png" width="456" alt="冰白悬浮栏，带麦克风、边聊和当前操作模式"></p>
<p align="center"><a href="docs/VERIFICATION.md">验收记录</a> · <a href="docs/COMPARISON.md">三款产品对照</a> · <a href="docs/EDITORS.md">剪映和 Blender</a> · <a href="docs/VOICE.md">本人声音</a> · <a href="docs/PERFORMANCE.md">速度和 token</a></p>

**Cloudhop 0.4.1** 是个人版 Skydive 的后续版本，基于 [Freefall](https://github.com/walidboulanouar/freefall/tree/9c4912dd4ae3ff9a6736c58af90fafb826fee931) 独立维护，采用 [MIT 许可](LICENSE)。保留原有命令行、设置与历史路径。与 OpenAI 官方产品无隶属关系。

## 在 Mac 上开始

个人独立版需要 Apple 芯片、macOS 14 或更高版本、Apple Command Line Tools 和 Python 3.11 以上版本。构建脚本优先选用项目内的 `.venv/bin/python`，也可以先用 `uv venv --python 3.13 .venv` 准备解释器。首次构建需要下载依赖。公开仓库提供源码，本机版内置 Python，在独立钥匙串中创建并复用自己的代码签名。升级时保留该身份，以免系统重新请求授权。

```sh
git clone https://github.com/zxh111222/Cloudhop.git
cd Cloudhop
make app-personal
open app/build/Cloudhop.app
```

1. 在菜单栏点双翼图标，首次引导里试 **预演「向下滚动」**。演示使用空白测试画面，无需模型密钥。
2. 在 **… → 设置 → 模型** 选择服务。可用已登录的 Codex CLI 连接 ChatGPT，也支持 OpenAI API、DeepSeek、Anthropic、Gemini、OpenRouter、兼容端点、Ollama、LM Studio 和 vLLM。模型需要具备所选任务所需的能力。演示模型仅预演。
3. 在 **… → 检查权限** 确认当前副本的录屏和辅助功能。需要语音时再允许麦克风。默认共享整屏，处理私人内容前可在「隐私」改成单应用。详见[权限修复说明](docs/PERMISSIONS.md)。
4. 选好操作模式，试试「打开备忘录」或「下一个标签页」。复杂任务可以说「在当前窗口找到导出设置，核对分辨率，先别导出」。先核对共享范围和服务商，保留对重要操作的确认。

**紧急停止可在一秒内按两次 Esc。** 单按 Esc 可以打断朗读。停止不能撤销已经执行的操作。

| 模式 | 适用场景 | 实际行为 |
| --- | --- | --- |
| 预演 | 先看计划 | 不发键鼠事件。普通预演仍可能采集屏幕并调用模型 |
| 后台 | 想继续用鼠标 | 定向操作目标应用。部分应用只接受前台输入 |
| 接管 | 希望云跃看屏、点击、输入，接着核对结果 | 首次需明确允许。使用真实键鼠可中断任务，切换项目也可能中止快捷操作 |
| 指引 | 想自己操作 | 指出位置或解释步骤，不会代为点击 |

## 试一轮看屏操作

下载或在本地用浏览器打开[三轮控制练习](examples/control.html)。在云跃里选「接管」，关闭「仅快捷指令」，选择支持看图的模型。可以说「只操作练习区。每轮看清当前目标，点击同名按钮，直到显示练习完成就停。」每次点对后，页面重新排列下一轮按钮。可以直接检查是否完成三轮、是否点到相邻目标。

如果你已经知道顺序，先把练习页重置到第一轮，再输入 **依次点击「云雀」、「飞鱼」、「雪兔」**。在配对的 Mac「接管」模式下，云跃可以按这类完整的指令逐个查找 2 至 6 个带引号的按钮名，跳过规划模型。每一步仍要经过安全检查，必要时可能使用在线服务。当前普通窗口必须能通过辅助功能提供唯一、可见且可用的同名按钮。浏览器或自绘界面未提供目标时会停下。

<p align="center"><img src="docs/images/click-feedback.png" width="465" alt="示例中的冰蓝轨迹和圆环指向第三个按钮飞鱼"></p>

[点击回放与耗时](examples/click-review.html)记录了独立窗口的三次真实点击、DeepSeek Flash 的四轮看图请求和浏览器内的离线练习。下载后用浏览器打开，可按原速或慢放检查落点。

**怎样看进度**　打开「设置 → 常规 → 显示悬浮助手」。上图用模拟数据演示点击反馈。线条连接实测起点和落点，圆环标出已经发出鼠标事件的位置。面板分开显示移动和点击。核对任务是否完成，还要看目标应用的变化。连续看屏时，如果一次点击后没有观察到画面变化，云跃会停下，方便你核对当前步骤。

练习页无外部请求，不记录个人信息。使用云模型时，云跃仍会按设置把屏幕或指定窗口发给服务商。建议先关闭无关页面，确认共享范围。

## 操作当前项目

从编辑器唤出云跃，展开面板会显示对应示例。点示例只填入草稿，回车才提交。完整命中的短句跳过规划模型，其余任务按普通看屏流程处理。开启「仅快捷指令」后，未匹配会停止。

<p align="center"><img src="docs/images/jianying.png" width="395" alt="剪映逐帧和分割示例"> <img src="docs/images/blender.png" width="395" alt="Blender 视图和编辑示例"></p>

- **Blender**　先把鼠标放在目标 3D 视图内，再用说话键发出「顶视图」「聚焦选中物体」「切换编辑模式」或「给选中物体添加二级细分」。默认立方体已通过真实窗口测试。
- **剪映专业版**　先选中片段，把焦点放回时间线。「前进三帧」「上一帧」与「分割选中片段」按默认键位发送。分割按 ⌘B 处理。自定义时间线已通过按键和切点检查，剪映本体的草稿分割仍待实测。
- **减小点偏**　说出完整可见按钮名，例如「点击『保存』按钮」。云跃对可识别的命名按钮核对标签、中心和所在窗口。发现歧义时停下。自绘图标无法保证精确命中，可在「常规」打开精细画面。

[查看项目指令、焦点条件和测试边界](docs/EDITORS.md)

## 按需问答和语音

<p align="center"><img src="docs/images/conversation.png" width="410" alt="语音中的连续对话与打断选项"> <img src="docs/images/handsfree.png" width="410" alt="连续对话的本轮转写与朗读"></p>

- **边聊**　打开后，任务中可以问「现在到哪一步了」。插话只回答问题，避免另起动作。关闭后仍能控制电脑。回答和朗读可以分开设置。
- **按次说话**　点麦克风，再点一次提交。也可以按住说话键后松开。与输入法冲突时到「设置 → 快捷键」修改。
- **连续对话**　点「语音 → 连续对话 · 看屏 → 开始」。停顿后逐句提交。想自由提问时，打开边聊并关闭「仅快捷指令」。点「结束会话」关麦。Gemini Live 和 OpenAI Realtime 使用独立的实时服务、权限与额度。
- **定制声音**　在「常规」设助手名字。在「声音」选择点按朗读、仅语音提问或全部朗读。可用 Mac 系统声音，也可以在 [VoiceStudio](https://github.com/debpalash/VoiceStudio) 配置本人音色，再在云跃选中相同引擎和档案。[配置与排错](docs/VOICE.md)
- **外观**　展开面板或打开「设置 → 常规」调节 0% 到 45% 透明度。默认冰白，可选深色或跟随系统。以上图片均使用示例数据。

## 速度、用量和隐私

Mac 端用 Swift 和 C 处理捕获、采样与输入，Python 负责规划和服务接入。精简上下文默认开启，碰到复杂界面可在「常规」恢复完整上下文。历史记录显示每次任务的规划轮数和服务商上报的 token。没有上报的用量标为未知。

在同一台 Mac 与 [Freefall 0.3.1](https://github.com/walidboulanouar/freefall/tree/88520b21c6afdb85ad616d3486ca6cf988a40eeb) 配对测量，五组首轮文字输入减少 **44.3% 至 59.8%**，三组内存帧采样和差异判断达到原速度的 **3.46 至 3.57 倍**。这些是局部基准，端到端完成时间还受网络、模型及目标应用影响。听写、朗读、截图和安全判断另计。[复测方法](docs/PERFORMANCE.md)

使用云端模型可能发送画面、应用文字或语音。请先查看面板披露的接收方。密码遮罩和自动安全判断均可能遗漏敏感内容。请勿让应用在无人监督时处理高风险操作。[隐私与安全](SECURITY.md)

## 开发与验证

```sh
make brain-only
.venv/bin/skydive preview '向下翻两页'
.venv/bin/skydive preview '刷新页面' --app Safari --json
make test-pixels
```

`preview` 仅做离线规则匹配。命中返回 `instant`，需要模型或更多上下文时返回 `planner`。编辑器快捷键限已配对的 Mac 窗口会话。执行 `make help` 可查看构建和测试命令。个人版与普通临时签名包使用不同身份。本机版未经过 Apple 公证，请从可信源码自行构建。Windows 和 Linux 客户端保留在源码中，处于预览阶段。

[逐项功能对照](docs/PARITY.md) · [命令行和模型](docs/CLI.md) · [通信协议](protocol/README.md) · [参与开发](CONTRIBUTING.md) · [跨平台客户端](clients/README.md) · [上游数据](BENCHMARKS.md) · [来源与修改](NOTICE)
