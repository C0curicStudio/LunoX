import Foundation

/// 按问题挑选本轮要带的工具。
/// 以前每一轮都把几十个工具的说明发给模型，既费 token，也容易让模型乱调用、一个简单问题绕很多步。
/// 现在：常用的（搜索、读网页、技能、记忆）始终带上；手机、命令行、浏览器、连接器等按问题里的关键词、
/// 或者这个对话里用过的才带；模型发现不够用时，可以用 enable_tools 自己打开某一类。
/// 另外限制每次回答里搜索 / 读网页的次数，防止反复搜。
final class ToolRouter: @unchecked Sendable {
    private struct Rule { let label: String; let names: [String]; let pattern: String }

    private static let rules: [Rule] = [
        Rule(label: "联网搜索", names: ["web_search", "fetch_url"], pattern: "搜|查|最新|新闻|近期|今天|今日|昨天|明天|目前|价格|股价|多少钱|官网|网址|http|www|发布|排名|比分|汇率|报道|资料|2025|2026"),
        Rule(label: "记忆", names: ["remember", "recall_memory"], pattern: "记住|记得|别忘|以后|我的|我是|偏好|之前|上次|记忆"),
        Rule(label: "日历", names: ["calendar_list_events", "calendar_add_event"], pattern: "日历|日程|会议|行程|安排|calendar"),
        Rule(label: "提醒与通知", names: ["reminders_list", "reminders_add", "schedule_notification"], pattern: "提醒|待办|通知|闹钟|提示我|remind|todo"),
        Rule(label: "位置与天气", names: ["get_location", "geocode", "get_weather"], pattern: "位置|在哪|附近|地图|天气|气温|下雨|温度|定位|路线|多远|导航|地址"),
        Rule(label: "剪贴板", names: ["clipboard_read", "clipboard_write"], pattern: "剪贴板|粘贴|复制|clipboard"),
        Rule(label: "设备信息", names: ["device_info"], pattern: "电量|电池|设备|存储|内存|系统版本|型号"),
        Rule(label: "时间", names: ["get_current_time"], pattern: "几点|时区|倒计时|多久|几号|现在"),
        Rule(label: "打开链接", names: ["browse_page", "open_url"], pattern: "打开|链接|http|网址|url"),
        Rule(label: "图片识别", names: ["ocr_image", "classify_image"], pattern: "图片|照片|截图|识别|ocr|图里|图中|拍"),
        Rule(label: "文本分析", names: ["text_analyze"], pattern: "分词|情感|实体|语种|词性"),
        Rule(label: "健康", names: ["health_summary"], pattern: "健康|步数|心率|睡眠|卡路里|运动"),
        Rule(label: "蓝牙", names: ["bluetooth_scan"], pattern: "蓝牙|bluetooth"),
        Rule(label: "NFC", names: ["nfc_read"], pattern: "nfc|门禁"),
        Rule(label: "智能家居", names: ["home_list", "home_set_power"], pattern: "家居|开灯|关灯|空调|插座|homekit|窗帘"),
        Rule(label: "命令行沙盒", names: ["run_shell"], pattern: "代码|脚本|命令|终端|运行|安装|python|node|shell|编译|下载|linux|pip|npm|git|bash|apk|计算|csv|json"),
        Rule(label: "浏览器操作", names: ["browser"], pattern: "浏览器|网页|网站|点击|登录|填写|下单|购买|截图|操作"),
        Rule(label: "计划", names: ["update_plan"], pattern: "计划|步骤|分步|规划|逐步|拆解|方案"),
        Rule(label: "并行子任务", names: ["delegate"], pattern: "并行|同时|分头|分别|对比|调研|研究|全面|汇总"),
        Rule(label: "画板", names: ["canvas"], pattern: "画板|html|图表|可视化|3d|动画|画一|绘制|原型|界面|小游戏|做个网页|做一个网页"),
        Rule(label: "定时任务", names: ["scheduled_tasks"], pattern: "定时|每天|每周|每月|每隔|周期|定期"),
        Rule(label: "工作流", names: ["run_workflow"], pattern: "工作流|workflow|流程"),
        Rule(label: "项目", names: ["projects"], pattern: "项目"),
        Rule(label: "插件", names: ["plugin_store"], pattern: "插件|技能|安装|连接器|mcp|skill|github|扩展"),
    ]

    private static let coreWhenLong = ["web_search", "fetch_url", "load_skill"]
    private static let caps: [String: Int] = ["web_search": 3, "fetch_url": 3]

    private let lock = NSLock()
    private(set) var allTools: [ToolDef] = []
    private var active = Set<String>()
    private var hidden: [(label: String, names: [String])] = []
    private var counts: [String: Int] = [:]
    private var meta: ToolDef?

    static func make(tools: [ToolDef], text: String, used: Set<String>, hasImage: Bool, browserOpen: Bool, skillNames: [String], forceAll: Bool) -> ToolRouter {
        let r = ToolRouter()
        r.setup(tools: tools, text: text.lowercased(), used: used, hasImage: hasImage, browserOpen: browserOpen, skillNames: skillNames.map { $0.lowercased() }, forceAll: forceAll)
        return r
    }

    private func setup(tools: [ToolDef], text: String, used: Set<String>, hasImage: Bool, browserOpen: Bool, skillNames: [String], forceAll: Bool) {
        let long = text.count > 40
        // 限制搜索 / 读网页次数
        var list = tools.map { t -> ToolDef in
            guard let cap = Self.caps[t.name] else { return t }
            let name = t.name, run = t.run
            return ToolDef(name: t.name, schema: t.schema, run: { [weak self] a in
                if let me = self, me.bump(name) > cap {
                    return ("本轮已经\(name == "web_search" ? "搜索" : "读取网页")\(cap) 次了，请直接基于已有结果回答；确实不够再告诉用户还缺什么。", false)
                }
                return await run(a)
            }, group: t.group)
        }
        let present = Set(list.map(\.name))
        var claimed = Set<String>()
        var act = Set<String>()
        var hid: [(String, [String])] = []

        // 技能：提到技能名或“技能”，或问题比较长时才带 load_skill
        if present.contains("load_skill") {
            claimed.insert("load_skill")
            if forceAll || long || used.contains("load_skill") || text.contains("技能") || text.contains("skill") || skillNames.contains(where: { text.contains($0) }) {
                act.insert("load_skill")
            } else { hid.append(("技能", ["load_skill"])) }
        }
        for rule in Self.rules {
            let names = rule.names.filter { present.contains($0) && !claimed.contains($0) }
            guard !names.isEmpty else { continue }
            claimed.formUnion(names)
            let hit = forceAll
                || text.range(of: rule.pattern, options: [.regularExpression, .caseInsensitive]) != nil
                || !used.isDisjoint(with: names)
                || (rule.label == "图片识别" && hasImage)
                || (rule.label == "浏览器操作" && browserOpen)
                || (long && Self.coreWhenLong.contains { names.contains($0) })
            if hit { act.formUnion(names) } else { hid.append((rule.label, names)) }
        }

        // 连接器：数量不多就全带；多了就按服务名 / 用过的
        let mcp = list.filter { $0.group != nil }
        let groups = Dictionary(grouping: mcp, by: { $0.group ?? "" })
        for (g, ts) in groups.sorted(by: { $0.key < $1.key }) {
            let names = ts.map(\.name)
            claimed.formUnion(names)
            let hit = forceAll || (mcp.count <= 8 && long) || text.contains(g.lowercased()) || !used.isDisjoint(with: names)
            if hit { act.formUnion(names) } else { hid.append((g, names)) }
        }
        // 没归类的（以后新增的工具）一律带上
        for t in list where !claimed.contains(t.name) { act.insert(t.name) }

        active = act; hidden = hid

        // 简单问题（没有任何工具被选中）：什么工具都不带，直接回答，也不留“启用工具”入口
        if !act.isEmpty && !hid.isEmpty {
            let me = self
            meta = ToolDef(
                name: "enable_tools",
                schema: ["name": "enable_tools", "description": "", "parameters": [
                    "type": "object",
                    "properties": ["groups": ["type": "array", "items": ["type": "string"], "description": "要启用的类别名"]],
                    "required": ["groups"]]],
                run: { args in
                    let o = (try? JSONSerialization.jsonObject(with: Data(args.utf8))) as? [String: Any] ?? [:]
                    let want = (o["groups"] as? [String]) ?? []
                    return (me.enable(want), false)
                })
            list.append(meta!)
        }
        allTools = list
    }

    private func bump(_ n: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        counts[n, default: 0] += 1
        return counts[n]!
    }

    private func enable(_ want: [String]) -> String {
        lock.lock(); defer { lock.unlock() }
        var done: [String] = []
        for w in want {
            let k = w.lowercased()
            if let i = hidden.firstIndex(where: { $0.label.lowercased() == k || $0.label.lowercased().contains(k) || k.contains($0.label.lowercased()) }) {
                active.formUnion(hidden[i].names)
                done.append(hidden[i].label)
                hidden.remove(at: i)
            }
        }
        if done.isEmpty { return "没有这个类别。可用：" + hidden.map(\.label).joined(separator: "、") }
        return "已启用：" + done.joined(separator: "、") + "，现在可以直接调用相应的工具。"
    }

    /// 本轮要发给模型的工具说明（每一轮重新取，启用后立刻生效）
    func schemas() -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        guard !active.isEmpty else { return [] }
        var out = allTools.filter { active.contains($0.name) }.map(\.schema)
        if !hidden.isEmpty, let m = meta {
            var s = m.schema
            s["description"] = "需要时启用更多工具。当前未启用的类别：" + hidden.map(\.label).joined(separator: "、") + "。"
            out.append(s)
        }
        return out
    }
}
