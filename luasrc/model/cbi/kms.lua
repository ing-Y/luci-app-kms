local m, s, o

m = Map("kms", translate("KMS 自动激活中心"),
	translate("基于开源 Wind4/vlmcsd 引擎的局域网 KMS 激活服务器，支持 Windows 7/8/10/11、Windows Server 2008-2025 与 Office 2010-2024 VL，配合 DNS SRV 记录实现局域网设备免命令行自动激活。"))

m:section(SimpleSection).template = "kms/status"

s = m:section(NamedSection, "main", "kms", translate("核心运行配置"))
s.addremove = false
s.anonymous = true

o = s:option(Flag, "enabled", translate("启用 KMS 服务"))
o.default = "1"
o.rmempty = false
o.description = translate("启用后将通过 procd 守护运行 vlmcsd 引擎，并自动注入局域网 DNS SRV 自动发现记录。")

o = s:option(Value, "port", translate("KMS 监听端口"))
o.datatype = "port"
o.default = "1688"
o.rmempty = false
o.description = translate("Microsoft KMS 标准端口为 1688，除非网络冲突，建议保持默认以兼容零配置自动发现。")

o = s:option(Flag, "auto_dns", translate("DNS SRV 自动发现"))
o.default = "1"
o.rmempty = false
o.description = translate("向 dnsmasq 自动下发 _vlmcs._tcp SRV 记录与域名解析，局域网内安装过 GVLK 密钥的设备无需手动执行 slmgr /skms 即可自动激活。")

o = s:option(Value, "domain", translate("局域网域名后缀"))
o.placeholder = "lan（留空自动跟随 dhcp.@dnsmasq[0].domain）"
o.rmempty = true
o.description = translate("默认自动读取路由器 dnsmasq 本地域名后缀（通常为 lan），生成 _vlmcs._tcp.<域名> 记录。")

o = s:option(Value, "hostname", translate("KMS 服务器域名"))
o.default = "kms"
o.placeholder = "kms（自动拼接为 kms.lan）"
o.rmempty = true
o.description = translate("填入简短主机名（如 kms）或完整域名（如 kms.lan），自动绑定到路由器 LAN IP。")

o = s:option(Flag, "track_clients", translate("启用局域网激活追踪"))
o.default = "1"
o.rmempty = false
o.description = translate("联合记录 vlmcsd 激活请求与 dnsmasq 的 _vlmcs._tcp SRV 查询，实时追踪局域网激活设备与系统版本。")

o = s:option(Flag, "verbose_log", translate("详细协议日志"))
o.default = "1"
o.rmempty = false
o.description = translate("开启 vlmcsd 详细模式 (-v)，在日志中显示客户端主机名、申请激活的系统/Office 版本以及分配的 ePID。")

o = s:option(ListValue, "random_epid", translate("ePID 生成策略"))
o.default = "1"
o:value("1", translate("每次请求随机构造标准 ePID（推荐，模拟真实微软主机）"))
o:value("2", translate("仅服务启动时随机一次 ePID"))
o:value("0", translate("使用内置默认固定 ePID 或 /etc/vlmcsd.ini"))

o = s:option(Value, "renewal_interval", translate("客户端续期周期（分钟）"))
o.datatype = "range(15,525600)"
o.default = "10080"
o.rmempty = false
o.description = translate("已激活客户端定期向路由器续期的时间间隔，默认 10080 分钟（7 天）。")

o = s:option(Value, "activation_interval", translate("未激活重试周期（分钟）"))
o.datatype = "range(15,525600)"
o.default = "120"
o.rmempty = false
o.description = translate("客户端首次连接失败后的自动重试间隔，默认 120 分钟（2 小时）。")

return m
