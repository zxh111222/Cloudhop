# 客户端和本机服务

[协议定义](../protocol/skydive-protocol.v1.json)给出 JSON Schema，字段方向、媒体帧和既有能力见[协议参考](../protocol/README.md)。一条连接对应一次会话。以下示例只列出事件名和关键字段。

## 键入快捷指令

1. 建立连接后，客户端用 `session.create` 声明支持的能力，包括 `instant.only` 和 `planner.usage`。身份验证和共享同意先于正常画面传送。
2. 服务端确认 `session.created.instant_only` 后，客户端才可将键入的 `input.text.append` 附加 `instant_only: true`。未得到肯定响应时客户端停止提交，不能移除限制重发。
3. 只接受匹配的快捷指令。未匹配时返回 `error.code = instant_required`，不创建任务，不启动例程，不调用规划模型。键入和确认过的听写可以使用这个标志。直接提交的音频和未经预览的设备端转写还需协商 `voice.turns`。历史重放和例程专用标志不能与这个限制混用。
4. 命中后仍经过当前模式、安全判断和确认流程。客户端按 `computer.commands` 指示执行或预演，用 `computer.command.results` 回复。执行端保留对错误目标、越界和禁止动作的拒绝权。
5. `task.updated` 的可选 `planner_usage` 含 `route`、`turns` 与可选的 `input_tokens`、`output_tokens`。只统计已获取的规划用量，缺字段表示未知。客户端按会话和任务 ID 合并消息，同一任务的完成状态与用量可以先后到达。

## 自定义名称与听写预览

客户端可在 `session.create` 传 `assistant_name`。服务只把它当作称呼，长度最多 24 个 Unicode 码点，校验后再插入当前会话提示。共享模板不缓存名字。未命名的客户端继续使用原协议。

1. 启用预览时声明 `voice.review` 能力，等候 `session.created.voice_review = true`。Mac 在本机 VoiceStudio 模式还要求自启服务的身份验证、`voice_local` 为真、端口和 `stt` 一致。缺少确认时不传录音。
2. 普通按住说话仍以 `input.audio.end` 结束。转写为空时报告错误，命中停止词就停止。其余只回传 `live.transcript`，带 `role=user`、`final=true` 和 `review=true`。客户端只把它显示为待编辑的预览。此时不启动任务，之前的指针坐标作废。
3. 用户确认后发 `input.text.append`，包含 `spoken=true` 和 `reviewed=true`。已协商仅快捷时还可携带 `instant_only=true`。取消、断线和切换服务均不自动重发。`reply_to_voice=true` 在服务端按任务来源随回复下发，用于区分语音和文字提问。
4. `live.transcript` 也承载已配对会话的普通听写结果。客户端根据当前会话类型、`role`、`final` 和 `review` 区分状态，避免将用户说的话当成回答朗读。VoiceStudio 只合成完成的回答，端点发现与模型检查不使用规划模型的凭据。

## 连续对话

Mac 客户端先证明它是本机服务的启动方，声明 `voice.turns` 并等待 `session.created.voice_turns = true`。开启连续对话还需要使用者主动点击开始，且不改变预演或接管等模式。Gemini Live 和 OpenAI Realtime 走各自的双工连接。

1. 麦克风流为 24 kHz 单声道 PCM16。客户端根据环境噪声调整阈值，保留最近 500 毫秒，约 100 毫秒发声后进入收音，静音约 680 毫秒结束整句。过短或静音不提交，达到 30 秒整段丢弃。
2. 每句沿用音频帧和 `input.audio.end`，可按协商结果带 `instant_only`。服务在 `live.transcript` 返回 `role=user` 和 `final=true`。需要预览时按上节等待确认。识别出完整停止词时停止任务并附 `stopped=true`，不会把它当作新请求。
3. 朗读期间暂停收音，播放结束才听下一句。取消、超时和断线都让本轮失效，迟到的音频不得投递给新的会话。连按两次 Esc 可立即中断，无需等待听写。

## 点击定位

- 已配对的 `pointer.exact` 客户端可在 `input.audio.end` 中带 `pointer` 和 `pointer_id`。指针取自松键时的本机位置。服务只给符合条件的即时点击、双击或滚动返回这个标识。客户端一次性消费，不会把帧中的近似坐标再次换算为落点。听写预览、停止或几何信息改变后不再使用原位置。
- 协商 `click.aim` 和 `ax.query` 的配对客户端支持规划中的命名单击。模型可返回 `click X Y "按钮原文"`，或由明确的单一点击指令给出名称。服务在安全判定前以 `ax.query.aim` 发送 `frame_seq`、`x`、`y` 和 `label`。`ax.result.aim_status` 为 `matched` 且只有一个有效候选时，才使用复核过的落点。重名、标签不符、无法查询或画面过期时分别回报 `ambiguous`、`mismatch`、`unavailable`、`stale`。
- 原生端搜索半径最多 54 个屏幕点，服务端另设 112 帧像素的上限。执行前再用一次性 `aim_id` 核对画面、坐标、进程、窗口、控件可用性、角色、标题和边界。无标签的画布或图标没有自动吸附。

## 按住说话时的降级

正常转写不可用时，服务可尝试已下载的本机模型。仍未得到结果时，可恢复的错误会设置 `speech_fallback`。Mac 客户端可用保留的本次音频调用 Apple 设备端识别，并在得到识别结果后用 `spoken: true` 传回文本，沿用语音停止与安全逻辑。如果音频静默，或已经识别但任务启动失败，就不应重复提交。用户取消后丢弃迟到结果。设备端转写本身和后续任务的规划请求是独立的。

## 兼容性

新字段均为可选。Rust 严格解码器识别扩展字段，仍拒绝未定义字段。预览客户端不声明 Mac 专用能力，无法验证原生定位时拒绝相应请求。旧客户端无需请求规划统计。移除敏感信息之后才可将抓取的消息附到问题报告。截图和二进制语音帧不属于可默认公开的诊断数据。
