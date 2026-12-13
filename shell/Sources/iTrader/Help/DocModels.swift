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
    case start, chart, account, autoTrade, settings, faq

    var id: String { rawValue }

    var title: String {
        switch self {
        case .start: return "开始使用"
        case .chart: return "行情图"
        case .account: return "账户与成交"
        case .autoTrade: return "自动交易"
        case .settings: return "设置与更新"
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
                detail: "模拟页主体是左侧 K 线图 + 右侧逐笔交易明细。\n\n• K 线只取原始 OHLCV 用于展示，客户端不计算任何策略指标，不画策略线。\n• 配色红涨绿跌（国内看盘固定色，不随主题切换），成交量副图在下方。\n• 周期选择圆弧居中、缩放按钮在左侧价格区。\n• 右侧明细表列本账户自己的成交，点击某一行可让 K 线跳转聚焦到对应位置。\n\n叠加层只画本账户自己的成交：开仓价线、成交点，以及持仓区间的三角形（边线按开仓方向、填充按盈亏）。"),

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

        DocItem("设置：代理与运行环境",
                title: "设置：代理与运行环境",
                detail: "顶栏「⋯」菜单里的「设置…」（macOS 也可按 ⌘,）打开设置弹窗，两个分类：\n\n• 通用：代理服务器配置（直连 / 系统代理 / 自定义）。代理只影响天勤行情与交易连接，iTrader 服务器始终直连；直连会忽略系统代理。\n• 运行环境：解释器与已装依赖的清单（只读展示），可扫描与修复。\n\n服务器地址与测试连接在顶栏服务器胶囊的弹窗里；软件更新在顶栏版本胶囊。同一颗「⋯」里还有「移到显示器」（多屏时出现）、系统日志与两份应用内文档。"),

        DocItem("软件更新",
                title: "软件更新",
                detail: "顶栏版本胶囊显示当前版本号，点击即检查更新。发现新版本先弹确认框，确认后才下载安装，完成后客户端自动重启。\n\n更新源分两种：GitHub Releases（线上）与本地安装包目录（开发态常用）。macOS 本地源只认 .app 目录，Windows 用 zip。运行时与依赖不在包内，由壳首次启动时按需安装，全量更新只替换安装物。"),

        DocItem("顶栏布局",
                title: "顶栏布局",
                detail: "顶栏分三个区，默认排列两端一致：\n\n• 左区：退出、⋯（macOS 另有最小化、全屏）。\n• 中区：模拟交易、实盘交易两个页面导航，互斥选中。\n• 右区：自动交易 → 服务器 → 主题 → 版本。\n\n所有药丸都可以拖动重排，跨区拖动也行，排列记在本地，重启后保持。区之间的空白处按住拖动可移动窗口（macOS）。"),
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
                detail: "自顶向下四层，依赖单向向下：\n\n• 壳层：macOS SwiftUI 或 Windows WinUI 3，只做后端进程管理、RPC 通信与界面，不含交易逻辑。通过本地 TCP NDJSON 协议与后端通信。\n• 后端层（backend）：BackendService 是壳的唯一入口，注册全部 RPC 方法，管理后端生命周期、配置、账户、Token、引擎启停、更新等。\n• 领域层（domain）：实体、事件、仓储协议、TradingEngine 与仓位管理，与具体 TqSdk / SQLite 实现解耦，便于测试。\n• 基础设施层（infrastructure）：TqSdk 执行器、SQLite 仓储、API 客户端、更新器、配置、加密等具体实现，被领域层通过协议注入。\n\n领域层定义协议，基础设施层实现，后端层装配，壳层调用。交易逻辑集中在领域层的 TradingEngine，壳与基础设施都不碰。"),

        DocItem("TqSdk 的实际职责",
                title: "TqSdk 的实际职责",
                detail: "TqSdk 在客户端承担四件事：\n\n• 交易执行：TargetPosTask 以 ACTIVE 追价把持仓调到目标手数，持续推进 wait_update 直到 get_position 确认到位才算成功；超时或拒单判失败并撤单。\n• 账户数据：读取资金 / 持仓 / 委托 / 成交，另有按账户常驻的监听会话推送快照；当日成交沉淀到本地 SQLite。\n• 行情元信息（不驱动策略）：trading_time 用于非交易时段门控，last_price / volume_multiple 用于持仓估值与合约乘数，underlying_symbol 用于把主连换成可下单的实际合约。\n• 认证与连通：TqAuth 登录快期权限账户、启动前交易网关预探测、TqApi 握手校验账户权限。\n\n客户端不计算指标、不重复实现服务器策略；K 线只取原始 OHLCV 用于展示。"),

        DocItem("顶栏分区与排列存档",
                title: "顶栏分区与排列存档",
                detail: "顶栏由壳自己绘制，分左 / 中 / 右三区，默认排列两端一致：左区放窗口级动作（macOS 为退出·最小化·全屏·⋯，Windows 为退出·⋯，系统自带的最小化/关闭仍在原生标题栏），中区放页面导航（模拟交易、实盘交易，互斥选中），右区放自动交易 → 服务器 → 主题 → 版本。\n\n排列以「一份全局序 + 两个区分界」存本地偏好：macOS 存 UserDefaults（window.topBarPillOrder.v3），Windows 存 ShellPrefs（window.topBarOrder.v2）。拖动只挪分界，跨区拖动即换所属区。\n\n默认排列变更靠带标记的一次性迁移：只有仍停在旧默认序的存档跟着改，用户拖过的排列不动，迁完落标记，避免每次启动把用户刻意拖回的位置改掉。"),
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
                detail: "后端不冻结，改由 build.sh 拼装：源码外置 + 两份声明文件（运行时下载清单、依赖区间约束），产物为 backend/{code, runtime-plan.json, requirements.txt}。运行时与依赖都不在包内。macOS 打包成 .app，Windows 自包含发布。\n\n启动顺序是先壳后后端：壳启动后先做环境自检（探测共享 Python 运行时，再用 pip --dry-run 判断依赖），就绪后才拉起后端；未就绪时主界面被遮罩覆盖，用户确认后一键安装到标准共享位置。因此全量更新只替换 .app 或程序目录，运行时与依赖天然不变。\n\n客户端自动更新支持 GitHub Releases 与本地目录双源。macOS 本地源只认 .app 目录（不扫 dmg，避免历史 dmg 遮住新版本），Windows 用 zip。替换采用 rename→move→启动新进程→旧进程退出的模式。"),
    ]

    private static let boundary: [DocItem] = [
        DocItem("设计边界",
                title: "设计边界",
                detail: "以下约束贯穿全系统，改动交易逻辑时必须遵守：\n\n• 交易方向由服务器决定，客户端不自行判断多空。\n• 实际成交价用客户端实时市场价格（TargetPosTask 追价），不使用服务器信号价。\n• 主连只能看行情，下单前必须换成 underlying_symbol 的实际合约。\n• 交易成功 = 持仓到位，单次 wait_update 不代表成交；拒单判定只认本次新产生的委托。\n• 不在客户端重复实现服务器策略。\n• 同一个交易信号不重复执行，由 SQLite 的 signal_id 状态兜底。\n• 保持 macOS / Windows 双端兼容，两端行为与文案一致。"),
    ]
}
