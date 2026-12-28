# 家庭守护 FamilyGuard

## 项目功能与用处

家庭守护是一款基于 **HarmonyOS NEXT** 的 AI 智能家庭管家，采用「鸿蒙原生客户端 + Node.js 云后端」架构。家庭成员加入同一家庭后，App 每 10 秒采集位置、运动与电量并上报云端，系统自动完成**感知、理解与服务**：

- **感知**：成员实时位置、运动状态、电量、情境与轨迹；
- **理解**：矩形电子围栏、14 天习惯建模、异常偏离检测、停留段行为推断、AI 日程分析；
- **服务**：快递取件码与驿站自动识别、物品保质期与服药提醒、协同任务与家庭知识库、天气预警、十余类事件全自动播报与一键 SOS。

它解决的是传统位置共享「只能被动查坐标」的问题，把家庭守护升级为**主动提醒与主动服务**，尤其适用于老人、孩子独自外出时的安全保障与家庭日常事务协同。

> 公开仓库：https://gitee.com/romeo-and-juliet/familyguard

---

## 1. 界面截图

截图位于 `docs/screenshots/`，均来自 3.0 版在 HarmonyOS 模拟器上的实机运行效果：

| 序号 | 截图文件 | 界面与说明 |
|---|---|---|
| 图 1 | `01-home.jpeg` | 首页家庭驾驶舱：安全状态总览、AI 家庭洞察、四个快捷入口与悬浮 SOS |
| 图 2 | `02-family.jpeg` | 家人动态：Map Kit 真地图、成员位置标记、矩形电子围栏与安全看板 |
| 图 3 | `03-coop.jpeg` | 家庭协同：协同任务、拍药盒服药提醒与智能快递取件码 |
| 图 4 | `04-routine.jpeg` | 作息：当前情境、24 小时活动热力与四周活动趋势 |
| 图 5 | `05-items.jpeg` | 物品管理：扫码识别保质期、智能家居模拟设备与围栏联动 |

家庭频道的自动播报与 AI 小助手能力在首页 AI 家庭洞察与服务端推送中体现。

## 2. 云数据库的设计

云端数据采用「按家庭码分区的键值文档表」设计。服务端以 `statuses.json` 持久化 **39 张数据表**，逻辑上等价于云数据库集合；主键分为设备维度（`deviceId`）、家庭维度（家庭邀请码 `code`）与复合去重键（`code:日期` 等）。所有接口统一使用 `X-Auth-Token` 鉴权头，服务端校验字段与长度。

| 数据域 | 数据表 |
|---|---|
| 成员与状态 | `families`、`devices`、`memberNames`、`history`（每人 600 点轨迹）、`motion`、`steps`、`battery`、`cityOf`、`privacy` |
| 安全与围栏 | `fences`、`alerts`、`etaTrack`、`routineWarn`、`aiDone`、`briefingDone`、`newPlaceSent`、`weeklyDone`、`warnSent` |
| 作息与情境 | `routine`（14 天日样本）、`context`、`contextPrivacy`、`stories`、`aiAnalysis`、`dayPlans`、`briefings`、`poiType`、`weather` |
| 家庭事务 | `tasks`、`meds`、`items`、`parcels`、`kb`（含口语标签）、`messages`、`bills`、`water`、`iot`、`iotRules` |

表间关系以家庭码 `code` 为主索引、`deviceId` 为成员外键：`families[code]` 维护家庭成员列表，事务表以 `code` 为数组键，状态表以 `deviceId` 为键。隐私由 `privacy[deviceId]` 与 `contextPrivacy[code][deviceId]` 两层控制，服务端按请求者身份过滤后返回；变更即存与定时落盘结合，保证异常重启后数据不丢失。

## 3. 云函数的设计

服务端以单文件 `server/server.js` 实现 **66 个 HTTP 接口与定时编排任务**，功能上对应「云函数 + 云调度」。每个接口是无状态处理单元：鉴权 → 参数校验 → 家庭权限检查 → 业务规则执行 → 持久化 → 统一 JSON 返回；异常被隔离处理并返回 500，不掩盖真实错误。

| 接口域 | 主要接口 |
|---|---|
| 位置与家庭 | `/status`、`/statuses`、`/battery`、`/history`、`/report`、`/sos`、`/privacy`、`/family/create`、`/family/join`、`/family/leave`、`/family/info`、`/health` |
| 围栏与安全 | `/fence/add`、`/fence/del`、`/fences`、`/safety`、`/trends`、`/story`、`/weather`、`/weather/now` |
| 作息与情境 | `/routine`、`/routine/demo`、`/aianalysis`、`/context`、`/context/set`、`/context/clear`、`/context/privacy` |
| 家庭事务 | `/tasks`、`/meds`、`/items`、`/parcels`（含 `parse/add/pick/del/query`）、`/kb`、`/messages`、`/bills`、`/water/set`、`/iot` |
| 智能分析与计划 | `/ai/now`、`/plan`、`/plan/now` |

**定时调度**：客户端每 10 秒上报位置与状态；服务端每 30 分钟检查天气预警、分钟级降水与服药/饮水时点；每日 9 点播报待办、21 点生成 AI 日程分析并归档简报；白天每 4 小时限次轮询快递100 轨迹（单轮 ≤ 5 次），提醒按日去重防刷屏。

## 4. 项目结构

```
FamilyGuard/
├── entry/src/main/ets/          # ArkTS 客户端源码
│   ├── pages/                   # 首页/家人动态/家庭频道/作息/家庭协同(物品管理)
│   ├── service/                 # 定位/运动/云同步/本地存储
│   ├── model/                   # 数据模型与主题
│   └── common/                  # 权限/通知/Toast
├── server/
│   ├── server.js                # 全部接口、规则引擎、定时任务、AI 编排
│   ├── .env.example             # 环境变量模板
│   └── demo.js                  # 演示脚本
├── docs/                        # 设计文档、答辩材料、截图与初始数据
└── README.md / .gitignore
```

## 5. 安装说明

**服务端（云端部署）**

```bash
sudo cp server/.env.example /etc/familyguard.env
sudo nano /etc/familyguard.env     # 填入密钥与 FG_TOKEN
sudo chmod 600 /etc/familyguard.env

sudo tee /etc/systemd/system/familyguard.service > /dev/null << 'UNIT'
[Unit]
Description=FamilyGuard Server
After=network.target
[Service]
EnvironmentFile=/etc/familyguard.env
Type=simple
User=ubuntu
WorkingDirectory=/home/ubuntu
ExecStart=/usr/bin/node /home/ubuntu/server.js
Restart=always
RestartSec=3
[Install]
WantedBy=multi-user.target
UNIT
sudo systemctl daemon-reload && sudo systemctl enable --now familyguard
```

接口默认端口 `8080`，鉴权头 `X-Auth-Token`。

**客户端**

DevEco Studio 打开工程 → 配置签名 → Build → Build HAP(s) → 安装到模拟器或真机。首次使用：创建家庭（或输入家庭码加入）→ 授权定位与通知 → 首页开启监控。

**本机演示**

双击工作区根目录 `start_fg_demo.bat`（保持窗口开启），或执行：

```bash
cd FamilyGuard/server && FG_TOKEN=fg-demo-2026 PORT=8080 node server.js
```

启动时自动加载 `statuses.json` 中的初始演示数据。

## 6. 运行环境

| 层 | 环境 |
|---|---|
| 客户端 | HarmonyOS NEXT 模拟器/真机，DevEco Studio + HarmonyOS SDK；Map Kit、geoLocationManager、@ohos.sensor、batteryInfo、Core Vision OCR、Scan Kit、Core Speech TTS |
| 服务端 | Ubuntu 22.04/24.04 或 Windows + Node.js 22，无框架依赖，JSON 文件持久化，systemd 托管 |
| 第三方 | 智谱 GLM-4-flash（AI）、快递100（物流）、高德开放平台（逆地理/天气/ETA/POI）、和风天气（预警/AQI/降水，专属 Host） |

所有密钥通过环境变量注入，不进入公开仓库；无 Key 或接口失败时自动降级为规则模板，功能不空转。

## 7. 服务器上的功能

- **位置与地理**：高德逆地理兜底与中文地址解析、轨迹入库、到家 ETA 跟踪；
- **安全判定**：矩形围栏进出播报、14 天滚动习惯建模与自适应阈值、活动量骤降/常去地未到/深夜未归/路线偏离/到家超时五类偏离检测、停留段切分与行为推断；
- **多信号关联**：电量 ≤25% + 离家在外 + 预计 30 分钟以上到家 → 失联风险主动提醒；
- **AI 与学习**：每日 21:00 生成日程分析、家庭画像与健康周报；AI 为知识库生成口语同义标签，中文双字滑窗分词加权打分检索「家里无线网密码是多少」等口语问法；
- **智能识别**：快递100 轨迹自动提取取件码与驿站、到站自动签收；服务端正则解析整条取件短信（含 `8-2-1023`）、物品生产日期与保质期、药盒文本；
- **自动播报**：天气预警、服药、饮水、任务到期、物品临期、围栏进出等事件按日去重推送到家庭频道。

## 8. 初始数据与云盘链接

初始演示数据保存在 `docs/initial-data.json`，包含家庭码 `Z4FR2R`、3 位成员（我/妈妈/爸爸）、1 个矩形围栏「万锦星城的家」、2 条待取快递（`8-2-1023`、`3-1-2056`）、3 件临期物品（纯牛奶、全麦面包、酸奶）、1 项服药提醒、5 个协同任务、2 条知识库、19 条频道消息、AI 日程分析与 14 天作息样本。将文件复制到 `server/statuses.json` 后启动服务即可自动加载。

> 初始数据包与界面截图云盘链接：【待填：云盘链接】

---

## 数据与隐私

- 仅采集位置/运动/电量/情境/用药时间；不读短信、通知、通讯录、麦克风
- OCR 在设备端完成，只上传识别文本
- 运行数据 `statuses.json` 与密钥文件均已加入 `.gitignore`，不入库

## 技术亮点与边界

**亮点**：拖拽绘制矩形围栏（PanGesture + 投影换算）；一次选图同时获取条码与品名保质期；14 天滚动习惯模型实现阈值自适应；AI 分析三件套自带降级；口语化知识库检索；十二类以上事件全自动播报。

**自适应降级**：真机接入硬件计步器（按日归零），模拟器无传感器时降级为时长乘步频估算；无 AI Key 时降级为规则模板。

**客观边界**：课程环境无真实智能家居硬件，采用统一设备抽象层与模拟驱动，接入 HarmonyOS Connect 只需替换驱动层；取件码仅存于驿站短信与封闭物流系统，通过「物流轨迹提取 + 短信粘贴/OCR」双通道获取。

## 许可证

MIT © 2026 Julietting，详见 [LICENSE](LICENSE)。
