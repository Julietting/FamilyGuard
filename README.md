# 家庭守护 FamilyGuard 2.0

基于 HarmonyOS NEXT 的 AI 智能家庭管家：家庭成员共享位置与状态，系统自动感知、识别、判定、分析并执行守护动作。

## 功能概览

| 模块 | 能力 |
|------|------|
| 实时位置 | 10 秒上报、街道级逆地理、家庭成员地图、轨迹 |
| 电子围栏 | 拖拽绘制矩形围栏、进出播报、智能建议 |
| 快递管家 | 截图 OCR / 扫条码识别取件码与驿站、快递100 物流自动追踪、到驿站自动签收 |
| 物品保质期 | 扫条形码 + OCR 识别品名/生产日期/保质期，临期与过期提醒 |
| 服药提醒 | 拍药盒识别药名、按时点提醒 |
| AI 分析 | 每日 21:00 日程分析 + 家庭画像、每周健康周报、每日家庭计划、活动解读、语音播报 |
| 安全守护 | 偏离检测(活动骤降/未到常去地/深夜未归/路线偏离)、久坐、低电量、失联风险场景、SOS 悬浮键 |
| 天气服务 | 高德天气 + 和风灾害预警/AQI/分钟级降水 |
| 快递管家 | 粘贴整条取件短信自动拆字段、扫条码/OCR、快递100 物流轨迹自动提取取件码与驿站、到站自动签收 |
| 家庭协同 | 协同任务、服药提醒(拍药盒 OCR)、智能家居联动、家庭知识库(口语语义检索)、饮水提醒 |
| 隐私 | 情境维度级隐藏、隐私模式、OCR 端侧识别不上传原图 |

## 技术栈

- **客户端**：HarmonyOS NEXT / ArkTS / ArkUI，华为 Map Kit、Core Vision（OCR）、Core Speech（TTS）、Scan Kit（条码）
- **服务端**：Node.js 单文件（无框架），JSON 文件存储，systemd 托管
- **第三方**：智谱 GLM-4-flash（AI）、快递100（物流）、高德开放平台（逆地理/天气/ETA/POI）、和风天气（预警/AQI/降水）

## 目录结构

```
FamilyGuard/
├── entry/src/main/ets/       # ArkTS 源码
│   ├── pages/                # 首页/家人动态/频道/作息/协同(物品管理)/日报
│   ├── service/              # 定位/运动/云同步/本地存储
│   ├── model/                # 数据模型与主题
│   └── common/               # 权限/通知/Toast
├── server/
│   ├── server.js             # 后端全部逻辑（30+ 接口/定时任务/规则引擎/AI 编排）
│   └── .env.example          # 环境变量模板
└── docs/                     # 设计文档与答辩材料
```

## 部署

### 服务端

```bash
# 1. 准备环境变量（真实密钥不入库）
sudo cp server/.env.example /etc/familyguard.env
sudo nano /etc/familyguard.env    # 填入你的密钥
sudo chmod 600 /etc/familyguard.env

# 2. systemd 托管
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

接口默认端口 8080，鉴权头 `X-Auth-Token`。

### 客户端

DevEco Studio 打开工程 → 配置自己的签名 → 真机/模拟器运行。
首次使用：创建家庭（或输入家庭码加入）→ 授权定位与通知 → 首页开启监控。

## 环境变量

| 变量 | 说明 |
|------|------|
| `FG_TOKEN` | App 与服务器共享的鉴权令牌（自定义） |
| `AI_KEY` / `AI_URL` / `AI_MODEL` | 智谱 GLM 配置 |
| `KD100_KEY` / `KD100_CUSTOMER` | 快递100 授权 |
| `AMAP_KEY` | 高德 Web 服务 Key |
| `QW_KEY` / `QW_HOST` | 和风天气 Key 与项目专属 API Host |

## 数据与隐私

- 仅采集位置/运动/电量/情境/用药时间；不读短信、通知、通讯录、麦克风
- OCR 在设备端完成，只上传识别文本
- 运行数据存于服务端 `statuses.json`（已加入 .gitignore，不入库）

## 设计与边界说明

**自适应降级（已处理）**

- **计步**：真机自动接入硬件计步器（PedometerSensor，按日归零），模拟器无该传感器时自动降级为"时长×步频"估算——同一套代码两种环境自适应
- **知识库检索**：AI 为每条记录生成口语说法标签（如"WiFi密码"→"无线网/家庭网络/网线口"），查询经中文分词加权匹配，支持"家里无线网密码是多少"这类口语问法（实测命中）

**客观边界**

- **智能家居**：课程环境无真实硬件，采用统一设备抽象层 + 模拟设备；接入 HarmonyOS Connect 只需替换驱动层
- **取件码**：取件码仅存在于驿站短信，行业系统封闭；系统通过"物流轨迹文本提取 + 用户截图 OCR"双通道获取，已是当前技术条件下的最优解

## 技术亮点

1. 拖拽绘制矩形围栏（PanGesture + 地图投影转换）
2. 一次选图获取条码 + 品名 + 保质期（detectBarcode + 端侧 OCR）
3. 习惯学习：14 天滚动基线，阈值自适应个人作息
4. AI 三件套：日程分析 + 家庭画像 + 健康周报（失败自动降级规则模板）
5. 口语化知识库检索（AI 同义词标签 + 分词打分）
6. 全自动播报 12+ 类事件，零人工操作
