/// 犀联出海 · 客户端固化配置模板（老大 2026-12-13 定案）
///
/// ★ 配置锁定在 App 底层，从订阅接口只取「订阅 token」。
///   用户订阅后只替换模板里的 {{SUBSCRIBE_TOKEN}} / {{PANEL_URL}} / {{SECRET}}。
///   节点信息由 mihomo 内核通过 proxy-providers 动态拉取（filter Tunnel/Landing）。
///   链式架构：二级 Landing 经 dialer-proxy: Forward（一级中转）出国；TK 推流走 TK-UDP 专属通道。
class ConfigTemplate {
  /// 生成完整 config.yaml
  /// [panelUrl] 订阅面板地址（服务端下发，默认 https://admin.laoning.vip）
  /// [subscribeToken] 用户订阅 token
  /// [secret] external-controller 鉴权密钥（客户端随机生成）
  /// [scene] 'rule'=获客（国内直连）/ 'live'=直播（国内也走代理）
  /// [android] 安卓端：tun 段换用 VpnService fd 模式（stack: mips +
  ///   file-descriptor 占位 {{FD}}），并去掉 dns.listen（非 root 无法绑 53 端口）。
  ///   仅当 [android] 为 true 时替换 {{FD}}，Windows 模板不含该占位。
  static String build({
    required String panelUrl,
    required String subscribeToken,
    required String secret,
    String scene = 'rule',
    bool android = false,
  }) {
    var t = _template;
    t = t.replaceAll('{{PANEL_URL}}', panelUrl);
    t = t.replaceAll('{{SUBSCRIBE_TOKEN}}', subscribeToken);
    t = t.replaceAll('{{SECRET}}', secret);

    if (android) {
      // ★ 非 root 无法绑定 53 端口（EACCES）：DNS 由 TUN fd 劫持进内核，
      //   无需独立 DNS 监听器。
      t = t.replaceAll('  listen: 0.0.0.0:53\n', '');
      // ★ tun 段整体替换：fd 来自 VpnService.establish().detachFd()，
      //   stack 必须显式 mips（TunGvisor 是 iota 零值，省略会落入 gvisor stub 报错）。
      // file-descriptor 留 {{FD}} 占位，由 AndroidKernel.connect 用
      // VpnService 真实 fd 替换（此处拿不到 fd，隧道尚未建立）。
      t = t.replaceAllMapped(
          _androidTunPattern, (_) => _androidTun('{{FD}}'));
    }

    // 直播 = rule 配置修改（国内两条直连 → 走代理），保持 mode:rule，非 global
    if (scene == 'live') {
      t = t.replaceAll(
          'RULE-SET,Domestic,DIRECT', 'RULE-SET,Domestic,Proxy');
      t = t.replaceAll('RULE-SET,Domestic IPs,DIRECT,no-resolve',
          'RULE-SET,Domestic IPs,Proxy,no-resolve');
    }
    return t;
  }

  /// 匹配 Windows 模板中的整个 tun 段（含前置注释，止于下一个顶层键）
  static final RegExp _androidTunPattern =
      RegExp(r'(?:^#.*\n)*tun:\n(?:  .*\n)+', multiLine: true);

  /// 安卓 tun 段：fd 由 VpnService 提供（内核只读写 fd，不做 netlink/路由），
  /// stack 显式 mips（Metacubex 纯 Go 栈，与 CFA 默认一致），
  /// auto-route / auto-detect-interface 关闭（非 root 做不了，也不需要）。
  static String _androidTun(String tunFd) => '''
tun:
  enable: true
  device: Meta
  stack: mips
  mtu: 9000
  file-descriptor: $tunFd
  dns-hijack:
    - tcp://any:53
    - udp://any:53
  auto-route: false
  auto-detect-interface: false
''';

  static const String _template = r'''
port: 7890
socks-port: 7891
mixed-port: 7893
mode: rule
log-level: info
allow-lan: false
external-controller: 127.0.0.1:9090
secret: '{{SECRET}}'
dns:
  enable: true
  listen: 0.0.0.0:53
  ipv6: false
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  fake-ip-filter-mode: blacklist
  # ★ 不含 geosite:cn：该条目会强制内核启动时从 GitHub 拉 GeoSite.dat，
  #   国内设备 GitHub 不可达 → 内核启动致命失败（2026-12-25 真机实证）。
  #   国内分流由下方 RULE-SET,Domestic 按域名匹配承担，行为不变。
  fake-ip-filter: [+.lan, +.local, +.the9.city, +.laoning.vip, +.rv-sdwan.com]
  nameserver:
    - 119.29.29.29
    - 223.5.5.5
ipv6: false
# ★ TUN 接管（TCP+UDP，TK 推流 UDP 必需；需管理员权限）
#   ★ 客户端连接时自动关闭物理网卡 IPv4 Forwarding（ZeroTier/VMware 开启会导致 DIRECT 回环）
tun:
  enable: true
  stack: gvisor
  dns-hijack:
    - tcp://any:53
    - udp://any:53
  endpoint-independent-nat: true
  auto-route: true
  auto-detect-interface: true
  strict-route: false

# ========================
# 节点订阅（proxy-providers，内核自动拉取）
# ========================
proxy-providers:
  # 一级中转订阅
  SD-WAN-Tunnel:
    url: "{{PANEL_URL}}/api/v1/{{SUBSCRIBE_TOKEN}}"
    type: http
    interval: 86400
    filter: "Tunnel"
    health-check:
      enable: true
      url: https://www.gstatic.com/generate_204
      interval: 300
    disable-dns-hijack: true
    proxy: DIRECT
    skip-cert-verify: true

  # 二级落地（经一级中转出国）
  SD-WAN-Landing-1:
    url: "{{PANEL_URL}}/api/v1/{{SUBSCRIBE_TOKEN}}"
    type: http
    interval: 86400
    filter: "Landing"
    override:
      dialer-proxy: "Forward"
    health-check:
      enable: true
      url: https://www.gstatic.com/generate_204
      interval: 300
    disable-dns-hijack: true
    proxy: DIRECT
    skip-cert-verify: true

# 静态节点占位（无自定义静态节点）
proxies:

# ========================
# 策略组链式代理架构
# ========================
proxy-groups:
  # 全局总出口（锁定二级代理）
  - name: Proxy
    type: select
    proxies:
      - out
    dns-policy: "self"
    health-check:
      enable: true
      url: http://www.gstatic.com/generate_204
      interval: 180

  # TK推流专属出口
  - name: TK-UDP
    type: select
    proxies:
      - Forward
    dns-policy: "self"
    health-check:
      enable: true
      url: http://www.gstatic.com/generate_204
      interval: 180

  # 一级中转组（自动回退自动测试）
  - name: Forward
    type: fallback
    interval: 60
    lazy: false
    proxies:
      - Manual
      - Automatic
    tolerance: 60
    url: http://www.gstatic.com/generate_204

  # 中转手动/自动（中转自动）
  - name: Manual
    type: select
    use:
      - SD-WAN-Tunnel
    health-check:
      enable: true
      url: http://www.gstatic.com/generate_204
      interval: 60

  - name: Automatic
    type: url-test
    use:
      - SD-WAN-Tunnel
    interval: 60
    tolerance: 60
    url: http://www.gstatic.com/generate_204

  # 二级子组
  - name: out
    type: select
    use:
      - SD-WAN-Landing-1
    proxy-health-check: true
    health-check:
      enable: true
      url: https://www.gstatic.com/generate_204
      interval: 60
    proxies: []

# ========================
# 全局流量分流规则
# 自上而下顺序匹配，命中终止
# ========================
rules:
  # 底层直连（本机公网 IP 探测：代理模式下也必须走真网络，否则会拿到出站节点 IP）
  - 'DOMAIN,myip.ipip.net,DIRECT'

  # ★ App 控制面（服务端 API 域名）永远直连：TUN 开启时全机流量都过内核，
  #   控制面若被兜底规则带进代理链，海外出口 IP 访问服务端易触发
  #   HandshakeException / 风控，登录下单等必须稳定直连。
  - 'DOMAIN-SUFFIX,the9.city,DIRECT'

  # 广告拦截
  - 'RULE-SET,AdBlock,REJECT'

  # TK推流UDP规则（50000-50100 合并为一条，mihomo IntRanges 支持）
  - 'DST-PORT,50000-50100,TK-UDP,udp'

  # Google
  - 'DOMAIN-SUFFIX,googleapis.cn,Proxy'
  - 'DOMAIN-SUFFIX,xn--ngstr-lra8j.com,Proxy'
  - 'DOMAIN-KEYWORD,googleapis,Proxy'

  # 指定端口强制直连
  - 'DST-PORT,36999,DIRECT'
  - 'DST-PORT,63699,DIRECT'
  - 'DST-PORT,9993,DIRECT'

  # 公共服务/国内网段/局域网 直连分流
  - 'RULE-SET,PayPal,DIRECT'
  - 'RULE-SET,HTTPDNS,DIRECT'
  - 'RULE-SET,Domestic,DIRECT'
  - 'RULE-SET,Domestic IPs,DIRECT,no-resolve'
  - 'RULE-SET,LAN,DIRECT'

  # 全网流量兜底出口
  - 'MATCH,Proxy'

# ========================
# 远程规则库自动订阅
# ========================
rule-providers:
  AdBlock:
    type: http
    behavior: classical
    url: https://api.laoning.vip/BPD/AdBlock.yaml
    path: "./rule_provider/AdBlock"
    interval: 600

  HTTPDNS:
    type: http
    behavior: classical
    url: https://api.laoning.vip/BPD/HTTPDNS.yaml
    path: "./rule_provider/HTTPDNS"
    interval: 86400

  Domestic:
    type: http
    behavior: classical
    url: https://api.laoning.vip/BPD/Domestic.yaml
    path: "./rule_provider/Domestic"
    interval: 600

  Domestic IPs:
    type: http
    behavior: classical
    url: https://api.laoning.vip/BPD/Domestic%20IPs.yaml
    path: "./rule_provider/Domestic_IPs"
    interval: 86400

  LAN:
    type: http
    behavior: classical
    url: https://api.laoning.vip/BPD/LAN.yaml
    path: "./rule_provider/LAN"
    interval: 86400

  PayPal:
    type: http
    behavior: classical
    url: https://api.laoning.vip/BPD/PayPal.yaml
    path: "./rule_provider/PayPal"
    interval: 86400
''';
}
