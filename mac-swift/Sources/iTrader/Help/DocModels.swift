import SwiftUI

// MARK: - 应用内文档：用户手册 / 系统设计
//
// 两份文档同属「节目录 → 条目 → 正文」的访达式三栏下钻（照搬 X-Ai-Agent）。
// 内容写死在 Swift 里（DocItem 数组），不经资源文件：壳不声明 bundle 资源，
// 打包脚本只拷 backend 与 LICENSE，写死最省事，也与 X-Ai-Agent 一致。

/// 文档条目的数据模型：第一栏选节、第二栏列条目、第三栏展开正文。
struct DocItem: Identifiable, Equatable {
    /// 条目在同一节内稳定不重名；第二栏选中态、第三栏回填都用它。
    let id: String
    /// 分组名；同一节内按 group 连续排列，第二栏在分组变化处插一行小标题。
    /// nil 表示该条目平铺、不插小标题。
    let group: String?
    let title: String
    let detail: String

    init(_ id: String, group: String? = nil, title: String, detail: String) {
        self.id = id
        self.group = group
        self.title = title
        self.detail = detail
    }
}

// MARK: - 用户手册：节目录

enum HelpTopic: String, CaseIterable, Identifiable {
    case start, chart, account, autoTrade, settings, knowledge, faq

    var id: String { rawValue }

    var title: String {
        switch self {
        case .start: return "开始使用"
        case .chart: return "行情图"
        case .account: return "账户与成交"
        case .autoTrade: return "自动交易"
        case .settings: return "设置与更新"
        case .knowledge: return "期货知识"
        case .faq: return "常见问题"
        }
    }

    var systemImage: String {
        switch self {
        case .start: return "play.circle"
        case .chart: return "chart.xyaxis.line"
        case .account: return "list.bullet.rectangle"
        case .autoTrade: return "bolt"
        case .settings: return "gearshape"
        case .knowledge: return "book.closed"
        case .faq: return "questionmark.circle"
        }
    }
}

// MARK: - 系统设计：节目录

enum DesignTopic: String, CaseIterable, Identifiable {
    case overview, layers, execution, sizing, storage, rpc, release, boundary

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "总览"
        case .layers: return "分层"
        case .execution: return "信号与执行"
        case .sizing: return "仓位管理"
        case .storage: return "数据与存储"
        case .rpc: return "RPC 协议"
        case .release: return "更新与打包"
        case .boundary: return "设计边界"
        }
    }

    var systemImage: String {
        switch self {
        case .overview: return "info.circle"
        case .layers: return "square.3.layers.3d"
        case .execution: return "arrow.triangle.branch"
        case .sizing: return "multiply"
        case .storage: return "cylinder"
        case .rpc: return "arrow.left.arrow.right"
        case .release: return "shippingbox"
        case .boundary: return "checkmark.shield"
        }
    }
}

// MARK: - 用户手册内容

enum HelpContent {
    static func items(for topic: HelpTopic) -> [DocItem] {
        switch topic {
        case .start: return start
        case .chart: return chart
        case .account: return account
        case .autoTrade: return autoTrade
        case .settings: return settings
        case .knowledge: return knowledge
        case .faq: return faq
        }
    }

    private static let start: [DocItem] = [
        DocItem("模拟交易：7 步完成配置",
                title: "模拟交易：7 步完成配置",
                detail: "实盘之前先用模拟账户跑通全流程。模拟页按 7 步引导，依次完成即可开启自动交易：\n\n1，安装快期客户端（点「下载」弹窗选手机端 / App Store / Windows）。\n2，在快期客户端或天勤官网注册账号。\n3，填入快期/天勤用户信息（手机号与密码，可点「测试连接」验证）。\n4，确认服务器地址（留空用默认，可点「测试连接」）。\n5，向服务器申请 Token（点胶囊即申请，结果紧随其后显示；已申请过则点开看申请记录）。\n6，选择交易品种（点「品种」胶囊，在弹窗里按分类单选）。\n7，选择交易策略（与品种同排，单选）。\n\n第 7 步下方还有仓位乘数，默认 1（关闭仓位管理），按需调整。配置齐后点顶栏「自动交易」开启。"),

        DocItem("实盘交易：添加实盘账户",
                title: "实盘交易：添加实盘账户",
                detail: "实盘页的「快速开始」tab 用于添加实盘账户，可并存多个。每张账户卡片独立配置：\n\n• 期货公司：按天勤版本分组单选（免费版 / 专业版各组）。\n• 品种与策略：与模拟页共用服务器品种列表与策略目录，卡片内单选后保存即生效。\n• 启用开关：关掉的账户不参与自动交易。\n\n保存后即时生效。修改账户、品种或策略时，若自动交易正在运行，改动要下次开启才生效（客户端会提示「下次启动生效」），避免持仓中的账户策略被中途换掉。"),
    ]

    private static let chart: [DocItem] = [
        DocItem("K 线与成交明细",
                title: "K 线与成交明细",
                detail: "模拟页主体是 K 线图，成交明细收进页顶「成交明细」按钮的弹窗。\n\n• K 线只取原始 OHLCV 用于展示，客户端不计算任何策略指标，不画策略线。\n• 配色红涨绿跌（国内看盘固定色，不随主题切换），成交量副图在下方。\n• 页顶那一行的按钮（成交明细、快速开始、常见问题、行情品种、账户信息、历史成交、显示交易、周期、全景、重置）都可拖动重排，顺序自动记住；缩放按钮仍在左侧价格区。\n• 「成交明细」弹窗列本账户自己的成交，点击某一行可让 K 线跳转聚焦到对应位置。\n• 在 K 线图上右键有「回到最新」：视口回到跟随最新并取消明细表的选中。\n\n叠加层只画本账户自己的成交：开仓价线、成交点，以及持仓区间的三角形（边线按开仓方向、填充按盈亏）。当前品种有持仓合约时，K 线与叠加层自动跟随持仓合约展示（如 SA701），开仓价、走势与最新价同价对齐；该品种持仓归零后自动切回主连（如 SA）。本单三角形以账户真实持仓为准，斜边终点连到图表最新一根收盘价。"),

        DocItem("成交标记开关",
                title: "成交标记开关",
                detail: "页顶工具条有「显示交易」开关，控制 K 线上是否叠加成交标记（开仓价线 / 成交点 / 持仓三角形）。开关与 K 线图共用同一份偏好，即时生效，不用重启。"),

        DocItem("十字光标键盘移动",
                title: "十字光标键盘移动",
                detail: "鼠标移开图表后，可用左右方向键移动十字光标，方便逐根核对 K 线。锚点索引会记住方向键的起点，鼠标移出后再按方向键仍从上次位置接着走，不会跳回最新一根。"),
    ]

    private static let account: [DocItem] = [
        DocItem("账户信息：资金与持仓",
                title: "账户信息：资金与持仓",
                detail: "模拟页与实盘页的「账户信息」tab 展示当日实时账户数据：账户权益、可用资金、保证金、浮动盈亏、持仓盈亏、平仓盈亏、手续费、风险度等，以及当前持仓、当日委托、当日成交。\n\n数据来自后端常驻的账户监听会话，TqSdk 推送快照后由后端广播，界面实时刷新。跨交易日的历史成交见下一条。"),

        DocItem("历史成交：本地沉淀与盈亏",
                title: "历史成交：本地沉淀与盈亏",
                detail: "「历史成交」tab 展示本账户的成交记录，数据来自本地 SQLite（trade_history 表），跨交易日长期留存——快期账户通常只保留当日实时成交，客户端把每笔成交自动持久化到本地库。\n\n• 盈亏按先进先出匹配开平仓，统计单笔平仓盈亏与累计平仓收益。\n• 支持按时间切片筛选：全部日期 / 1 年 / 30 天 / 今日。\n• 点击任意成交行可查看合约与订单详细信息。\n\n时间切片偏好在双端持久化，重启后回到上次查看的切片。"),
    ]

    private static let autoTrade: [DocItem] = [
        DocItem("开启与预检",
                title: "开启与预检",
                detail: "顶栏「自动交易」胶囊是总开关。点开前客户端先做一次启动前预检：服务器连通、账户的手机号/密码/品种/策略是否齐全、Token 是否已领取、天勤账户能否登录。任一项不通过会弹出问题清单，按清单逐项处理后重新开启。\n\n预检期间胶囊显示当前阶段文案（如「自动交易：天勤握手 1/2…」），并配阶段进度条。全部通过后引擎启动，开始接收服务器信号并执行调仓。"),

        DocItem("自动交易关闭时收到信号",
                title: "自动交易关闭时收到信号",
                detail: "自动交易关着时，服务器信号照常记录到交易记录里，但不会下单。这些信号不会在重新开启后补做——恢复自动交易只对之后新到的信号生效。\n\n这是刻意设计：关闭期间的行情已过，补做旧信号没有意义，还可能按过期的方向误下单。"),

        DocItem("非交易时段的信号处理",
                title: "非交易时段的信号处理",
                detail: "服务器在非交易时段也会推信号，而快期模拟柜台照常撮合。客户端在执行前做第二道门控：按品种查询交易时段，不在交易时段的信号停在 pending，不下单也不记失败，等该品种下一笔交易时段的信号到来再执行。\n\n拿不到时段表时放行（不误挡信号）。被门控拦截的信号不会写「已发送」，避免状态误导。"),
    ]

    private static let settings: [DocItem] = [
        DocItem("服务器状态胶囊",
                title: "服务器状态胶囊",
                detail: "顶栏的服务器状态胶囊显示「已连接 / 未连接」。整颗胶囊可点，弹出信息弹窗，展示服务器地址、连通性、探测方式等。未连接时展示具体失败原因并可复制，便于排查。"),

        DocItem("设置：代理、外观、运行环境与应用图标",
                title: "设置：代理、外观、运行环境与应用图标",
                detail: "顶栏「⋯」菜单里的「设置…」（macOS 也可按 ⌘,）打开设置弹窗，四个分类：\n\n• 通用：代理服务器配置（直连 / 系统代理 / 自定义）。代理只影响天勤行情与交易连接，iTrader 服务器始终直连；直连会忽略系统代理。\n• 外观：毛玻璃效果开关，默认关闭。开启后窗口底合成桌面壁纸，顶栏、状态栏与窗口底呈半透明；关闭时全部为不透明实色，保证文字与表格清晰。切换即时生效，下次启动自动保持。\n• 运行环境：解释器与已装依赖的清单（只读展示），可扫描与修复。\n• 应用图标：从 20 枚候选里挑一枚，选中后立即生效——macOS 作用于 Dock 图标与菜单栏图标，Windows 作用于任务栏图标与系统托盘图标，下次启动自动保持。这些图标是程序自绘的几何图形，不使用系统字体符号。\n\n服务器地址与测试连接在顶栏服务器胶囊的弹窗里；软件更新在顶栏版本胶囊。同一颗「⋯」里还有「移到显示器」（多屏时出现）、系统日志与两份应用内文档。"),

        DocItem("软件更新",
                title: "软件更新",
                detail: "顶栏版本胶囊显示当前版本号（取自壳自身），点击即检查更新。发现新版本先弹确认框，确认后才下载安装，完成后客户端自动重启。检查、下载、解压与替换安装物全部由壳完成，后端不参与更新。\n\n更新源分两种：GitHub Releases（线上）与本地安装包目录（开发态常用，默认 ~/Desktop/Dev/X-iTrader，可用环境变量 ITRADER_UPDATE_SOURCE 覆盖）。macOS 本地源只认 .app 目录，Windows 用 zip。运行时与依赖不在包内：Python 运行时与依赖由壳首次启动时按需安装；Windows 日常只双击根级 X-iTrader.exe——它是原生引导器，每次启动都检测系统运行环境，已有则复用，缺才提权安装（弹一次 UAC，安装期间显示下载与安装进度窗），就绪后静默拉起客户端界面程序 X-iTrader-Shell.exe。全量更新只替换安装物：macOS 由壳在包内 rename→move 替换 .app 并拉起新壳；Windows 由壳把根级 X-iTrader.exe 复制到临时目录后以 --apply 启动临时副本完成替换并拉起新引导器（再由它拉起新壳），绕开运行中程序被系统锁定。\n\n若 GitHub 线上更新接口匿名额度用尽（每隔一段时间会重置），检查更新时会弹窗说明恢复时间，并提供「打开下载页」按钮到浏览器手动下载安装；也可以等额度恢复后再点版本胶囊重试。"),

        DocItem("顶栏布局",
                title: "顶栏布局",
                detail: "顶栏分三个区，默认排列两端一致：\n\n• 左区：退出、最小化、全屏、版本（前三个按红黄绿灯色自绘，分别对应退出、最小化、最大化/还原；点版本号检查更新）。\n• 中区：模拟交易、实盘交易两个页面导航（互斥选中），后接「⋯」更多菜单（设置、系统日志、用户手册与系统设计）。\n• 右区：自动交易 → 服务器 → 主题。\n\n所有药丸都可以拖动重排，跨区拖动也行，排列记在本地，重启后保持。区之间的空白处按住拖动可移动窗口。"),
    ]

    private static let knowledge: [DocItem] = [
        DocItem("快期与天勤：两条产品线",
                title: "快期与天勤：两条产品线",
                detail: """
                # 一句话结论

                快期和天勤是同一家公司的两条产品线：快期是面向人操作的 PC / 移动客户端，天勤（TqSdk）是面向程序的 Python SDK。两者共用同一个「快期账号」体系。

                关键澄清：免费版这个概念只存在于天勤，不存在于快期。快期的免费/收费区分的是能登录哪些期货公司，不是能交易哪些品种。

                # 快期产品线

                | 产品 | 定位 | 收费 | 平台 |
                |---|---|---|---|
                | 快期2 | 高性能下单终端，直连柜台架构，毫秒级响应；首创自动开平、数据本地实时计算 | 免费（单公司版） | Windows |
                | 快期3 | 图表化交易终端，支持多屏扩展、K线画线、画线下单、拖线止盈止损、自定义套利 | 免费（单公司版） | Windows（Win10 64 位） |
                | 快期专业版 | 程序化交易者的多账户监控终端，支持 CTP / CTPmini / 易盛 v10 / 大连 Xone / 融航 / 杰宜斯等多柜台；内置 Grafana 持仓监控 | 收费，注册后 15 天免费试用 | Windows |
                | 快期 APP | 移动端行情 + 交易，支持添加多个模拟账户 | 免费 | iOS / Android |

                所谓「快期免费版」实际指单期货公司版本——只能登录同一家期货公司的账号，而品种不受版本限制，取决于该期货公司给你的账户权限。

                # 两者的关系

                - 账号体系：天勤没有独立账号，鉴权直接复用快期账号（TqAuth(快期账号, 密码)）。
                - 模拟账户互通：TqKq() 创建的快期模拟账户可在快期专业版、快期 APP、天勤之间任意登录，各账户数据相互独立。
                - 专业版是套餐：购买天勤专业版不只得到 SDK 功能，同时包含一份等时长的快期专业版客户端使用权限。
                - 能力互补：策略用天勤写并自动执行，盯盘 / 手动补单 / 多账户风控用快期客户端，二者不是竞争关系。

                iTrader 正是这个组合模式：程序端通过 TqSdk 执行调仓，你可用快期客户端查看同一个模拟账户的持仓与成交。

                # 来源

                - https://doc.shinnytech.com/tqsdk/latest/profession.html
                - https://www.shinnytech.com/products/q73
                - https://publish2.shinnytech.com/doc/qpro/latest/quickstart.html
                - https://doc.shinnytech.com/q72/latest/1.html
                """
        ),

        DocItem("天勤版本与期货公司限制",
                title: "天勤版本与期货公司限制",
                detail: """
                # 天勤三档版本

                | 维度 | 免费版 | 专业版 | 企业版 |
                |---|---|---|---|
                | 年费 | 0 | 14888 元/年 | 30000 元/年 |
                | 实盘期货公司 | 仅 3 家：宏源期货、徽商期货、银河期货 | 100+ 家 | 同专业版 |
                | 绑定实盘账户数 | 3 个 | 3 个（更多需批量购买） | — |
                | 回测次数 | 不限 | 不限 | 不限 |
                | 期货 / 期权行情 | 全部期货、商品期权、中金所期权 | 同左 | 同左 |
                | 指数行情 | 上证50、沪深300、中证500、中证1000 | 同左 + A股股票实时与历史行情 | 同左 |
                | 股票模拟交易 | 无 | 有（TqKqStock） | 有 |
                | 历史数据下载 | 无 | 有（DataDownloader，tick 精度 + 任意 kline 周期） | 有 |
                | 行情服务器稳定性 | 标准 | 更稳定（免费版全量升级验证后才升级专业版服务器） | 同专业版 |
                | 客服支持 | 社区 | 1v1 讨论组，工作时间内优先响应 | 更高规格 |

                # 免费版真正的限制

                官方原话：对于 TqSdk 免费版，用户只能选择指定的期货公司进行免费实盘交易，专业版支持用户选择其他的期货公司来进行交易。限制的维度是期货公司，不是品种。免费版本身就提供全部期货、商品期权、中金所期权的行情，实盘品种范围与专业版一致。

                2025 年信易知乎号公告称以下能力已对免费用户开放：回测免费（取消每日 3 次限制）、多账户功能免费（可同时登录 3 个 SimNow 账号，快期模拟账户可用 TqKq(number=N) 指定 001~099）、期权与 ETF 期权交易向合作期货公司客户免费、获取交易状态与持仓排名等重点函数免费。该公告非官方文档，实际权限请以个人中心为准或实测 API 是否放行。

                # 品种范围结论

                iTrader 订阅什么品种由服务器品种库决定，与天勤免费版/专业版无关。真正的品种上限来自两层：

                - 期货公司账户的交易所权限（原油、特定品种、期权等需额外申请）。
                - 柜台系统支持范围（个别小众柜台可能覆盖不全）。

                因此客户端不需要针对免费版做品种白名单，只需保证期货公司在可选名单内、账户本身开了对应品种权限。

                # 来源

                - https://doc.shinnytech.com/tqsdk/latest/profession.html
                - https://www.shinnytech.com/articles/reference/tqsdk-brokers
                - https://www.shinnytech.com/products/tqsdk
                """
        ),

        DocItem("期货品种权限四档",
                title: "期货品种权限四档",
                detail: """
                # 四档权限

                | 档位 | 是否需单独申请 | 验资门槛 | 典型品种 |
                |---|---|---|---|
                | 普通商品 | 开户即可，无需申请 | 无 | 螺纹钢、热卷、铜、铝、锌、铅、黄金、白银、玉米、白糖、棉花、甲醇、纯碱、烧碱、尿素、玻璃、苹果、红枣、动力煤、焦煤、焦炭、PVC、工业硅、多晶硅、碳酸锂、铂、钯、铸造铝合金、鸡蛋、玉米淀粉 |
                | 特定/特殊商品 | 需单独申请 | 连续 5 个交易日可用资金 ≥10 万 | 铁矿石、棕榈油、PTA、沪镍、国际铜、低硫燃油、20 号胶、SCFIS 欧线集运、菜油、菜粕、花生、豆一、豆二、豆粕、豆油 |
                | 原油 | 需单独申请 | 自然人 ≥50 万；一般单位客户 ≥100 万 | 上期能源 SC 原油期货及期权 |
                | 金融期货/期权 | 需单独申请 | 连续 5 个交易日可用资金 ≥50 万 | 沪深300 / 上证50 / 中证500 / 中证1000 股指期货与期权；2 / 5 / 10 / 30 年期国债期货 |

                权限分四档只与交易所风险认定有关，与品种「主流程度」无关。流动性第一梯队的豆粕、棕榈油、豆油反而都需要额外申请权限；而黄金这种零权限品种单手保证金高达 15 万+。能否下单和下得起几手是两套独立的校验，缺一不可。

                # 后两档的附加条件

                除验资外，特定商品（部分）、原油、金融期货统一还要求：

                - 知识测试：中国期货业协会「期货交易基础知识测试」，80 分及以上合格，须本人独立完成。
                - 交易经历（二选一）：近三年内 ≥10 笔境内期货/期权/集中清算衍生品成交记录；或累计 ≥10 个交易日且 ≥20 笔仿真成交记录（开仓+平仓算 2 笔）。
                - 适当性评估：C4 及以上风险承受能力。
                - 诚信记录：无不良诚信记录。

                # 豁免路径

                - 账户一年内累计 50 个交易日有实际持仓操作，可免验资开通特定品种。
                - 在他处期货公司已开通且未销户、未休眠，可「二次开通」，免交易经历、知识测试、资金要求。
                - 套期保值客户的持仓限额与开仓限额不适用（需申请套保额度）。

                # 期权权限是独立的

                商品期权权限与商品期货权限是两个独立权限，且期权需先开通对应期货权限。例如黄金期货是普通商品、零门槛，但黄金期权需要商品期权权限、10 万验资 + 知识测试 + C4。螺纹钢、甲醇、纯碱的期权都需要单独开通。若品种库要覆盖期权合约，权限校验必须按「期货档位 + 期权档位」两级判断。

                # 来源

                - https://qhweb.eastmoney.com/help/1533018.html
                - https://www.jtqh.cn/index.php/qtnr/xwggxq/231.html
                - https://m.sywgqh.com.cn/h5/research_news/shenwan_news/123734
                - http://www.cffex.com.cn/cn/gzjygz/20260410/43076.html
                """
        ),

        DocItem("保证金与持仓限额",
                title: "保证金与持仓限额",
                detail: """
                # 保证金的两层结构

                保证金 = 期货价格 × 合约单位 × 保证金比例 × 手数。实际被收取的比例分两层：

                - 交易所标准：法定下限，任何期货公司不得低于此标准，典型 5% ~ 21%（多数 6%~12%）。
                - 期货公司加收：各公司风控自定，可协商下调，通常在交易所基础上 +2% ~ +5%（多数 +4%）。

                期货价格口径：昨仓用昨结算价，今仓用开仓价。

                | 品种 | 代码 | 合约单位 | 交易所保证金率 | 备注 |
                |---|---|---|---|---|
                | 螺纹钢 | rb | 10 吨/手 | 7% | 约 2,200 元/手（交易所口径） |
                | 热轧卷板 | hc | 10 吨/手 | 7%~8% | — |
                | 纯碱 | SA | 20 吨/手 | 8% | 约 1,570 元/手（交易所口径） |
                | 甲醇 | MA | 10 吨/手 | 7%~9% | — |
                | 豆粕 | m | 10 吨/手 | 约 9% | 特定品种 |
                | 黄金 | au | 1000 克/手 | 16% | 约 15.4 万元/手，普通商品中最高档 |
                | 白银 | ag | 15 千克/手 | 随金价联动调整 | — |
                | 铜 | cu | 5 吨/手 | 曾上调至 15%~20% | 波动期单独上浮 |
                | 苹果 | AP | 10 吨/手 | 曾上调至 18% | 交易所频繁上调 |
                | 原油 | sc | 1000 桶/手 | 21% | 特定权限 |
                | SCFIS 欧线集运 | ec | 50 点/手 | 曾达 40% | 当前保证金比例最高品种之一 |
                | 沪深300 股指期货 | IF | 300 元/点 | 8% | 单手合约价值约 100 万 |
                | 中证1000 股指期货 | IM | 200 元/点 | 8% | 单手合约价值约 133 万 |

                保证金比例不是静态常量：临近交割月、连续涨跌停板、长假前后、新品种/高波动品种都会上浮。上表仅为典型参考值，随行情与交易所公告变动，不能作为拒单依据。股指期货另有梯度保证金机制（持仓超阈值后新开仓比例阶梯式上升）。

                # 三个容易混淆的概念

                | 概念 | 定义 | 约束强度 |
                |---|---|---|
                | 日内开仓限额 | 单一合约当日新开仓的最大手数 | 最严，超限直接拒单 |
                | 持仓限额 | 按品种/月份计算的单边最大持仓 | 中，超限无法继续开仓 |
                | 大户持仓报告 | 达到阈值须向交易所申报资金与持仓 | 弱，申报义务而非禁止 |

                中金所股指期货（沪深300、上证50、中证500、中证1000）自 2022-12-19 起单一合约日内开仓最大 500 手，套期保值等风险管理交易不受此限。商品期货没有统一的日内开仓限额，但部分品种会因风控临时设置交易限额（铁矿石、原油、低硫燃料油等均有先例）。

                持仓限额的计算方式有固定手数、比例限仓、梯度限仓三种，各品种额度从数百手到数万手不等，且临近交割月大幅收缩。郑商所套利持仓不超过同期期货合约投机持仓限仓标准的 2 倍；期权与期货分别限仓，期权投机 + 套利之和不得超过投机持仓限额的 2 倍；实际控制关系账户按一个账户合并计算。大户报告触发线：期货单边持仓达到交易所公布的品种标准，期权持仓达到限仓 60% 及以上需报告、80% 以上另有约束。

                # 来源

                - https://qhweb.eastmoney.com/bzj/allexchange
                - http://www.cffex.com.cn/cn/jystz/20221214/30917.html
                - http://www.dce.com.cn/dalianshangpin/fgfz/6142914/6142918/6146499/index.html
                - https://www.czce.com.cn/cn/flfg/zcjywgz/ywbf/webinfo/2018/07/1655821712753297.htm
                """
        ),

        DocItem("流动性与黄金纯碱对比",
                title: "流动性与黄金纯碱对比",
                detail: """
                # 持仓量排名

                成交量与持仓量排名并不一致，且「成交量高」不等于「流动性好适合策略」：燃料油、甲醇这类低价品种容易被高频与套利资金刷量，成交量常年居前但盘口深度不如螺纹钢。按成交额排名是另一套结果（大商所成交额前三为焦煤、棕榈油、豆粕）。

                全商品持仓量 Top（2026-09-16 主力合约）：

                | 排名 | 品种 | 交易所 | 持仓量（手） | 权限档位 |
                |---|---|---|---|---|
                | 1 | 豆粕 m | 大商所 | 约 2,890,152 | 特定品种（10 万验资） |
                | 2 | 螺纹钢 rb | 上期所 | 约 1,572,265 | 普通商品 |
                | 3 | 热轧卷板 hc | 上期所 | 约 1,314,025 | 普通商品 |
                | — | 玻璃、纯碱、甲醇、玉米、PVC 等 | — | 数十万手级 | 普通商品 |
                | — | 棕榈油、豆油、豆一、豆二 | 大商所 | — | 特定品种（10 万验资） |

                各交易所成交量前三（2026 年 8 月，证监会数据）：上期所为燃料油、螺纹钢、白银；郑商所为甲醇、玻璃、纯碱；大商所为豆粕。

                # 零权限品种流动性建议

                若严格限定「零权限即可交易」，按流动性排序建议覆盖：螺纹钢 rb（持仓第一的普通商品）、甲醇 MA（郑商所成交量第一）、玻璃 FG、纯碱 SA、热轧卷板 hc、玉米 c、白糖 SR、棉花 CF、PVC v、焦煤 jm / 焦炭 j。

                豆粕虽是全市场持仓第一且流动性最好，但属于特定品种，纳入必须带权限校验，否则 TqSdk 会返回权限不足而非正常拒单。

                # 黄金 vs 纯碱

                | 维度 | 沪金 au | 纯碱 SA |
                |---|---|---|
                | 合约单位 | 1000 克/手 | 20 吨/手 |
                | 报价单位 | 元/克 | 元/吨 |
                | 调研时点价格 | 约 960 元/克 | 约 980 元/吨 |
                | 单手名义价值 | 约 960,740 元 | 约 19,600 元 |
                | 交易所保证金率 | 16% | 8% |
                | 交易所保证金/手 | 约 153,718 元 | 约 1,568 元 |
                | 最小变动价位 | 0.02 元/克 | 1 元/吨 |
                | 每跳盈亏/手 | 20 元 | 20 元 |
                | 涨跌停板 | 14% | 约 7% |
                | 权限档位 | 普通商品（零门槛） | 普通商品（零门槛） |

                资金占用黄金是纯碱的 98 倍，但有效杠杆黄金只有纯碱的一半（约 6.25 倍 vs 12.5 倍）。保证金放大效应完全来自比例差：名义价值差 49 倍，保证金率又差 2 倍。交易所按停板幅度线性定价保证金（14% vs 7%），与品种贵不贵无关。

                每跳绝对金额相同（都是 20 元），意味着策略逻辑与跳值处理可跨品种复用，但相对波动完全不同。按保证金占用衡量的单位风险，纯碱显著高于黄金。保证金差 98 倍不等于风险差 98 倍——黄金占用资金多但杠杆低，纯碱占用少但杠杆高。

                # 来源

                - https://www.csrc.gov.cn/csrc/c100121/c7658368/content.shtml
                - https://www.quheqihuo.com/news/202609164491043.html
                - https://www.shfe.com.cn/publicnotice/notice/202606/t20260630_832357.html
                """
        ),

        DocItem("仓位乘数怎么填",
                title: "仓位乘数怎么填",
                detail: """
                # 入口

                模拟交易页「快速开始」的第 8 步下方有仓位乘数，默认 1（关闭仓位管理）；实盘账户卡片里也有同一字段。账号信息弹窗只留手机号与密码。已建账户时改乘数会单独提交，尚未建账户时值暂留输入框，随首次保存一并提交。

                # 含义

                - 乘数 M：每单位对应的手数，正整数；0 = 关闭本功能，按服务器目标仓位 1:1 执行。
                - 单位数 U：当前单位倍数，初值 1，不设上限。
                - 实际手数 = U × M。方向来自服务器的 ±1/0，0（平仓）不乘 M，必须真平仓。

                每单结束时按累计已实现盈亏结算：总体盈利则 U 复位到 1；总体亏损中本单赚则 U+1；总体亏损中本单也亏则 U 不变。界面会展示 U、累计盈亏与当前实际手数，方便自行监控。结算不扣手续费，从启用本功能的第一单起算、不追溯历史成交。

                # 风险提示

                按当前规则不设上限，U 只可能在总体亏损的衰退期上行、没有回落路径（除非累计盈亏回到 0 以上整体复位）。深度回撤时仓位只增不减，最坏情形是最大仓位遇上趋势反转。单次止损的绝对亏损随 U × M 线性放大，请按需设置。
                """
        ),
    ]

    private static let faq: [DocItem] = [
        DocItem("常见问题",
                title: "常见问题",
                detail: "模拟页底部有常见问题卡片，展开后只列问题，点某一行弹窗看详细答案：\n\n• 模拟交易和实盘交易有什么区别——模拟用快期模拟账户，资金虚拟，与快期客户端/APP 互通，用来在实盘前体检。\n• 为什么点「自动交易」没开启——预检未通过，弹窗会列出问题清单。\n• 为什么改了配置要重新开启自动交易——运行中修改不立即生效，避免持仓账户策略被中途换掉。\n• 交易价格怎么定——方向与目标仓位由服务器决定，成交价用客户端实时行情，不沿用信号参考价。\n\n更多问题可在本手册里找。"),
    ]
}

// MARK: - 系统设计内容

enum DesignContent {
    static func items(for topic: DesignTopic) -> [DocItem] {
        switch topic {
        case .overview: return overview
        case .layers: return layers
        case .execution: return execution
        case .sizing: return sizing
        case .storage: return storage
        case .rpc: return rpc
        case .release: return release
        case .boundary: return boundary
        }
    }

    private static let overview: [DocItem] = [
        DocItem("客户端职责",
                title: "客户端职责",
                detail: "iTrader 是智能交易系统的客户端，用 Python + TqSdk 实现，双端原生壳（macOS SwiftUI / Windows WinUI 3）。\n\n客户端负责：向服务器提交交易品种、获取服务器交易信号、按服务器目标仓位通过 TqSdk 调仓（开仓/平仓）、查询并展示账户资金/持仓/委托/成交、用 SQLite 记录信号执行状态与历史成交。\n\n客户端不负责策略计算。交易方向由服务器决定，客户端只执行。这是整个系统的职责边界，也是所有设计的出发点。"),
    ]

    private static let layers: [DocItem] = [
        DocItem("四层结构",
                title: "四层结构",
                detail: "自顶向下四层，依赖单向向下：\n\n• 壳层：macOS SwiftUI 或 Windows WinUI 3，做后端进程管理、RPC 通信、界面与应用更新（检查、下载、替换安装物），不含交易逻辑。通过本地 TCP NDJSON 协议与后端通信。\n• 后端层（backend）：BackendService 是壳的唯一入口，注册全部 RPC 方法，管理后端生命周期、配置、账户、Token、引擎启停等。\n• 领域层（domain）：实体、事件、仓储协议、TradingEngine 与仓位管理，与具体 TqSdk / SQLite 实现解耦，便于测试。\n• 基础设施层（infrastructure）：TqSdk 执行器、SQLite 仓储、API 客户端、配置、加密等具体实现，被领域层通过协议注入。\n\n领域层定义协议，基础设施层实现，后端层装配，壳层调用。交易逻辑集中在领域层的 TradingEngine，壳与基础设施都不碰。"),

        DocItem("TqSdk 的实际职责",
                title: "TqSdk 的实际职责",
                detail: "TqSdk 在客户端承担四件事：\n\n• 交易执行：TargetPosTask 以 ACTIVE 追价把持仓调到目标手数，持续推进 wait_update 直到 get_position 确认到位才算成功；超时或拒单判失败并撤单。\n• 账户数据：读取资金 / 持仓 / 委托 / 成交，另有按账户常驻的监听会话推送快照；当日成交沉淀到本地 SQLite。\n• 行情元信息（不驱动策略）：trading_time 用于非交易时段门控，last_price / volume_multiple 用于持仓估值与合约乘数，underlying_symbol 用于把主连换成可下单的实际合约。\n• 认证与连通：TqAuth 登录快期权限账户、启动前交易网关预探测、TqApi 握手校验账户权限。\n\n客户端不计算指标、不重复实现服务器策略；K 线只取原始 OHLCV 用于展示。"),

        DocItem("顶栏分区与排列存档",
                title: "顶栏分区与排列存档",
                detail: "顶栏由壳自己绘制，分左 / 中 / 右三区，默认排列两端一致：左区放窗口级动作（退出·最小化·全屏·版本，窗控三枚按红黄绿灯色自绘，系统标题栏已隐藏），中区放页面导航与更多菜单（模拟交易、实盘交易、⋯，导航互斥选中），右区放自动交易 → 服务器 → 主题。\n\n排列以「一份全局序 + 两个区分界」存本地偏好：macOS 存 UserDefaults（window.topBarPillOrder.v3），Windows 存 ShellPrefs（window.topBarOrder.v2）。拖动只挪分界，跨区拖动即换所属区。\n\n默认排列变更靠带标记的一次性迁移：只有仍停在旧默认序的存档跟着改，用户拖过的排列不动，迁完落标记，避免每次启动把用户刻意拖回的位置改掉。"),
    ]

    private static let execution: [DocItem] = [
        DocItem("防重复执行",
                title: "防重复执行",
                detail: "同一个 signal_id 只能执行一次，这是客户端最重要的业务约束。即使服务器重复通知、客户端重复收到、客户端重启、网络断开重连、重新查询历史信号，都不能重复下单。\n\n实现方式：每收到一个信号，先查 SQLite 的 trade_commands 表。已 EXECUTED 的直接忽略；未执行的走正常流程；上次失败的（超时/拒单/非交易时段）允许重试，重置为 pending 后重新执行。"),

        DocItem("交易成功 = 持仓到位",
                title: "交易成功 = 持仓到位",
                detail: "交易成功不是「下单指令已发出」，而是持仓真正到位。TargetPosTask 每次 wait_update 只推进一步（报单、追价、撤单重下），单次 wait_update 不代表成交。\n\n超时或出现本次新产生的错单即判失败，并撤掉本次未成交委托，避免界面显示失败而账户后来成交。拒单判定只认本次新产生的委托，不认历史委托。"),

        DocItem("主连不能下单",
                title: "主连不能下单",
                detail: "主连（KQ.m@ / KQ.i@）只能看行情，不能下单。TqSdk 的 TargetPosTask 对主连无法真正报单。\n\n因此下单前必须把主连换成 quote.underlying_symbol 的实际合约（如 SHFE.rb2405）。客户端用行情元信息里的 underlying_symbol 完成这一转换，再由 TargetPosTask 以 ACTIVE 追价把持仓调到目标手数。"),

        DocItem("非交易时段门控",
                title: "非交易时段门控",
                detail: "服务器不判交易时段、持续推信号，而快期模拟柜台在非交易时段也照常撮合。若客户端不设防，非交易时段收到的信号会真实成交，产生账户里一笔莫名其妙的持仓。\n\n客户端在执行前做第二道门控：按品种查交易时段（trading_time），不在时段内的信号停在 pending，不下单也不记失败，等该品种下一笔交易时段信号再执行。拿不到时段表时放行（fail-open），避免因时段表缺失误挡所有信号。"),

        DocItem("信号到成交的完整链路",
                title: "信号到成交的完整链路",
                detail: "服务器只给目标仓位，剩下全在客户端完成：\n\n收到信号 → 查 trade_commands 判断是否已执行（已执行直接忽略）→ 检查该品种是否在交易时段（不在则停在 pending）→ 读当前持仓，并把主连换成 underlying_symbol 的实际合约 → TargetPosTask 以 ACTIVE 追价调仓 → 推进 wait_update 直到持仓到位 → 记录执行结果。\n\n信号携带 signal_id / symbol / direction / position / created_at，其中 signal_id 是防重复执行的唯一依据。调仓前的持仓、本次新产生的委托、调仓后的实际持仓都从 TqSdk 会话读取，不用本地推算。\n\n最需要防的反面场景：已经下了单，客户端却认为没执行，重启后又下一次。所以执行状态先落库再执行，成功与否只认实际持仓。"),

        DocItem("自动交易启动的四阶段",
                title: "自动交易启动的四阶段",
                detail: "点顶栏「自动交易」后，后端按四个阶段推进，通过 engine_start_progress 上报（胶囊显示阶段文案，pct 按各阶段经验权重折算）：\n\n• server：校验服务器连通。\n• accounts：校验账户字段齐全（品种、策略必选）与本地 token 可用。\n• tqsdk：逐个账户做 TqApi 握手——TqAuth 登录快期权限账户 + 建账户对象，建连前对交易网关做一次带认证头的预探测（避免等 tqsdk 自己 60 秒兜底）；没有可握手的凭据时跳过。\n• engines：为每个账户启动信号流与执行会话。\n\n任一步失败即中止并返回问题清单，不会「部分启动」后静默运行。阶段内真实进度节点之间按 1%/秒 缓慢推进，爬行只到下一个真实节点为止；预检被拦时停在拦截点，不假装走完。"),

        DocItem("异常与恢复",
                title: "异常与恢复",
                detail: "网络异常：服务器不可达、连接断开、服务器重启、通知连接断开、API 超时、重复通知、取信号失败，都不能损坏本地交易状态库；恢复后客户端重连并查询未处理信号。\n\nTqSdk 异常：连接失败（TqConnectionError）、快期权限认证失败（TqAuthError）、交易网关不可达（预探测拦截，不等 60 秒兜底）、行情/时段表未就绪（放行，由成交确认与超时兜底）、调仓超时未成交、委托被拒（只看本次新产生的委托）、撤单失败、账户状态异常；账户监听会话断线后 15 秒重试。\n\n交易失败必须记录原因并撤回本次未成交委托；不能因一次交易异常让客户端无提示退出。"),
    ]

    private static let sizing: [DocItem] = [
        DocItem("乘数与递增加码",
                title: "乘数与递增加码",
                detail: "服务器只输出方向基准 target_position ∈ {+1, 0, -1}（多/平/空），每单恒 1 手。客户端用仓位乘数把方向基准换算成实际手数：实际手数 = 单位数 U × 乘数 M。\n\n• M（乘数）：每单位对应的手数，正整数；0 = 关闭本功能，按服务器目标仓位 1:1 执行。\n• U（单位数）：当前单位倍数，初值 1，不设上限。\n\n方向永远来自服务器的符号，客户端只决定手数。0（平仓）是离场信号，不乘 M，必须真平仓。"),

        DocItem("一单的结算规则",
                title: "一单的结算规则",
                detail: "「一单」= 一个持仓周期，从开仓到该方向持仓归零（或被反向信号平掉）。判定看实际持仓，不看信号数量：平仓后持仓为 0 → 结束；方向翻转 → 旧单结束新单开始；同向仅手数变化 → 仍是同一单。\n\n每单结束结算一次：累计已实现盈亏 P_total ≥ 0 时单位数 U 复位到 1；P_total < 0 且本单赚 → U+1；P_total < 0 且本单也亏 → U 不变。本单盈亏用调仓前持仓的开仓均价口径浮动盈亏（float_profit_long/short）。\n\n只有调仓成功且确实平掉持仓才结算，失败/门控拦截/同向调仓都不推进 U，避免一次失败的执行白涨一格。"),

        DocItem("盈亏口径与结算时机",
                title: "盈亏口径与结算时机",
                detail: """
                # 本单盈亏的取数

                用调仓前持仓的开仓均价口径浮动盈亏，即 Position.float_profit_long 或 Position.float_profit_short（TqSdk 定义为「相对于开仓价的盈亏」）。理由：

                - Trade 对象没有盈亏字段（只有价格、手数、开平标志），柜台也不回传单笔成交盈亏，无法直接从成交推算。
                - Account.close_profit 是当日累计平仓盈亏，跨交易日重置，用它做差分会在每日开盘出现基准漂移。
                - trade_history.realized_profit 靠当日成交的开仓池匹配计算，跨日持仓匹配不到开仓价，结果为 None。

                策略为单品种单向持仓，平仓时该方向的 float_profit 即为这一单的已实现盈亏。口径声明：不含手续费，金额小且柜台口径各异，界面注明「未计手续费」。

                # 结算时机

                只有在调仓成功且确实平掉了持仓之后才结算。以下情况不结算、不改状态：调仓失败（超时、拒单、撤单）；门控拦截（非交易时段、自动交易关闭）；信号因 signal_id 已执行而被跳过；同向调仓（未平仓）。避免一次失败的执行把 U 推进一格。

                # 累计盈亏与复位

                P_total 从 0 起算，以启用本功能、下第一单的时刻为起点，不追溯历史成交。「从 0 开始」= 复位仓位：U 回到 1（即 1 × M 手），P_total 不重置，后续结算继续使用真实累计值。U 的初值为 1，任何路径都不会让它小于 1。
                """
        ),

        DocItem("仓位状态的数据结构",
                title: "仓位状态的数据结构",
                detail: """
                # accounts 表

                新增一列 lot_multiplier INTEGER NOT NULL DEFAULT 0。0 表示关闭（保持 1:1 执行目标仓位行为），迁移后所有存量账户默认关闭，不影响既有交易。

                # position_state 表

                | 字段 | 类型 | 说明 |
                |---|---|---|
                | account_id | TEXT NOT NULL | 账户 |
                | symbol | TEXT NOT NULL | 品种 |
                | units | INTEGER NOT NULL DEFAULT 1 | 单位数 U |
                | total_profit | REAL NOT NULL DEFAULT 0 | 累计盈亏 P_total |
                | updated_at | INTEGER NOT NULL | 更新时间 |

                主键 (account_id, symbol)。维度选账户 + 品种而非仅账户：当前 UI 每个账户只选一个品种，两者等价；按品种分记可在将来支持多品种时保持语义清晰。units 与 total_profit 必须持久化，重启丢失会让规则失效，且无法从柜台数据反推（close_profit 有跨日重置问题）。

                # trade_commands 表

                记录的是信号，其 target_position 仍是服务器的方向基准。另加一列 actual_target 留痕实际下发的目标手数（含符号），便于事后核对。
                """
        ),

        DocItem("调仓执行与引擎流程",
                title: "调仓执行与引擎流程",
                detail: """
                # 执行器返回值

                set_target_position 返回 PositionChange：closed_profit（本次平掉的这一单盈亏，未平仓为 None）、closed_volume（本次平掉的手数，0 表示未平仓）、final_position（调仓后该合约的实际净持仓）。实现要点：在调用 task.set_target_volume() 之前读取 Position.float_profit_long/short 与持仓手数；调仓确认到位后，若该方向持仓归零，则把调仓前的 float_profit 作为本单盈亏返回。PositionChange 为 None 或 closed_volume == 0 时，引擎不做结算。

                另新增 current_position(symbol, account_id)：读取该账户在品种上的当前实际净持仓（正多负空），供引擎判断是否反手；读取失败抛异常、信号记 failed，不能把未知持仓当 0 处理。

                # 引擎侧流程

                收到信号 → 已有 signal_id 检查 / 落库（不变）→ 自动交易开关、交易时段门控（不变）→ 读 position_state(account_id, symbol)，M = account.lot_multiplier → 若 M > 0 且信号方向非 0，先读 current_position 判断是否反手（持仓非 0 且方向与信号相反）：

                • 非反手：计算 actual_target（target == 0 则为 0；target > 0 则为 +U×M；target < 0 则为 -U×M）→ executor.set_target_position(actual_target) → 若 closed_volume > 0 则 P_trade = closed_profit、P_total += P_trade、按规则更新 U、写回 position_state → 标记 executed（不变）。
                • 反手（两步调仓）：先 executor.set_target_position(0) 平掉旧仓 → 用返回的 closed_profit 结算（按规则更新 U、写回 position_state；写库失败中止本次执行、不继续开新仓）→ 再按结算后的新 U 计算 actual_target = ±新U×M → executor.set_target_position(actual_target) 开反向仓 → 标记 executed。这样新仓手数用的是本单结算后的 U，而不是旧 U。

                # 目标手数换算的硬约束

                signal.target_position = 0 必须真平仓到 0，不乘 M。例外是硬约束：不允许因 U 的计算异常导致平仓被跳过，方向永远来自服务器的符号，客户端只决定手数。

                # 换月迁移与残仓处理

                主连（KQ.）调仓时，目标是品种级净持仓。换月时若旧合约仍有仓位（换月残仓），执行器在调主力前先将该品种下所有非主力旧合约平到 0（每合约确认到位、平仓失败抛错重试），再将当前主力合约调到目标手数，终态是品种总持仓等于目标且全落在当前主力上。

                • 换月迁移平仓盈亏单列在 roll_profit / roll_volume，计入累计盈亏 total_profit，但不推进加码倍数 U（同一单迁移换约不等于一单结束）。
                • 换月巡检与启动对账：自动交易开启时与运行期间周期巡检，若发现该品种有非主力合约残仓，按最近一次执行信号的目标手数自动对账迁移。
                """
        ),

        DocItem("边界情况与已知风险",
                title: "边界情况与已知风险",
                detail: """
                # 边界情况

                | 场景 | 处理 |
                |---|---|
                | M = 0 | 功能关闭，actual_target = sign(target)，不读写状态表 |
                | 首次运行、position_state 无记录 | U = 1，P_total = 0，正常下单并落库 |
                | 服务端推 0（如海龟离场） | 真平仓到 0；若平掉持仓则结算 |
                | 方向翻转（多 → 空） | 两步调仓：先平旧仓到 0 结算，再用结算后的 U 开新仓 |
                | 同向重复信号 | 手数不变，不结算（signal_id 去重仍生效） |
                | 调仓失败 | 不结算、U 不变、信号记 failed，允许重投重试；反手平旧成功、开新失败时结算已落库，重试只补开新仓、不二次结算 |
                | 中途修改 M | U 保留，下一单立即用新 M；不触发结算 |
                | 重启 | 从 position_state 恢复 U 与 P_total |
                | 历史 pending 信号 | 不回溯结算，以当前真实持仓与 U=1 起步 |
                | 手动在快期下单 | 客户端不知情，下次信号按自己的状态表执行，可能与实际持仓不符 |

                最后一行是已知限制：本功能只管理策略自己产生的仓位，手动干预后状态不会自动校正。

                # 已知风险

                按用户明确要求不设上限：U 单调不减，只可能在衰退期上行，除 P_total 回到 >= 0 时整体复位外没有回落路径；最大手数无界，单次止损的绝对亏损随 U × M 线性放大；Supertrend 胜率偏低、靠盈亏比取胜，「总体亏损中的零星盈利单」恰是最不可靠的一类，规则可能在此处加码；无减仓分支，深度回撤时仓位只增不减，最坏是最大仓位遇上趋势反转。界面展示 U、P_total 与当前实际手数供监控，后续可再补上限或对称减仓分支，本次不做。

                # 不做的部分

                不改服务器（继续只输出 ±1 / 0）；不按账户权益或浮动盈亏做动态仓位（规则只认已实现盈亏）；不追溯历史成交计算初始 P_total；不做多品种组合层面的合并仓位管理（按 (account, symbol) 独立）；不扣手续费结算；不设 U 上限、不加减仓分支。
                """
        ),
    ]

    private static let storage: [DocItem] = [
        DocItem("SQLite 三张表",
                title: "SQLite 三张表",
                detail: "本地 SQLite（client.db）记录三类数据，数据根在 ~/.X-iTrader-Client/data/：\n\n• trade_commands：信号执行状态。主键 (account_id, id)，记录 signal_id、品种、方向、目标仓位、接收时间、状态（pending/executing/executed/failed）、执行时间、错误信息、实际下发手数。防重复执行靠它。\n• trade_history：历史成交。后端常驻账户监听会话把 TqSdk 当日成交幂等写入，跨交易日留存。含配对开仓字段（open_price/open_time）供壳端 K 线连线。\n• position_state：仓位管理状态。按 (account_id, symbol) 记单位数与累计盈亏，必须持久化（重启丢失会让规则失效，且无法从柜台数据反推）。"),

        DocItem("数据根与迁移",
                title: "数据根与迁移",
                detail: "打包态的应用可写数据集中在 ~/.X-iTrader-Client/data/，与 .app 安装位置无关：业务数据（client.db、token、密钥、配置）与更新暂存都在此处。\n\n旧版本数据根是 ~/.iTrader，升级后由 migrate_legacy_data_root() 一次性迁入新根，避免 token / client_id / 数据库静默失联。迁移逐项移动，目标同名项一律跳过，绝不覆盖新根已有数据。"),

        DocItem("配置与日志",
                title: "配置与日志",
                detail: "服务器地址、端口、TqSdk 与账户配置、交易品种、日志配置等都不硬编码，敏感信息（密码、token、密钥）不入 Git，本地加密存储。\n\n日志要能回答「为什么这个信号最终产生了这笔交易」，至少覆盖：客户端启动、服务器连接与断开、TqSdk 连接、engine.start 四阶段、账户监听会话的连接与断线重试、收到信号、信号是否已执行、调仓目标仓位与实际合约、调仓结果（到位/超时/拒单）、当前仓位、异常与重连。\n\n后端日志写到数据根下的 data/logs/backend.log，5MB × 6 份轮转；界面里可从顶栏「⋯」→ 系统日志查看。"),
    ]

    private static let rpc: [DocItem] = [
        DocItem("RPC 协议：壳与后端通信",
                title: "RPC 协议：壳与后端通信",
                detail: "壳与后端通过本地 TCP（127.0.0.1）NDJSON 通信：每行一个 UTF-8 JSON，\\n 结尾。后端启动时把连接信息（端口、token、pid、版本）写入 data/backend.json，壳读它连接，后端崩溃时壳探测 pid 后重启。\n\n连接后 3 秒内壳发首行握手（带 token），后端应答。请求/响应按 id 匹配，每连接串行处理。后端还通过事件（log、status、signal_received、trade_executed 等）主动推送，壳订阅后刷新界面。\n\n协议详情见 src/backend/PROTOCOL.md。"),
    ]

    private static let release: [DocItem] = [
        DocItem("更新与打包",
                title: "更新与打包",
                detail: "后端不冻结，改由 build-mac.sh（macOS）/ build-windows.ps1（Windows）拼装：源码外置 + 三份声明文件（运行时下载清单、依赖最小约束、精确锁定清单），产物为 backend/{code, runtime-plan.json, requirements.txt, requirements.lock}。运行时与依赖都不在包内。macOS 打包成 .app；Windows 用全框架依赖发布——包体只带壳与根级引导器 X-iTrader.exe，不带 .NET 与 Windows App SDK 运行时。\n\nWindows 日常只双击根级 X-iTrader.exe：它是原生引导器，每次启动都检测系统是否已有可运行的 .NET 与 Windows App SDK 运行时，有就直接用，缺才提权下载安装（弹一次 UAC，安装期间显示下载与安装进度窗），就绪后静默拉起界面程序 X-iTrader-Shell.exe，不弹任何提示。macOS 由壳内环境自检探测共享 Python 运行时并用 pip --dry-run 判断依赖。壳起来后才拉起后端；未就绪时主界面被遮罩覆盖，逐项列出不满足的运行时与依赖（最低 / 当前 / 最新），用户可选「安装最新版本」（运行时在线发现同 minor 最新补丁版、依赖由 pip 在只设下界的约束下解析最新兼容组合）或「安装已验证版本」（运行时用包内清单、依赖用 requirements.lock 的精确版本）。安装后跑一次导入探针，失败时提示回退到已验证版本。因此全量更新只替换 .app 或程序目录，运行时与依赖天然不变。\n\n客户端自动更新支持 GitHub Releases 与本地目录双源，由壳侧 UpdateService 实现（后端已不参与）。macOS 本地源只认 .app 目录（不扫 dmg，避免历史 dmg 遮住新版本），Windows 用 zip；本地源默认 ~/Desktop/Dev/X-iTrader，可用环境变量 ITRADER_UPDATE_SOURCE 覆盖。macOS 在壳内 rename→move 替换 .app 后由 open -n 拉起新壳；Windows 由壳把 X-iTrader.exe 复制到 %TEMP% 后以 --apply 启动临时副本，等旧壳退出后完成目录替换并拉起新引导器（再由它拉起新壳）；执行替换的进程不在安装目录内，绕开运行中 exe 被锁定。"),
    ]

    private static let boundary: [DocItem] = [
        DocItem("设计边界",
                title: "设计边界",
                detail: "以下约束贯穿全系统，改动交易逻辑时必须遵守：\n\n• 交易方向由服务器决定，客户端不自行判断多空。\n• 实际成交价用客户端实时市场价格（TargetPosTask 追价），不使用服务器信号价。\n• 主连只能看行情，下单前必须换成 underlying_symbol 的实际合约。\n• 交易成功 = 持仓到位，单次 wait_update 不代表成交；拒单判定只认本次新产生的委托。\n• 不在客户端重复实现服务器策略。\n• 同一个交易信号不重复执行，由 SQLite 的 signal_id 状态兜底。\n• 保持 macOS / Windows 双端兼容，两端行为与文案一致。"),

        DocItem("品种权限与资金的两套校验",
                title: "品种权限与资金的两套校验",
                detail: """
                # 两类错误必须分开上报

                | 校验 | 失败表现 | 应在哪一层处理 |
                |---|---|---|
                | 品种权限 | TqSdk 报「权限不足」，非正常拒单 | 下单前预检，品种库标记权限等级 |
                | 保证金/资金 | 下单被柜台拒绝或风险度超限，可能部分成交 | 下单前按名义价值预校验可用资金 |

                两类错误混在一起上报，用户无法判断是该去开通权限还是该入金。

                # 按名义价值反推手数

                若服务器下发「开 N 手」这类手数指令，同一策略在不同品种上量级完全不同：50 万账户螺纹钢约可持 200 手、纯碱约 200~300 手、黄金约 2~3 手。品种库应增加 contract_multiplier 字段（黄金 1000、纯碱 20、螺纹钢 10），用「目标仓位金额 × 目标比例 ÷（最新价 × contract_multiplier）」换算手数，策略规模在所有品种上才是一致量级。此用途与行情只用于持仓估值与合约乘数的约束相符，不涉及策略计算。

                # 高名义价值品种

                黄金、白银、铜、原油、股指期货这类单合约价值大或保证金比例高的品种，品种库标记 high_notional，UI 对下单手数做提示或二次确认，避免小账户误开。保证金比例不能硬编码（交易所随时调整，黄金 2026 年调 3 次）：若做资金预估，从 quote.margin 等实时字段取，或明确标注为估算值，绝不能用硬编码比例作为拒单依据。
                """
        ),

        DocItem("产品线相关的设计约束",
                title: "产品线相关的设计约束",
                detail: """
                # 期货公司分组

                期货公司分组在双端壳各维护一份（BROKER_GROUPS 的「天勤免费版 / 天勤专业版」分组），判断依据正确。实盘账户最终由 TqAccount(broker, ...) 建会话，候选名单来自该常量。「天勤专业版」组里只列了少数示例（东方汇金、光大期货、国泰君安），专业版实际可选 100+ 家；若允许自由填写，UI 应说明该列表只是示例而非全集。

                # 品种与多账户

                iTrader 订阅什么品种由服务器品种库决定，与天勤免费版/专业版无关，不需要针对免费版做品种白名单，只需保证期货公司在可选名单内、账户本身开了对应品种权限。代码注释曾称「快期多模拟账户需专业版，暂不支持」，但 2025 年公告称多账户已免费；该前提可能已变化，扩展前应先实测 TqKq(number=1) 对免费账号是否放行。

                # 来源

                - https://doc.shinnytech.com/tqsdk/latest/profession.html
                - https://www.shinnytech.com/articles/reference/tqsdk-brokers
                - https://zhuanlan.zhihu.com/p/1289681814
                """
        ),
    ]
}
